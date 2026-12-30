import Foundation
import JavaScriptCore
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

    static let proc = """
    #proc
      sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
       0: 0100007F:20C0 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 17515 1
       1: 0100007F:1F90 0100007F:C350 01 00000000:00000000 00:00000000 00000000  1000        0 1 1
      sl  local_address                         remote_address                        st tx_queue
       0: 00000000000000000000000000000000:0BB8 00000000000000000000000000000000:0000 0A 00000000:00000000
       1: 00000000000000000000000001000000:1F91 00000000000000000000000000000000:0000 0A 00000000:00000000
    """

    @Test func parsesProcTables() {
        let l = RemoteListeners.parse(Self.proc)
        #expect(l == [RemoteListener(address: "::", port: 3000), RemoteListener(address: "::1", port: 8081),
                      RemoteListener(address: "127.0.0.1", port: 8384)])
    }

    /// As macOS 27 prints it (§7.7).
    static let netstat = """
    #netstat
    tcp4       0      0  *.22                   *.*                    LISTEN                 0            0  131072  131072          launchd:1      00180 00000006 000000000000b0ea 00000000 00000800      1      0 000000
    tcp6       0      0  *.22                   *.*                    LISTEN                 0            0  131072  131072          launchd:1      00180 00000006 000000000000b0e9 00000000 00000800      1      0 000000
    tcp4       0      0  127.0.0.1.8384         *.*                    LISTEN                 0            0  131072  131072    Google Chrome H:583    00180 00000006 000000000000843c 00000001 00000800      1      0 000000
    tcp6       0      0  ::1.631                *.*                    LISTEN                 0            0  131072  131072    583      0 00180 00000006
    tcp6       0      0  fe80::1%lo0.5000       *.*                    LISTEN                 0            0  131072  131072    node:9   00180 00000006
    """

    @Test func parsesMacNetstat() {
        let l = RemoteListeners.parse(Self.netstat)
        #expect(l == [RemoteListener(address: "0.0.0.0", port: 22, process: "launchd"), RemoteListener(address: "::", port: 22, process: "launchd"),
                      RemoteListener(address: "::1", port: 631), RemoteListener(address: "fe80::1", port: 5000, process: "node"),
                      RemoteListener(address: "127.0.0.1", port: 8384, process: "Google Chrome H")])
    }

    static let lsof = "#lsof\np767\ncControlCenter\nf9\nn*:7000\nf10\nn*:7000\np9\ncnode\nf20\nn127.0.0.1:3000\nf21\nn[::1]:3000\n"

    @Test func parsesMacLsof() {
        let l = RemoteListeners.parse(Self.lsof)
        #expect(l == [RemoteListener(address: "127.0.0.1", port: 3000, process: "node"), RemoteListener(address: "::1", port: 3000, process: "node"),
                      RemoteListener(address: "0.0.0.0", port: 7000, process: "ControlCenter")])
    }

    /// The page on a device reads the same lists itself (§22.12): to the same end.
    @Test func thePageReadsTheSame() throws {
        let c = try #require(JSContext()), file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../App/Resources/web/listeners.js")
        c.evaluateScript(try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "export function", with: "function"))
        func js(_ code: String, _ out: String) throws -> String {
            c.setObject(out, forKeyedSubscript: "out" as NSString)
            let s = c.evaluateScript(code)?.toString()
            #expect(c.exception == nil, "\(String(describing: c.exception))")
            return try #require(s)
        }
        // Also what this Mac says of itself.
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", RemoteListeners.script]
        p.standardOutput = out
        try p.run()
        let here = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        let others = """
        LISTEN 0 5 [fe80::1]%eth0:8000 [::]:* users:(("python3",pid=1,fd=3),("python3",pid=2,fd=3))
        LISTEN\t0\t5\t[::ffff:127.0.0.1]:8001\t*:*
        ESTAB 0 0 10.0.0.1:22 10.0.0.2:5000
        LISTEN 0 5 nonsense
        LISTEN 0 5 *:8002 *:* users:(("my prog",pid=1,fd=3))
        LISTEN 0 5 *:8002 *:*
        """
        for s in [Self.ss, Self.proc, Self.netstat, Self.lsof, here, others, "", "#proc\n", "#proc\n 1: 0000000000000000FFFF00000100007F:1F90 0:0 0A\n"] {
            let page = try js("listeners(out).map(l => [l.address, l.port, l.process ?? '-'].join(' ')).join('\\n')", s)
            #expect(page == RemoteListeners.parse(s).map { "\($0.address) \($0.port) \($0.process ?? "-")" }.joined(separator: "\n"))
        }
        // Whatever is a system service on the Mac is no page here either.
        for s in PortRow.systemServices { #expect(try js("places(out)[0].isPage", "LISTEN 0 5 *:8002 *:* users:((\"\(s)\",pid=1,fd=3))") == "false") }
        let shown = "places(out).map(p => [p.to, p.name, p.isPage ? '' : '-'].join(' ').trim()).join('\\n')"
        #expect(try js(shown, Self.ss) == "localhost:3000 node\nlocalhost:8384 syncthing\n10.1.2.3:61944\nlocalhost:22 ssh -\n10.1.2.3:5432 postgres -")
        #expect(try js(shown, others) == "localhost:8002 my prog\n[::ffff:127.0.0.1]:8001")
        // Tailscale's own, at the numbers that it serves for carTerm: on Linux without a name, on a Mac with one.
        let ours = shown.replacingOccurrences(of: "places(out)", with: "places(out, [443, 5173])"), linux = "LISTEN 0 5 127.0.0.1:5173 *:* users:((\"node\",pid=1,fd=3))\nLISTEN 0 9 100.64.0.5:5173 *:*\nLISTEN 0 9 [fd7a:115c:a1e0::5]:5173 [::]:*\nLISTEN 0 9 100.64.0.5:443 *:*\nLISTEN 0 9 100.64.0.5:8096 *:*"
        #expect(try js(ours, linux) == "localhost:5173 node\n100.64.0.5:8096")
        #expect(try js(shown, linux) == "localhost:5173 node\n100.64.0.5:5173\n[fd7a:115c:a1e0::5]:5173\n100.64.0.5:8096\n100.64.0.5:443 https -")
        #expect(try js(ours, "#lsof\np1\ncIPNExtension\nn*:443\nn100.64.0.5:5173\nn*:44427\np2\ncnode\nn127.0.0.1:5173\n") == "localhost:5173 node\nlocalhost:44427 IPNExtension -")
        #expect(try js(shown, "#lsof\np1\nccarterm-service\nn*:7788\np2\ncnginx\nn*:443\nn*:80\np3\ncpostgres\nn127.0.0.1:5433\n") == "localhost:80 nginx\nlocalhost:443 nginx -\nlocalhost:5433 postgres -")
    }

    /// The script as it runs on a Mac: this one.
    @Test func samplesAMac() throws {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", ServerSample.script(dir: "/")]
        p.standardOutput = out
        try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        let s = try #require(ServerSample.parse(String(decoding: d, as: UTF8.self)))
        #expect(s.memTotal == ProcessInfo.processInfo.physicalMemory)
        #expect(s.memAvailable > 0 && s.memAvailable < s.memTotal)
        let cpu = try #require(ServerLoad(s, previous: nil, seconds: 3).cpuPercent)
        #expect(cpu >= 0 && cpu <= 100)
        let disk = try FileManager.default.attributesOfFileSystem(forPath: "/")[.systemSize] as? UInt64
        #expect(s.diskSize == disk && (0...100).contains(s.diskUsedPercent ?? -1))
        #expect(s.load.0 > 0)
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
        // The disk is mentioned when it is nearly full; the rates are in the tooltip.
        #expect(load.segments == [.init(text: "CPU 50%", isHot: false), .init(text: "内存 15%", isHot: false)])
        #expect(load.details.contains("enp6s18") && load.details.contains("↓2.0K/s ↑512B/s"))
    }

    @Test func nonLinuxOrGarbageIsNil() {
        #expect(ServerSample.parse("") == nil)
        #expect(ServerSample.parse("@load\n0.1 0.1 0.1\n") == nil)
    }

    @Test func hotThresholds() throws {
        var s = try #require(ServerSample.parse(Self.sample(cpu: "cpu 0 0 0 0 0 0 0 0 0 0", rx: 0, tx: 0)))
        s.memAvailable = s.memTotal / 20
        s.diskUsedPercent = 95
        #expect(ServerLoad(s, previous: nil, seconds: 3).segments == [.init(text: "内存 95%", isHot: true), .init(text: "磁盘 95%", isHot: true)])
        s.diskUsedPercent = 90
        #expect(ServerLoad(s, previous: nil, seconds: 3).segments.count == 1)
    }

    @Test func sizes() {
        #expect(ServerLoad.size(512) == "512B")
        #expect(ServerLoad.size(1536) == "1.5K")
        #expect(ServerLoad.size(30 * 1024) == "30K")
        #expect(ServerLoad.size(1.2 * 1_048_576) == "1.2M")
    }
}

