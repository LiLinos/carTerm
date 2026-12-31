import Foundation
import SSHControl

/// A TCP port listening on the server (technical-design.md §5.7).
public struct RemoteListener: Equatable, Hashable, Sendable {
    /// As reported: `0.0.0.0`, `127.0.0.1`, `::`, `100.95.104.32`, …
    public var address: String
    public var port: Int
    /// Process name when the server shows it (only the user's own processes).
    public var process: String?

    public init(address: String, port: Int, process: String? = nil) {
        self.address = address; self.port = port; self.process = process
    }

    /// The host a local forward should target: wildcard and loopback listeners are reached
    /// as `localhost`, a listener on one address only through that address.
    public var forwardHost: String {
        ["0.0.0.0", "::", "*", "127.0.0.1", "::1", "[::]", "[::1]"].contains(address) ? "localhost" : address
    }
}

public enum RemoteListeners {
    /// Read-only; `ss` when present, else the kernel tables; on a Mac netstat, or lsof where
    /// that shows nothing (§7.7). Both may be where only root's PATH leads.
    public static let script = #"""
    PATH=$PATH:/usr/sbin:/sbin
    ss -Hltnp 2>/dev/null && exit 0
    if [ "$(uname)" = Darwin ]; then
      n=$(netstat -anv -p tcp 2>/dev/null | grep LISTEN)
      if [ -n "$n" ]; then echo '#netstat'; printf '%s\n' "$n"
      else echo '#lsof'; lsof -w -nP -iTCP -sTCP:LISTEN -Fpcn 2>/dev/null; fi
      exit 0
    fi
    echo '#proc'; cat /proc/net/tcp /proc/net/tcp6 2>/dev/null
    """#
    public static let command = SSHCommandLine.shCommand(script)
    /// `system`: of a machine without ssh; Windows has nobody to run that.
    static func invocation(on t: SSHTarget, controlPath: String, system: String?) -> Invocation {
        if let p = t.page, system == "windows" { return p.at(["listeners"]) }
        return SSHCommandLine.exec(t, controlPath: controlPath, command: command)
    }

    /// Output of `command`, deduplicated by (address, port), sorted by port.
    public static func parse(_ output: String) -> [RemoteListener] {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let all = switch lines.first {
        case "#proc": parseProc(lines.dropFirst())
        case "#netstat": parseNetstat(lines.dropFirst())
        case "#lsof": parseLsof(lines.dropFirst())
        default: parseSS(lines)
        }
        var seen = Set<String>()
        return all.filter { seen.insert("\($0.address) \($0.port)").inserted }
            .sorted { ($0.port, $0.address) < ($1.port, $1.address) }
    }

    /// `LISTEN 0 4096 127.0.0.1:8384 0.0.0.0:* users:(("syncthing",pid=583,fd=17))`
    static func parseSS<S: Sequence>(_ lines: S) -> [RemoteListener] where S.Element == String {
        lines.compactMap { line in
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard f.count >= 4, f[0] == "LISTEN" else { return nil }
            let local = f[3]
            guard let colon = local.lastIndex(of: ":"), let port = Int(local[local.index(after: colon)...]) else { return nil }
            var addr = String(local[..<colon])
            if let pct = addr.firstIndex(of: "%") { addr = String(addr[..<pct]) }   // 1.2.3.4%tailscale0
            if addr.hasPrefix("[") && addr.hasSuffix("]") { addr = String(addr.dropFirst().dropLast()) }
            var process: String?
            if let r = line.range(of: "((\""), let end = line[r.upperBound...].firstIndex(of: "\"") {
                process = String(line[r.upperBound..<end])
            }
            return RemoteListener(address: addr, port: port, process: process)
        }
    }

    /// macOS: `tcp4 0 0 127.0.0.1.8384 *.* LISTEN 0 0 131072 131072 syncthing:583 00180 …`.
    /// Older systems have the pid alone.
    static func parseNetstat<S: Sequence>(_ lines: S) -> [RemoteListener] where S.Element == String {
        lines.compactMap { line in
            let f = line.split(separator: " ").map(String.init)
            guard f.count >= 6, f[0].hasPrefix("tcp"), let state = f.firstIndex(of: "LISTEN"),
                  let dot = f[3].lastIndex(of: "."), let port = Int(f[3][f[3].index(after: dot)...]) else { return nil }
            var addr = String(f[3][..<dot])
            if let pct = addr.firstIndex(of: "%") { addr = String(addr[..<pct]) }   // fe80::1%lo0
            if addr == "*" { addr = f[0].hasPrefix("tcp4") ? "0.0.0.0" : "::" }
            // name:pid; a name with spaces comes in several words.
            var process: String?
            let after = f[(state + 1)...].drop { Int($0) != nil }
            if let last = after.firstIndex(where: { w in w.lastIndex(of: ":").map { Int(w[w.index(after: $0)...]) != nil } ?? false }) {
                let whole = after[...last].joined(separator: " ")
                process = String(whole[..<whole.lastIndex(of: ":")!])
            }
            return RemoteListener(address: addr, port: port, process: process)
        }
    }

    /// `lsof -Fpcn`: `p583`, `csyncthing`, then `f17` and `n127.0.0.1:8384` per socket.
    static func parseLsof<S: Sequence>(_ lines: S) -> [RemoteListener] where S.Element == String {
        var process: String?
        var out: [RemoteListener] = []
        for line in lines {
            let v = String(line.dropFirst())
            switch line.first {
            case "c": process = v
            case "n":
                guard let colon = v.lastIndex(of: ":"), let port = Int(v[v.index(after: colon)...]) else { continue }
                var addr = String(v[..<colon])
                if addr.hasPrefix("[") && addr.hasSuffix("]") { addr = String(addr.dropFirst().dropLast()) }
                out.append(RemoteListener(address: addr == "*" ? "0.0.0.0" : addr, port: port, process: process))
            default: break
            }
        }
        return out
    }

    /// `/proc/net/tcp{,6}`: `0: 0100007F:20C0 00000000:0000 0A …` — state 0A is LISTEN.
    static func parseProc<S: Sequence>(_ lines: S) -> [RemoteListener] where S.Element == String {
        lines.compactMap { line in
            let f = line.split(separator: " ").map(String.init)
            guard f.count > 3, f[3] == "0A" else { return nil }
            let parts = f[1].split(separator: ":")
            guard parts.count == 2, let port = Int(parts[1], radix: 16) else { return nil }
            return RemoteListener(address: hexAddress(String(parts[0])), port: port)
        }
    }

    /// Kernel hex: IPv4 is one little-endian word; IPv6 four little-endian words.
    static func hexAddress(_ h: String) -> String {
        func bytes(_ s: Substring) -> [UInt8] {
            stride(from: 0, to: s.count, by: 2).compactMap {
                let a = s.index(s.startIndex, offsetBy: $0)
                return UInt8(s[a..<s.index(a, offsetBy: 2)], radix: 16)
            }
        }
        if h.count == 8 {
            return bytes(Substring(h)).reversed().map(String.init).joined(separator: ".")
        }
        guard h.count == 32 else { return h }
        var b: [UInt8] = []
        for w in 0..<4 {
            let s = h.index(h.startIndex, offsetBy: w * 8)
            b += bytes(h[s..<h.index(s, offsetBy: 8)]).reversed()
        }
        if b.allSatisfy({ $0 == 0 }) { return "::" }
        if b == Array(repeating: 0, count: 15) + [1] { return "::1" }
        let groups = stride(from: 0, to: 16, by: 2).map { String(UInt16(b[$0]) << 8 | UInt16(b[$0 + 1]), radix: 16) }
        return groups.joined(separator: ":")
    }
}

/// One sample of the server's load (technical-design.md §5.8).
public struct ServerSample: Equatable, Sendable {
    /// Of 1, 5 and 15 minutes; Windows has none.
    public var load: [Double] = []
    public var memTotal: UInt64 = 0          // bytes
    public var memAvailable: UInt64 = 0
    public var swapTotal: UInt64 = 0
    public var swapFree: UInt64 = 0
    /// /proc/stat "cpu" line: total and idle (+iowait) jiffies.
    public var cpuTotal: UInt64 = 0
    public var cpuIdle: UInt64 = 0
    /// 0…100 as the server gave it (a Mac has no such counters, §7.7).
    public var cpuPercent: Double?
    /// Default-route interface and its byte counters.
    public var interface: String?
    public var rxBytes: UInt64 = 0
    public var txBytes: UInt64 = 0
    public var diskUsedPercent: Int?
    public var diskMount: String?
    public var diskSize: UInt64 = 0          // bytes
    public var diskUsed: UInt64 = 0

    public init() {}

    /// Read-only; prints sections between markers. `dir` is shell-quoted by the caller.
    public static func command(dir: String) -> String { SSHCommandLine.shCommand(script(dir: dir)) }
    /// `dir`: nil: the user's home. `system`: of a machine without ssh.
    public static func invocation(on t: SSHTarget, controlPath: String, dir: String?, system: String?) -> Invocation {
        if let p = t.page, system == "windows" { return p.at(["load", dir ?? "/C:"]) }
        return SSHCommandLine.exec(t, controlPath: controlPath, command: command(dir: dir.map(SSHCommandLine.shellQuote) ?? "\"$HOME\""))
    }

    static func script(dir: String) -> String {
        "LC_ALL=C; export LC_ALL; if [ ! -r /proc/stat ]; then [ \"$(uname)\" = Darwin ] || exit 3\n\(macScript(dir: dir))\nexit 0; fi; "
            + "echo @load; cat /proc/loadavg; echo @mem; grep -E '^(MemTotal|MemAvailable|SwapTotal|SwapFree):' /proc/meminfo; "
            + "echo @cpu; head -1 /proc/stat; echo @route; cat /proc/net/route; echo @net; cat /proc/net/dev; "
            + "echo @df; df -P \(dir) 2>/dev/null | tail -1"
    }

    /// The same on a Mac (§7.7), in the same sections where the numbers are the same.
    private static func macScript(dir: String) -> String {
        #"""
        echo @load; sysctl -n vm.loadavg | tr -d '{}'
        echo @cpupercent; ps -A -o %cpu= | awk -v n="$(sysctl -n hw.logicalcpu)" '{s+=$1} END {if (n>0) print s/n}'
        echo @mem; vm_stat | awk -v t="$(sysctl -n hw.memsize)" '
          NR==1 {page=$8} /^Anonymous pages/ {a=$3} /^Pages purgeable/ {g=$3} /^Pages wired down/ {w=$4} /^Pages occupied by/ {c=$5}
          END {printf "MemTotal: %.0f\nMemAvailable: %.0f\n", t/1024, (t-(a-g+w+c)*page)/1024}'
        sysctl -n vm.swapusage | awk '{printf "SwapTotal: %.0f\nSwapFree: %.0f\n", $3*1024, $9*1024}'
        i=$(route -n get default 2>/dev/null | awk '/interface:/ {print $2}')
        echo @if; [ -n "$i" ] && netstat -ibn -I "$i" | awk -v i="$i" '/<Link#/ {print i, $(NF-4), $(NF-1); exit}'
        """# + "\necho @df; df -Pk \(dir) 2>/dev/null | tail -1"
    }

    public static func parse(_ output: String) -> ServerSample? {
        var s = ServerSample()
        var section = ""
        var route: [String] = []
        var net: [String] = []
        var sawCPU = false
        for raw in output.split(separator: "\n") {
            let line = String(raw)
            if line.hasPrefix("@") { section = line; continue }
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            switch section {
            case "@load":
                if f.count >= 3, let a = Double(f[0]), let b = Double(f[1]), let c = Double(f[2]) { s.load = [a, b, c] }
            case "@mem":
                guard f.count >= 2, let v = UInt64(f[1]) else { continue }
                switch f[0] {
                case "MemTotal:": s.memTotal = v * 1024
                case "MemAvailable:": s.memAvailable = v * 1024
                case "SwapTotal:": s.swapTotal = v * 1024
                case "SwapFree:": s.swapFree = v * 1024
                default: break
                }
            case "@cpu":
                guard f.first == "cpu" else { continue }
                let n = f.dropFirst().compactMap { UInt64($0) }
                guard n.count >= 5 else { continue }
                // user nice system idle iowait irq softirq steal (guest is inside user).
                s.cpuTotal = n.prefix(8).reduce(0, +)
                s.cpuIdle = n[3] + n[4]
                sawCPU = true
            case "@cpupercent":
                if let v = f.first.flatMap(Double.init) { s.cpuPercent = min(100, v); sawCPU = true }
            case "@if":
                // The name may be of several words.
                if f.count >= 3, let rx = UInt64(f[f.count - 2]), let tx = UInt64(f[f.count - 1]) { s.interface = f.dropLast(2).joined(separator: " "); s.rxBytes = rx; s.txBytes = tx }
            case "@route": route.append(line)
            case "@net": net.append(line)
            case "@df":
                // Filesystem 1024-blocks Used Available Capacity Mounted-on
                if f.count >= 6, let size = UInt64(f[1]), let used = UInt64(f[2]) {
                    s.diskSize = size * 1024
                    s.diskUsed = used * 1024
                    s.diskUsedPercent = Int(f[4].trimmingCharacters(in: CharacterSet(charactersIn: "%")))
                    s.diskMount = f[5...].joined(separator: " ")
                }
            default: break
            }
        }
        guard sawCPU else { return nil }
        // Default route: destination 00000000; the lowest metric wins.
        let defaults = route.dropFirst().compactMap { l -> (String, Int)? in
            let f = l.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard f.count >= 7, f[1] == "00000000" else { return nil }
            return (f[0], Int(f[6]) ?? 0)
        }
        if let d = defaults.min(by: { $0.1 < $1.1 }) { s.interface = d.0 }
        if let iface = s.interface {
            for l in net {
                guard let colon = l.firstIndex(of: ":") else { continue }
                guard l[..<colon].trimmingCharacters(in: .whitespaces) == iface else { continue }
                let f = l[l.index(after: colon)...].split(separator: " ").compactMap { UInt64($0) }
                if f.count >= 9 { s.rxBytes = f[0]; s.txBytes = f[8] }
            }
        }
        return s
    }
}

/// What the status line shows: a sample plus rates against the previous one.
public struct ServerLoad: Equatable, Sendable {
    public var sample: ServerSample
    /// 0…100; nil until two samples exist.
    public var cpuPercent: Double?
    /// Bytes per second on the default-route interface; nil until two samples exist.
    public var rxRate: Double?
    public var txRate: Double?

    public init(_ s: ServerSample, previous p: ServerSample?, seconds: Double) {
        sample = s
        cpuPercent = s.cpuPercent
        if let p, s.cpuTotal > p.cpuTotal {
            let dt = Double(s.cpuTotal - p.cpuTotal)
            let di = Double(s.cpuIdle >= p.cpuIdle ? s.cpuIdle - p.cpuIdle : 0)
            cpuPercent = max(0, min(100, (dt - di) / dt * 100))
        }
        if let p, seconds > 0, s.interface != nil, s.interface == p.interface,
           s.rxBytes >= p.rxBytes, s.txBytes >= p.txBytes {
            rxRate = Double(s.rxBytes - p.rxBytes) / seconds
            txRate = Double(s.txBytes - p.txBytes) / seconds
        }
    }

    public var memUsed: UInt64 { sample.memTotal > sample.memAvailable ? sample.memTotal - sample.memAvailable : 0 }
    public var memPercent: Double { sample.memTotal == 0 ? 0 : Double(memUsed) / Double(sample.memTotal) * 100 }

    /// "1.2G", "512M", "30K" (binary units, one decimal under 10).
    public static func size(_ b: Double) -> String {
        let units = ["B", "K", "M", "G", "T"]
        var v = b, i = 0
        while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
        return i == 0 ? "\(Int(v))B" : (v < 10 ? String(format: "%.1f%@", v, units[i]) : String(format: "%.0f%@", v, units[i]))
    }

    /// One item in the tab strip; hot: above 90 %.
    public struct Segment: Equatable, Sendable {
        public let text: String
        public let isHot: Bool
    }

    /// `CPU 12%  内存 16%`; the disk only when it is nearly full. The rest is in `details`.
    public var segments: [Segment] {
        var out: [Segment] = []
        func add(_ name: String, _ percent: Double) { out.append(.init(text: name + String(format: "%.0f%%", percent), isHot: percent > 90)) }
        if let c = cpuPercent { add("CPU ", c) }
        if sample.memTotal > 0 { add(L("内存 "), memPercent) }
        if let d = sample.diskUsedPercent, d > 90 { add(L("磁盘 "), Double(d)) }
        return out
    }

    public var details: String {
        var l = sample.load.isEmpty ? [] : [String(format: L("负载（1/5/15 分钟）：%.2f  %.2f  %.2f"), sample.load[0], sample.load[1], sample.load[2])]
        if sample.memTotal > 0 {
            l.append(String(format: L("内存：已用 %@ / 共 %@（%.0f%%）"), Self.size(Double(memUsed)), Self.size(Double(sample.memTotal)), memPercent))
        }
        if sample.swapTotal > 0 {
            let used = sample.swapTotal > sample.swapFree ? sample.swapTotal - sample.swapFree : 0
            l.append(L("Swap：已用 \(Self.size(Double(used))) / 共 \(Self.size(Double(sample.swapTotal)))"))
        }
        if let i = sample.interface {
            let rates = rxRate.flatMap { r in txRate.map { "  ↓\(Self.size(r))/s ↑\(Self.size($0))/s" } } ?? ""
            l.append(L("网络：\(i)（默认路由）") + rates)
        }
        if let m = sample.diskMount, let d = sample.diskUsedPercent {
            l.append(L("磁盘：\(m) 已用 \(Self.size(Double(sample.diskUsed))) / 共 \(Self.size(Double(sample.diskSize)))（\(d)%）"))
        }
        return l.joined(separator: "\n")
    }
}
