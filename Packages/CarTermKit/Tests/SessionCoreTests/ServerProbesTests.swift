import Foundation
import Testing
@testable import SessionCore

/// Fixtures follow the formats seen on the author's Debian 12 server (addresses changed).
@Suite struct ServerProbesTests {
    static let ss = """
    LISTEN 0      4096                 10.1.2.3%tailscale0:61944 0.0.0.0:*
    LISTEN 0      4096                                127.0.0.1:8384  0.0.0.0:* users:(("syncthing",pid=583,fd=17))
    LISTEN 0      128                                   0.0.0.0:22    0.0.0.0:*
    LISTEN 0      244                                  10.1.2.3:5432  0.0.0.0:*
    LISTEN 0      511                                      [::]:3000     [::]:* users:(("node",pid=9,fd=20))
    LISTEN 0      128                                      [::]:22       [::]:*
    """

    @Test func parsesSS() {
        let l = RemoteListeners.parse(Self.ss)
        #expect(l.map(\.port) == [22, 22, 3000, 5432, 8384, 61944])
        let sync = l.first { $0.port == 8384 }!
        #expect(sync.address == "127.0.0.1" && sync.process == "syncthing" && sync.forwardHost == "localhost")
        let node = l.first { $0.port == 3000 }!
        #expect(node.address == "::" && node.process == "node" && node.forwardHost == "localhost")
        let pg = l.first { $0.port == 5432 }!
        #expect(pg.forwardHost == "10.1.2.3" && pg.process == nil)
        #expect(l.first { $0.port == 61944 }!.address == "10.1.2.3")   // %iface dropped
    }

    @Test func parsesProcTables() {
        let proc = """
        #proc
          sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
           0: 0100007F:20C0 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 17515 1
           1: 0100007F:1F90 0100007F:C350 01 00000000:00000000 00:00000000 00000000  1000        0 1 1
          sl  local_address                         remote_address                        st tx_queue
           0: 00000000000000000000000000000000:0BB8 00000000000000000000000000000000:0000 0A 00000000:00000000
           1: 00000000000000000000000001000000:1F91 00000000000000000000000000000000:0000 0A 00000000:00000000
        """
        let l = RemoteListeners.parse(proc)
        #expect(l == [RemoteListener(address: "::", port: 3000), RemoteListener(address: "::1", port: 8081),
                      RemoteListener(address: "127.0.0.1", port: 8384)])
    }

    static func sample(cpu: String, rx: UInt64, tx: UInt64) -> String {
        """
        @load
        0.52 0.31 0.20 4/151 80577
        @mem
        MemTotal:        3940196 kB
        MemAvailable:    3363340 kB
        SwapTotal:        999420 kB
        SwapFree:         999164 kB
        @cpu
        \(cpu)
        @route
        Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT
        tailscale0\t0001A8C0\t00000000\t0001\t0\t0\t0\t00FFFFFF\t0\t0\t0
        enp6s18\t00000000\t0108A8C0\t0003\t0\t0\t100\t00000000\t0\t0\t0
        @net
        Inter-|   Receive                                                |  Transmit
         face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
            lo:  158005     505    0    0    0     0          0         0   158005     505    0    0    0     0       0          0
        enp6s18: \(rx) 13205379    0    0    0     0          0         0 \(tx) 12370503    0    0    0     0       0          0
        tailscale0: 999 1 0 0 0 0 0 0 999 1 0 0 0 0 0 0
        @df
        /dev/sda2         31345468 4697148  25030504      16% /srv/my data
        """
    }

    @Test func parsesASample() throws {
        let s = try #require(ServerSample.parse(Self.sample(cpu: "cpu  53222 1233 36770 28457085 26003 0 7657 458 0 0", rx: 1000, tx: 2000)))
        #expect(s.load.0 == 0.52 && s.load.2 == 0.20)
        #expect(s.memTotal == 3940196 * 1024 && s.memAvailable == 3363340 * 1024)
        #expect(s.cpuTotal == 53222 + 1233 + 36770 + 28457085 + 26003 + 0 + 7657 + 458)
        #expect(s.cpuIdle == 28457085 + 26003)
        #expect(s.interface == "enp6s18" && s.rxBytes == 1000 && s.txBytes == 2000)
        #expect(s.diskUsedPercent == 16 && s.diskMount == "/srv/my data")
    }

    @Test func ratesFromTwoSamples() throws {
        let a = try #require(ServerSample.parse(Self.sample(cpu: "cpu 100 0 100 700 100 0 0 0 0 0", rx: 1000, tx: 5000)))
        let b = try #require(ServerSample.parse(Self.sample(cpu: "cpu 150 0 150 800 100 0 0 0 0 0", rx: 1000 + 3 * 2048, tx: 5000 + 3 * 512)))
        let first = ServerLoad(a, previous: nil, seconds: 3)
        #expect(first.cpuPercent == nil && first.rxRate == nil)
        let load = ServerLoad(b, previous: a, seconds: 3)
        #expect(load.cpuPercent == 50)                  // 100 busy of 200 elapsed
        #expect(load.rxRate == 2048 && load.txRate == 512)
        let text = load.summary.text
        #expect(text.hasPrefix("CPU 50%  内存 0.6/3.8G  ↓2.0K/s ↑512B/s  磁盘 16%"))
        #expect(load.summary.hot.isEmpty)
    }

    @Test func nonLinuxOrGarbageIsNil() {
        #expect(ServerSample.parse("") == nil)
        #expect(ServerSample.parse("@load\n0.1 0.1 0.1\n") == nil)
    }

    @Test func hotThresholds() throws {
        var s = try #require(ServerSample.parse(Self.sample(cpu: "cpu 0 0 0 0 0 0 0 0 0 0", rx: 0, tx: 0)))
        s.memAvailable = s.memTotal / 20
        s.diskUsedPercent = 95
        #expect(ServerLoad(s, previous: nil, seconds: 3).summary.hot == ["mem", "disk"])
    }

    @Test func sizes() {
        #expect(ServerLoad.size(512) == "512B")
        #expect(ServerLoad.size(1536) == "1.5K")
        #expect(ServerLoad.size(30 * 1024) == "30K")
        #expect(ServerLoad.size(1.2 * 1_048_576) == "1.2M")
    }
}

@Suite struct ServerLoadLevelTests {
    @Test func levels() {
        #expect(ServerLoad.level(12) == .normal)
        #expect(ServerLoad.level(60) == .busy)
        #expect(ServerLoad.level(90) == .busy)
        #expect(ServerLoad.level(90.5) == .hot)
    }
}
