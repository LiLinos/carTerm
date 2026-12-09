import Foundation
import SSHControl

/// Files through a terminal without anything installed on the server (technical-design.md
/// §6.6): carTerm types a one-off `/bin/sh` command that encodes or decodes the file with
/// whatever the server has, and talks to it with markers in the output.
public enum TerminalTransfer {
    /// A fresh random string for one run: only markers carrying it count.
    public static func nonce() -> String {
        (0..<12).map { _ in String("0123456789abcdef".randomElement()!) }.joined()
    }

    /// The marker the scripts print: OSC 5379, which terminals ignore.
    static func markerPrefix(_ nonce: String) -> [UInt8] { Array("\u{1B}]5379;carterm;\(nonce);".utf8) }

    private static let marker = #"m(){ printf '\033]5379;carterm;%s;%s\007' "$n" "$1";}"#

    /// Prints the file between a start marker (encoding, size, `cksum`) and an end marker,
    /// with the first encoder the server has. $1 the path (relative to the shell's
    /// directory; `~/` is the home), $2 the nonce.
    static let downloadScript: [String] = [
        #"n=$2;f=$1;case $f in "~/"*) f=$HOME/${f#??};;esac"#,
        marker,
        #"if [ -f "$f" ]&&[ -r "$f" ];then :;else m nofile;exit 1;fi"#,
        #"s=$(wc -c <"$f"|tr -d ' ');c=$(cksum <"$f" 2>/dev/null)"#,
        #"if command -v base64 >/dev/null 2>&1;then e=b;elif command -v openssl >/dev/null 2>&1;then e=o;"#
            + #"elif perl -MMIME::Base64 -e1 >/dev/null 2>&1;then e=p;elif python3 -c 1 >/dev/null 2>&1;then e=y;y=python3;"#
            + #"elif python -c 1 >/dev/null 2>&1;then e=y;y=python;elif command -v od >/dev/null 2>&1;then e=x;else m noenc;exit 1;fi"#,
        #"trap 'm cancel;exit 1' INT;if [ $e = x ];then m "start;hex;$s;$c";else m "start;b64;$s;$c";fi"#,
        #"case $e in b) base64 <"$f";;o) openssl base64 <"$f";;"#
            + #"p) perl -MMIME::Base64 -e 'binmode STDIN;$/=\57;while(<STDIN>){print encode_base64($_)}' <"$f";;"#
            + #"y) $y -c 'import sys,base64;i=getattr(sys.stdin,"buffer",sys.stdin);o=getattr(sys.stdout,"buffer",sys.stdout);base64.encode(i,o)' <"$f";;"#
            + #"x) od -An -v -tx1 <"$f";;esac;m end"#,
    ]

    /// Writes the file from blocks typed in (each: a line with its line count, then the
    /// lines, every line starting with `#`), acknowledging each; the last line is
    /// `#0 <cksum>`. $1 the name, $2 the nonce, $3 1 to overwrite.
    static let uploadScript: [String] = [
        "n=$2;f=$1",
        marker,
        #"if [ -e "$f" ]&&[ "$3" = 0 ];then m exists;exit 1;fi"#,
        #"(: >"$f") 2>/dev/null||{ m nowrite;exit 1;}"#,
        #"if echo QUJD|base64 -d >/dev/null 2>&1;then d=b;elif echo QUJD|openssl base64 -d >/dev/null 2>&1;then d=o;"#
            + #"elif perl -MMIME::Base64 -e1 >/dev/null 2>&1;then d=p;elif python3 -c 1 >/dev/null 2>&1;then d=y;y=python3;"#
            + #"elif python -c 1 >/dev/null 2>&1;then d=y;y=python;else d=x;fi"#,
        #"u(){ case $d in b) base64 -d;;o) openssl base64 -d;;p) perl -MMIME::Base64 -ne 'print decode_base64($_)';;"#
            + #"y) $y -c 'import sys,base64;i=getattr(sys.stdin,"buffer",sys.stdin);o=getattr(sys.stdout,"buffer",sys.stdout);o.write(base64.b64decode(i.read()))';;"#
            + #"*) while IFS= read -r l;do printf "$l";done;;esac;}"#,
        #"t=$(stty -g);stty -echo;trap 'stty "$t"' EXIT;trap 'exit 1' INT TERM HUP"#,
        #"if [ $d = x ];then m "start;oct";else m "start;b64";fi"#,
        #"while IFS= read -r k;do k=${k#?};case $k in 0*) break;;esac;head -n "$k"|cut -c2-|u >>"$f"||{ m fail;exit 1;};m ack;done"#,
        #"set -- $k;x=$(cksum <"$f" 2>/dev/null);if [ -z "$x" ]||[ "$x" = "$2 $3" ];then m ok;else rm -f "$f";m bad;fi"#,
    ]

    /// What is typed is short: a terminal in canonical mode takes no more than 1024
    /// characters a line on BSD (4095 on Linux), and a shell may be reading that way (§6.6).
    /// It says "go" and reads the script as lines; carTerm sends them only after the "go",
    /// so they never reach the user's shell. ⌃U clears what stands on the line; the leading
    /// space keeps the command out of most shells' history; `/bin/sh -c` runs it whatever
    /// the login shell (fish, csh).
    static func typed(lines: Int, _ args: [String]) -> Data {
        let boot = #"printf "\033]5379;carterm;%s;go\007" "$2";eval "$(head -n "# + "\(lines))\""
        let line = " /bin/sh -c " + SSHCommandLine.portableQuote(boot) + " carterm "
            + args.map(SSHCommandLine.portableQuote).joined(separator: " ")
        return Data([0x15]) + Data(line.utf8) + Data([0x0D])
    }

    static func lines(_ script: [String]) -> Data { Data((script.joined(separator: "\n") + "\n").utf8) }

    public static func downloadCommand(path: String, nonce: String) -> Data { typed(lines: downloadScript.count, [path, nonce]) }
    public static func uploadCommand(name: String, nonce: String, overwrite: Bool) -> Data {
        typed(lines: uploadScript.count, [name, nonce, overwrite ? "1" : "0"])
    }

    // MARK: "rz: not found"

    /// `rz` or `sz` the shell could not find, from a chunk of output: bash `bash: rz: command
    /// not found`, zsh `zsh: command not found: rz`, dash and busybox `sh: 1: rz: not found`,
    /// fish `fish: Unknown command: rz`, tcsh `rz: Command not found.`. Two `memmem`s when
    /// there is nothing of the kind.
    public static func missingCommand(in bytes: UnsafeRawBufferPointer) -> Zmodem.Direction? {
        guard let base = bytes.baseAddress, bytes.count >= 6 else { return nil }
        for needle in ["not found", "nknown command"] {
            let n = Array(needle.utf8)
            var from = 0
            while from < bytes.count {
                guard let hit = n.withUnsafeBytes({ memmem(base + from, bytes.count - from, $0.baseAddress, n.count) }) else { break }
                let i = base.distance(to: UnsafeRawPointer(hit))
                from = i + n.count
                // The name follows ": " …
                if from + 1 < bytes.count, bytes[from] == 0x3A, bytes[from + 1] == 0x20,
                   let d = direction(word(in: bytes, from: from + 2)) { return d }
                // … or stands before ": " ("command " between, for bash and tcsh).
                var j = i
                for w in ["command ", "Command "] where j >= w.utf8.count
                    && bytes[(j - w.utf8.count)..<j].elementsEqual(w.utf8) { j -= w.utf8.count }
                if j >= 2, bytes[j - 2] == 0x3A, bytes[j - 1] == 0x20, let d = direction(word(in: bytes, before: j - 2)) { return d }
            }
        }
        return nil
    }

    private static func isWordByte(_ b: UInt8) -> Bool {
        (0x30...0x39).contains(b) || (0x41...0x5A).contains(b) || (0x61...0x7A).contains(b) || b == 0x2D || b == 0x5F || b == 0x2E
    }

    /// The word starting at `i`, past quotes and colour sequences.
    private static func word(in b: UnsafeRawBufferPointer, from i: Int) -> String {
        var i = i
        while i < b.count {
            if b[i] == 0x27 || b[i] == 0x22 { i += 1; continue }
            if b[i] == 0x1B, i + 1 < b.count, b[i + 1] == 0x5B {
                i += 2
                while i < b.count, !(0x40...0x7E).contains(b[i]) { i += 1 }
                i += 1
                continue
            }
            break
        }
        var e = i
        while e < b.count, isWordByte(b[e]) { e += 1 }
        return String(decoding: UnsafeRawBufferPointer(rebasing: b[i..<e]), as: UTF8.self)
    }

    /// The word ending just before `end`.
    private static func word(in b: UnsafeRawBufferPointer, before end: Int) -> String {
        var s = end
        while s > 0, isWordByte(b[s - 1]) { s -= 1 }
        return String(decoding: UnsafeRawBufferPointer(rebasing: b[s..<end]), as: UTF8.self)
    }

    private static func direction(_ w: String) -> Zmodem.Direction? {
        switch w {
        case "rz", "lrz": return .upload
        case "sz", "lsz": return .download
        default: return nil
        }
    }

    // MARK: Markers

    /// Splits output into text and carTerm's markers; a marker cut off at the end of a chunk
    /// is held back for the next.
    struct Markers {
        enum Piece: Equatable { case text(Data), marker(String) }
        let prefix: [UInt8]
        private var held: [UInt8] = []

        init(nonce: String) { prefix = TerminalTransfer.markerPrefix(nonce) }

        mutating func scan(_ bytes: UnsafeRawBufferPointer) -> [Piece] {
            var data = held
            data.append(contentsOf: bytes)
            held.removeAll()
            var out: [Piece] = []
            var textStart = 0
            var i = 0
            while i < data.count {
                guard let esc = data[i...].firstIndex(of: 0x1B) else { break }
                i = esc
                let room = data.count - esc
                if room < prefix.count {
                    if data[esc...].elementsEqual(prefix[..<room]) {
                        if esc > textStart { out.append(.text(Data(data[textStart..<esc]))) }
                        held = Array(data[esc...])
                        return out
                    }
                    i += 1
                    continue
                }
                guard data[esc..<(esc + prefix.count)].elementsEqual(prefix) else { i += 1; continue }
                let body = esc + prefix.count
                guard let bel = data[body...].prefix(512).firstIndex(of: 0x07) else {
                    if data.count - body < 512 {
                        if esc > textStart { out.append(.text(Data(data[textStart..<esc]))) }
                        held = Array(data[esc...])
                        return out
                    }
                    i += 1
                    continue
                }
                if esc > textStart { out.append(.text(Data(data[textStart..<esc]))) }
                out.append(.marker(String(decoding: data[body..<bel], as: UTF8.self)))
                i = bel + 1
                textStart = i
            }
            if textStart < data.count { out.append(.text(Data(data[textStart...]))) }
            return out
        }
    }

    /// The mode switches in what was hidden (a line editor's keypad and paste modes), so the
    /// terminal's state stays as the shell left it.
    static func modes(in d: Data) -> Data {
        var out = Data()
        let b = [UInt8](d)
        var i = 0
        while i < b.count {
            guard b[i] == 0x1B, i + 1 < b.count else { i += 1; continue }
            if b[i + 1] == 0x3D || b[i + 1] == 0x3E {
                out.append(contentsOf: b[i...(i + 1)])
                i += 2
                continue
            }
            if b[i + 1] == 0x5B, i + 2 < b.count, b[i + 2] == 0x3F {
                var j = i + 3
                while j < b.count, (0x30...0x39).contains(b[j]) || b[j] == 0x3B { j += 1 }
                if j < b.count, b[j] == 0x68 || b[j] == 0x6C {
                    out.append(contentsOf: b[i...j])
                    i = j + 1
                    continue
                }
            }
            i += 1
        }
        return out
    }

    // MARK: Encodings

    /// Base64 text in pieces, anything outside the alphabet skipped.
    struct Base64Decoder {
        private static let values: [Int8] = {
            var t = [Int8](repeating: -1, count: 256)
            for (i, c) in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8.enumerated() { t[Int(c)] = Int8(i) }
            return t
        }()
        private var acc: UInt32 = 0
        private var n = 0
        private var ended = false

        mutating func feed(_ d: Data) -> [UInt8] {
            var out: [UInt8] = []
            out.reserveCapacity(d.count * 3 / 4)
            for c in d {
                if c == 0x3D { ended = true; flush(&out); continue }
                let v = Self.values[Int(c)]
                guard v >= 0 else { continue }
                if ended { ended = false }
                acc = acc << 6 | UInt32(v)
                n += 1
                if n == 4 {
                    out += [UInt8(acc >> 16 & 0xFF), UInt8(acc >> 8 & 0xFF), UInt8(acc & 0xFF)]
                    acc = 0
                    n = 0
                }
            }
            return out
        }

        /// After padding: what the partial group holds.
        private mutating func flush(_ out: inout [UInt8]) {
            if n == 2 { out.append(UInt8(acc >> 4 & 0xFF)) }
            if n == 3 { out += [UInt8(acc >> 10 & 0xFF), UInt8(acc >> 2 & 0xFF)] }
            acc = 0
            n = 0
        }
    }

    /// `od -An -v -tx1`: pairs of hex digits.
    struct HexDecoder {
        private var high: UInt8?
        mutating func feed(_ d: Data) -> [UInt8] {
            var out: [UInt8] = []
            for c in d {
                let v: UInt8
                switch c {
                case 0x30...0x39: v = c - 0x30
                case 0x61...0x66: v = c - 0x61 + 10
                case 0x41...0x46: v = c - 0x41 + 10
                default: high = nil; continue
                }
                if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
            }
            return out
        }
    }

    /// POSIX `cksum`: CRC-32 (not reflected) over the bytes and then the length.
    struct Cksum {
        private static let table: [UInt32] = (0..<256).map { i in
            var c = UInt32(i) << 24
            for _ in 0..<8 { c = c & 0x8000_0000 != 0 ? c << 1 ^ 0x04C1_1DB7 : c << 1 }
            return c
        }
        private var crc: UInt32 = 0
        private(set) var length: Int64 = 0

        mutating func update<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
            var c = crc
            var n: Int64 = 0
            for b in bytes {
                c = c << 8 ^ Self.table[Int(UInt8(c >> 24) ^ b)]
                n += 1
            }
            crc = c
            length += n
        }

        /// As `cksum` prints it for standard input: "<crc> <length>".
        var value: String {
            var c = crc
            var n = length
            while n > 0 {
                c = c << 8 ^ Self.table[Int(UInt8(c >> 24) ^ UInt8(n & 0xFF))]
                n >>= 8
            }
            return "\(~c) \(length)"
        }
    }

    /// One block of the upload: a count line, then the lines.
    static func block(_ bytes: Data, octal: Bool) -> Data {
        var lines: [String] = []
        if octal {
            var i = bytes.startIndex
            while i < bytes.endIndex {
                let end = min(bytes.endIndex, i + octalLine)
                var s = "#"
                s.reserveCapacity(1 + (end - i) * 4)
                for b in bytes[i..<end] {
                    s += "\\" + String(b >> 6) + String(b >> 3 & 7) + String(b & 7)
                }
                lines.append(s)
                i = end
            }
        } else {
            let text = bytes.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])
            lines = text.split(separator: "\n").map { "#" + $0 }
        }
        return Data(("#\(lines.count)\n" + lines.joined(separator: "\n") + "\n").utf8)
    }

    /// Bytes per line and lines per block: base64 lines of 76 characters, octal lines of 400
    /// (shorter than any terminal's line limit, 1024 on BSD).
    static let base64Block = 57 * 512, octalLine = 100, octalBlock = 100 * 128
}

/// Downloads a server file through the terminal (§6.6).
public final class ShellDownload: TerminalTransferSession, @unchecked Sendable {
    public typealias Place = @Sendable (_ name: String) -> URL?

    private let lock = NSLock()
    private var markers: TerminalTransfer.Markers
    private let send: @Sendable (Data) -> Void
    private let place: Place
    private let note: @Sendable (TransferNote) -> Void
    private let name: String
    private enum Phase { case waiting, receiving, cancelling, over }
    private var phase = Phase.waiting
    private var since = Date()
    private var echo = Data()
    private var hex = false
    private var base64 = TerminalTransfer.Base64Decoder()
    private var hexDecoder = TerminalTransfer.HexDecoder()
    private var sum = TerminalTransfer.Cksum()
    private var expected = ""
    private var file: FileHandle?
    private var url: URL?
    private var lastNote = Date.distantPast
    private var failure: String?

    /// What to type to start it.
    public let command: Data

    public init(path: String, send: @escaping @Sendable (Data) -> Void, place: @escaping Place,
                note: @escaping @Sendable (TransferNote) -> Void) {
        let nonce = TerminalTransfer.nonce()
        markers = TerminalTransfer.Markers(nonce: nonce)
        command = TerminalTransfer.downloadCommand(path: path, nonce: nonce)
        self.send = send
        self.place = place
        self.note = note
        name = ZmodemDownload.safeName(path)
    }

    public func received(_ bytes: UnsafeRawBufferPointer) -> TransferOutput {
        lock.withLock {
            if phase == .over { return TransferOutput(show: Data(bytes), ended: true) }
            var out = TransferOutput()
            for piece in markers.scan(bytes) {
                if out.ended {
                    if case .text(let d) = piece { out.show += d }
                    continue
                }
                switch piece {
                case .text(let d): text(d)
                case .marker(let m): out = marker(m)
                }
            }
            return out
        }
    }

    private func text(_ d: Data) {
        switch phase {
        case .waiting:
            echo.append(d)
            if echo.count > 65536 { echo = echo.suffix(65536) }
        case .receiving:
            since = Date()
            let bytes = hex ? hexDecoder.feed(d) : base64.feed(d)
            guard !bytes.isEmpty, let file else { return }
            do { try file.write(contentsOf: bytes) } catch { fail(L("无法写入：\(error.localizedDescription)")); return }
            sum.update(bytes)
            let now = Date()
            if now.timeIntervalSince(lastNote) > 0.1 {
                lastNote = now
                note(.progress(done: sum.length))
            }
        case .cancelling, .over:
            break
        }
    }

    private func marker(_ m: String) -> TransferOutput {
        let f = m.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        switch f.first {
        case "go" where phase == .waiting:
            send(TerminalTransfer.lines(TerminalTransfer.downloadScript))
            since = Date()
            return TransferOutput()
        case "start" where phase == .waiting && f.count >= 4:
            hex = f[1] == "hex"
            expected = f[3]
            note(.file(name: name, size: Int64(f[2])))
            guard let dest = place(name), FileManager.default.createFile(atPath: dest.path, contents: nil),
                  let h = try? FileHandle(forWritingTo: dest) else {
                failure = L("无法在下载文件夹里创建文件")
                send(Data([0x03]))
                phase = .cancelling
                since = Date()
                return TransferOutput(show: TerminalTransfer.modes(in: echo))
            }
            file = h
            url = dest
            phase = .receiving
            since = Date()
            return TransferOutput(show: TerminalTransfer.modes(in: echo))
        case "end" where phase == .receiving:
            try? file?.close()
            file = nil
            note(.progress(done: sum.length))
            if !expected.isEmpty, sum.value != expected {
                remove()
                return end(L("校验不一致，文件不完整"))
            }
            note(.fileDone(saved: url))
            return end(nil)
        case "nofile":
            return end(L("服务器上找不到这个文件，或没有读取权限"), modes: true)
        case "noenc":
            return end(L("服务器上没有可用的编码工具（base64、openssl、perl、python、od）"), modes: true)
        case "cancel":
            remove()
            return end(failure ?? L("已取消"))
        default:
            return TransferOutput()
        }
    }

    private func remove() {
        try? file?.close()
        file = nil
        if let url { try? FileManager.default.removeItem(at: url) }
        url = nil
    }

    private func end(_ error: String?, modes: Bool = false) -> TransferOutput {
        let shown = modes && phase == .waiting ? TerminalTransfer.modes(in: echo) : Data()
        phase = .over
        note(.finished(error: error))
        return TransferOutput(show: shown, ended: true)
    }

    private func fail(_ message: String) {
        failure = message
        send(Data([0x03]))
        phase = .cancelling
        since = Date()
    }

    public func tick() -> TransferOutput {
        lock.withLock {
            let quiet = Date().timeIntervalSince(since)
            switch phase {
            case .over:
                return TransferOutput(ended: true)
            case .waiting where quiet > 10:
                // Not a shell at its prompt, or no /bin/sh: show what came back instead.
                phase = .over
                note(.finished(error: L("服务器没有响应传输命令")))
                return TransferOutput(show: echo, ended: true)
            case .receiving where quiet > 30:
                fail(L("服务器 30 秒没有输出"))
                return TransferOutput()
            case .cancelling where quiet > 5:
                remove()
                phase = .over
                note(.finished(error: failure ?? L("已取消")))
                return TransferOutput(ended: true)
            default:
                return TransferOutput()
            }
        }
    }

    public func cancel() {
        lock.withLock {
            switch phase {
            case .waiting, .receiving:
                failure = L("已取消")
                send(Data([0x03]))
                phase = .cancelling
                since = Date()
            case .cancelling, .over:
                break
            }
        }
    }
}

/// Uploads a Mac file through the terminal into the shell's directory (§6.6).
public final class ShellUpload: TerminalTransferSession, @unchecked Sendable {
    private let cond = NSCondition()
    private var markers: TerminalTransfer.Markers
    private let send: @Sendable (Data) -> Void
    private let note: @Sendable (TransferNote) -> Void
    private let file: URL
    private let size: Int64
    private enum Phase { case waiting, sending, finishing, over }
    private var phase = Phase.waiting
    private var since = Date()
    private var echo = Data()
    private var acked = 0
    private var blockSizes: [Int] = []
    private var cancelled = false
    private var failure: String?

    public let command: Data

    /// `send` must return once the bytes are on their way (pty) — it paces the blocks.
    public init(file: URL, overwrite: Bool, send: @escaping @Sendable (Data) -> Void, note: @escaping @Sendable (TransferNote) -> Void) {
        let nonce = TerminalTransfer.nonce()
        markers = TerminalTransfer.Markers(nonce: nonce)
        command = TerminalTransfer.uploadCommand(name: file.lastPathComponent, nonce: nonce, overwrite: overwrite)
        self.file = file
        size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        self.send = send
        self.note = note
    }

    public func received(_ bytes: UnsafeRawBufferPointer) -> TransferOutput {
        cond.lock()
        defer { cond.unlock() }
        if phase == .over { return TransferOutput(show: Data(bytes), ended: true) }
        var out = TransferOutput()
        for piece in markers.scan(bytes) {
            if out.ended {
                if case .text(let d) = piece { out.show += d }
                continue
            }
            switch piece {
            case .text(let d):
                if phase == .waiting {
                    echo.append(d)
                    if echo.count > 65536 { echo = echo.suffix(65536) }
                }
            case .marker(let m):
                out = marker(m)
            }
        }
        cond.broadcast()
        return out
    }

    // With the lock held.
    private func marker(_ m: String) -> TransferOutput {
        let f = m.split(separator: ";").map(String.init)
        switch f.first {
        case "go" where phase == .waiting:
            send(TerminalTransfer.lines(TerminalTransfer.uploadScript))
            since = Date()
            return TransferOutput()
        case "start" where phase == .waiting:
            phase = .sending
            since = Date()
            note(.file(name: file.lastPathComponent, size: size))
            let octal = f.count > 1 && f[1] == "oct"
            let t = Thread { [self] in pump(octal: octal) }
            t.name = "dev.carterm.shell-upload"
            t.start()
            return TransferOutput(show: TerminalTransfer.modes(in: echo))
        case "ack":
            since = Date()
            if acked < blockSizes.count {
                acked += 1
                note(.progress(done: Int64(blockSizes[..<acked].reduce(0, +))))
            }
            return TransferOutput()
        case "exists":
            return end(nil, note: .exists, modes: true)
        case "nowrite":
            return end(L("无法在 shell 当前目录里写入这个文件"), modes: true)
        case "fail":
            return end(L("服务器上还原文件失败"))
        case "ok":
            note(.progress(done: size))
            note(.fileDone(saved: nil))
            return end(nil)
        case "bad":
            return end(cancelled ? (failure ?? L("已取消")) : L("校验不一致，服务器上的文件已删除"))
        default:
            return TransferOutput()
        }
    }

    private func end(_ error: String?, note extra: TransferNote? = nil, modes: Bool = false) -> TransferOutput {
        let shown = modes && phase == .waiting ? TerminalTransfer.modes(in: echo) : Data()
        phase = .over
        cond.broadcast()
        if let extra { note(extra) }
        note(.finished(error: error))
        return TransferOutput(show: shown, ended: true)
    }

    /// The sending thread: blocks, never more than two ahead of the acknowledgements.
    private func pump(octal: Bool) {
        let per = octal ? TerminalTransfer.octalBlock : TerminalTransfer.base64Block
        var sum = TerminalTransfer.Cksum()
        guard let fh = try? FileHandle(forReadingFrom: file) else {
            cond.lock(); cancelled = true; failure = L("无法读取 \(file.path)"); cond.unlock()
            send(Data("#0 x x\n".utf8))
            return
        }
        defer { try? fh.close() }
        var sent = 0
        while true {
            cond.lock()
            while !cancelled, phase == .sending, sent - acked >= 2 { cond.wait(until: Date().addingTimeInterval(1)) }
            let stop = cancelled || phase != .sending
            cond.unlock()
            if stop { break }
            guard let chunk = try? fh.read(upToCount: per), !chunk.isEmpty else { break }
            sum.update(chunk)
            cond.lock(); blockSizes.append(chunk.count); cond.unlock()
            send(TerminalTransfer.block(chunk, octal: octal))
            sent += 1
        }
        cond.lock()
        let stop = cancelled
        let running = phase == .sending
        if running { phase = .finishing; since = Date() }
        cond.unlock()
        guard running else { return }
        // The last line: the checksum to compare (a wrong one makes the script delete the file).
        send(Data((stop ? "#0 x x\n" : "#0 \(sum.value)\n").utf8))
    }

    public func tick() -> TransferOutput {
        cond.lock()
        defer { cond.unlock() }
        let quiet = Date().timeIntervalSince(since)
        switch phase {
        case .over:
            return TransferOutput(ended: true)
        case .waiting where quiet > 10:
            phase = .over
            cond.broadcast()
            note(.finished(error: L("服务器没有响应传输命令")))
            return TransferOutput(show: echo, ended: true)
        case .sending where quiet > 30, .finishing where quiet > 30:
            phase = .over
            cond.broadcast()
            note(.finished(error: L("服务器 30 秒没有回应")))
            return TransferOutput(ended: true)
        default:
            return TransferOutput()
        }
    }

    public func cancel() {
        cond.lock()
        var interrupt = false
        switch phase {
        case .waiting:
            // The command has not started reading: interrupt it.
            interrupt = true
            phase = .over
        case .sending, .finishing:
            cancelled = true
            failure = L("已取消")
            cond.broadcast()
        case .over:
            break
        }
        cond.unlock()
        if interrupt {
            send(Data([0x03]))
            note(.finished(error: L("已取消")))
        }
    }
}
