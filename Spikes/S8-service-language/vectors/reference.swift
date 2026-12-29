// The answers of carTerm's own parser (TmuxProtocol.swift), for the others to be compared with:
//   xcrun swiftc TmuxProtocol.swift reference.swift -parse-as-library -o reference
import Foundation

enum SavedTab { static func cleanedName(_ s: String) -> String? { s } }

@main struct Reference {
    static func hex(_ d: some Sequence<UInt8>) -> String { let s = d.map { String(format: "%02x", $0) }.joined(); return s.isEmpty ? "-" : s }
    static func h(_ s: String) -> String { hex(s.utf8) }
    static func main() {
        var p = TmuxLineParser()
        while let l = readLine() {
            if l.isEmpty { p = TmuxLineParser(); print(""); continue }
            var d = Data(), i = l.startIndex
            while i < l.endIndex { let j = l.index(i, offsetBy: 2); d.append(UInt8(l[i..<j], radix: 16)!); i = j }
            for e in p.feed(d) {
                switch e {
                case .output(let p, let d): print("output \(p) \(hex(d))")
                case .block(let ok, let own, let lines): print((["block", ok ? "ok" : "error", own ? "own" : "other", "\(lines.count)"] + lines.map(h)).joined(separator: " "))
                case .layoutChanged(let w, let l, let v): print("layout \(w) \(h(l)) \(h(v))")
                case .windowsChanged: print("windows")
                case .windowRenamed(let w, let n): print("renamed \(w) \(h(n))")
                case .activePaneChanged(let w, let p): print("pane \(w) \(p)")
                case .activeWindowChanged(let w): print("window \(w)")
                case .sessionChanged(let i, let n): print("session \(i) \(h(n))")
                case .sessionRenamed(let n): print("session-renamed \(h(n))")
                case .paused(let p): print("paused \(p)")
                case .subscription(let n, let p, let v): print("subscription \(h(n)) \(p.map(String.init) ?? "-") \(h(v))")
                case .exit(let r): print(r.map { "exit \(h($0))" } ?? "exit")
                case .other(let s): print("other \(h(s))")
                }
            }
        }
    }
}
