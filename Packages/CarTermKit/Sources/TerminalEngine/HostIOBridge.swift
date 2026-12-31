import Darwin
import Foundation

/// Joins one surface to its program (technical-design.md §4.7). libghostty calls
/// `received` / `resized` on its IO thread; the reader thread calls `output`. The surface
/// pointer is dropped under the lock before the surface is freed, so no write reaches a
/// freed surface.
final class HostIOBridge: @unchecked Sendable {
    /// Held while output is written into the surface, and to drop the surface before it is
    /// freed. Nothing else may take it: the write waits for libghostty's terminal lock, and
    /// libghostty's IO thread calls `received` / `resized` while holding that lock — one lock
    /// for both was an ABBA deadlock (technical-design.md §4.7).
    private let writeLock = NSLock()
    private var surface: UnsafeMutableRawPointer?
    /// The program and the size: callbacks and the main thread, never across a write.
    private let stateLock = NSLock()
    private var program: (any TerminalProgram)?
    private var _size: TerminalSize = (80, 24, 0, 0)
    /// The grid libghostty reported last (the child starts with it).
    var size: TerminalSize { stateLock.withLock { _size } }
    /// Applied to each chunk of output before it reaches the terminal (§4.8 highlighting).
    var transform: (@Sendable (UnsafeRawBufferPointer) -> Data?)?
    /// After each chunk reached the terminal (on the reader thread).
    var afterOutput: (@Sendable () -> Void)?
    /// A terminal without a pty (a tmux pane, technical-design.md §15.3): what the terminal
    /// produces and its grid go here instead. Set before the surface exists; called on
    /// libghostty's IO thread.
    var sink: (@Sendable (Data) -> Void)?
    var onResize: (@Sendable (_ cols: UInt16, _ rows: UInt16) -> Void)?
    /// Sees each chunk of the child's output first and returns what is the terminal's (nil:
    /// all of it). tmux's control stream is taken out here (§15.2). Reader thread.
    private var tap: (@Sendable (UnsafeRawBufferPointer) -> Data?)?
    func setTap(_ t: (@Sendable (UnsafeRawBufferPointer) -> Data?)?) { stateLock.withLock { tap = t } }

    /// Types into the child (commands for tmux in control mode); nothing without a pty.
    func writeToChild(_ data: Data) { stateLock.withLock { program }?.write(data) }

    // MARK: ⌘K (technical-design.md §4.4 清屏)

    /// The key just pressed runs one of libghostty's bindings, or is on its way to the program.
    func keyPressed(isBinding: Bool) { stateLock.withLock { inBinding = isBinding } }
    private var inBinding = false
    /// libghostty's `clear_screen` empties the history, moves the rows of the screen into it
    /// and asks the shell to draw its prompt (a form feed, which ⌃L sends as well). They came
    /// back as soon as the terminal got narrower: out of the history before that prompt.
    private var clearing = false

    func attach(surface: UnsafeMutableRawPointer) { writeLock.withLock { self.surface = surface } }
    func attach(program: any TerminalProgram) { stateLock.withLock { self.program = program } }

    // MARK: For the next run (technical-design.md §20)

    /// The last output, in memory the keeper holds as well. What feeds the terminal writes it.
    private var memory: TerminalMemory?
    private var noted = TerminalOutput.State()
    /// The modes after the last chunk (from the highlighter; reader thread).
    var modesNow: (@Sendable () -> TerminalOutput.State)?
    var isMidway: (@Sendable () -> Bool)?
    var savedCursors: (@Sendable () -> (saved: Int, back: Int?))?

    /// Only between two reads (or before the first).
    func remember(in m: TerminalMemory?) {
        stateLock.withLock { memory = m }
        let z = size
        m?.set(columns: Int(z.cols), rows: Int(z.rows))
        noted = modesNow?() ?? .init()
        m?.set(noted)
    }

    private func remember(_ bytes: UnsafeRawBufferPointer) {
        let (memory, mirrors) = stateLock.withLock { () -> (TerminalMemory?, [Int: (mirror: TerminalMirror, saved: Int)]) in
            outputAt = DispatchTime.now().uptimeNanoseconds
            return (memory, self.mirrors)
        }
        endsInCharacter = Self.endsInCharacter(bytes)
        // For a phone that may come later as well: a picture is sent once.
        let left = pictureLock.withLock { () -> Data? in
            guard TerminalPictures.shared.isOn else { pictures = nil; return nil }
            if pictures == nil { pictures = PictureFilter() }
            return pictures!.take(bytes)
        }
        if !mirrors.isEmpty {
            let copy = left ?? Data(bytes), full = modesNow?().full ?? false
            let back = savedCursors?().back
            for m in mirrors.values {
                if !copy.isEmpty { m.mirror(.output(copy, fullScreen: full)) }
                // To a place that no picture tells of.
                if let back, back <= m.saved { m.mirror(.outdated) }
            }
        }
        guard let memory else { return }
        memory.append(bytes)
        if let now = modesNow?(), now != noted { noted = now; memory.set(now) }
    }

    // MARK: For a phone (technical-design.md §21.3)

    private let pictureLock = NSLock()
    private var pictures: PictureFilter?
    /// The pictures shown now, as the phone is told of them. While the output is held.
    var pictureNotes: Data { pictureLock.withLock { pictures?.allNotes ?? Data() } }

    /// Each gets a copy of all that is written into the terminal.
    private var mirrors: [Int: (mirror: TerminalMirror, saved: Int)] = [:]
    /// While the output is held, or to end it.
    func setMirror(_ id: Int, _ m: TerminalMirror?) {
        let saved = m == nil ? 0 : savedCursors?().saved ?? 0
        stateLock.withLock { mirrors[id] = m.map { ($0, saved) } }
    }

    /// What was written last ends within a character or a sequence: a question put to the
    /// terminal there would be taken for its rest. While the output is held.
    var endsMidway: Bool { endsInCharacter || isMidway?() ?? false }
    private var endsInCharacter = false
    static func endsInCharacter(_ b: UnsafeRawBufferPointer) -> Bool {
        for back in 1...3 where back <= b.count {
            let c = b[b.count - back]
            if c & 0xC0 == 0x80 { continue }
            return (c >= 0xF0 ? 4 : c >= 0xE0 ? 3 : c >= 0xC0 ? 2 : 1) > back
        }
        return false
    }

    /// The terminal is being asked: its answers go to the question, the rest where it always goes.
    private var question: TerminalQuestion?
    /// false: the answers to the last one are still on their way.
    func ask(_ q: TerminalQuestion) -> Bool {
        stateLock.withLock {
            if let old = question, !old.isComplete, !old.isOld { return false }
            question = q
            return true
        }
    }

    private var outputAt: UInt64 = 0

    /// Tells the program the size of its new terminal. `redrawing`: also when it is the old
    /// one, by way of another size. One after the other: `less`, told of the second while it
    /// draws for the first, stops there and drops the next key.
    func resizeChild(redrawing: Bool) {
        let (p, z) = stateLock.withLock { (program, _size) }
        guard redrawing, z.rows > 1 else { p?.resize(z); return }
        p?.resize((z.cols, z.rows - 1, z.pxWidth, z.pxHeight))
        let start = DispatchTime.now().uptimeNanoseconds
        @Sendable func whenDrawn() {
            Self.quiet.asyncAfter(deadline: .now() + 0.02) { [self] in
                let now = DispatchTime.now().uptimeNanoseconds, last = max(start, stateLock.withLock { outputAt })
                if now - start < 1_000_000_000, now < last + 100_000_000 { whenDrawn() } else { resizeChild(redrawing: false) }
            }
        }
        whenDrawn()
    }
    private static let quiet = DispatchQueue(label: "dev.carterm.redraw")

    var itsProgram: (any TerminalProgram)? { stateLock.withLock { program } }
    func keepAgain() {
        let (p, m) = stateLock.withLock { (program, memory) }
        p?.keep(m)
    }

    /// When the main thread was done with what it was at as the terminal was made.
    private var placedAt: Date?
    func placed() { stateLock.withLock { placedAt = Date() } }

    /// Waits for the grid a program was left with: the view gets its place once all tabs of a
    /// launch are made, and its size a moment later; at most `limit` seconds from there.
    /// Reader thread.
    func waitForGrid(columns: Int, rows: Int, limit: Double) {
        let start = Date()
        while Date().timeIntervalSince(start) < 20 {
            let (z, at) = stateLock.withLock { (_size, placedAt) }
            if let at, Int(z.cols) == columns && Int(z.rows) == rows || Date().timeIntervalSince(at) > limit { return }
            usleep(4000)
        }
    }

    /// Bytes that the terminal, or one like it, has shown before: queries in them are not
    /// answered again. Never on the main thread: libghostty may wait for it here.
    func replay(_ data: Data) {
        guard !data.isEmpty else { return }
        writeLock.withLock {
            guard let s = surface else { return }
            data.withUnsafeBytes { TerminalEngine.replay(s, $0) }
        }
        data.withUnsafeBytes { remember($0) }
        afterOutput?()
    }

    /// What the program printed while no carTerm was there (technical-design.md §23.8). Coloured
    /// like any output, but it was read and answered then: nothing in it is answered or acted
    /// on now. Reader thread. Returns the beginning of something whose rest is still to come.
    func catchUp(_ data: Data) -> Data {
        data.withUnsafeBytes { all in
            var cut = TerminalScreen.unfinished(all)
            // A picture on its way, say: the terminal itself is in the middle of it.
            if cut > 4096 { cut = 0 }
            let end = all.count - cut
            var from = 0
            while from < end {
                var to = min(from + 8192, end)
                if to < end, let line = all[from..<to].lastIndex(of: 0x0A) { to = line + 1 }
                let piece = UnsafeRawBufferPointer(rebasing: all[from..<to])
                from = to
                autoreleasepool {
                    note(piece, answering: false)
                    replay(transformPast?(piece, from > end - Self.colouredPast) ?? Data(piece))
                }
            }
            return Data(all[end...])
        }
    }
    /// Of a long time away, the last: colouring takes far longer than the terminal does.
    private static let colouredPast = 1 << 20
    /// As `transform`, for `catchUp`; false: too long ago to be coloured.
    var transformPast: (@Sendable (UnsafeRawBufferPointer, Bool) -> Data?)?

    // MARK: Output held back (technical-design.md §13 快速选取)

    /// While something is picked on the screen, what is on it stays: the reader thread waits
    /// before it goes on, and the program with it once the kernel's buffer is full.
    private let gate = NSCondition()
    /// Each on its own: a picture for a phone taken during a pick does not let the output go.
    enum Holder { case pick, picture }
    private var holders = Set<Holder>()
    private var held: Bool { !holders.isEmpty }
    private var writing = false

    /// False: output is on its way in right now and does not end soon.
    func hold(_ who: Holder = .pick) -> Bool {
        gate.lock()
        defer { gate.unlock() }
        holders.insert(who)
        let limit = Date(timeIntervalSinceNow: 0.2)
        while writing { if !gate.wait(until: limit) { holders.remove(who); gate.broadcast(); return false } }
        return true
    }
    func resume(_ who: Holder = .pick) {
        gate.lock()
        holders.remove(who)
        gate.broadcast()
        gate.unlock()
    }
    /// The terminal is going: whoever holds its output.
    func resumeAll() {
        gate.lock()
        holders = []
        gate.broadcast()
        gate.unlock()
    }
    /// Nothing is made of a chunk before it may be shown.
    private func waitWhileHeld() {
        gate.lock()
        while held { gate.wait() }
        gate.unlock()
    }
    private func passing(_ body: () -> Void) {
        gate.lock()
        while held || writing { gate.wait() }
        writing = true
        gate.unlock()
        body()
        gate.lock()
        writing = false
        gate.broadcast()
        gate.unlock()
    }

    /// Before the surface is freed: no more output (waits for a write in progress); returns
    /// the program to hang up on.
    func detach() -> (any TerminalProgram)? {
        resumeAll()
        stateLock.withLock { mirrors = [:]; question = nil }
        writeLock.withLock { surface = nil }
        return stateLock.withLock {
            defer { program = nil; takeover = nil; watch = nil }
            return program
        }
    }

    var foregroundPID: pid_t? { stateLock.withLock { program }?.foregroundPID }
    var atShellPrompt: Bool { stateLock.withLock { program }?.atShellPrompt ?? false }
    var readsSecret: Bool { stateLock.withLock { program }?.readsSecret ?? false }

    /// Light/dark reports (technical-design.md §4.10) say what the terminal's colours are.
    private var dark = true
    /// Until then (uptime ns), reports were caused by carTerm's own config change: they do not
    /// go to a shell at its prompt, nor to a tmux pane, whose theme notices tmux sends itself.
    private var quietUntil: UInt64 = 0
    /// The terminal's colours are about to change to `dark` (or light) by carTerm.
    func schemeChanging(dark: Bool, quietFor seconds: Double = 2) {
        stateLock.withLock {
            self.dark = dark
            quietUntil = DispatchTime.now().uptimeNanoseconds + UInt64(seconds * 1e9)
        }
    }
    /// A new terminal's colours (nothing to quiet: no program has asked yet).
    func setScheme(dark: Bool) { stateLock.withLock { self.dark = dark } }

    /// A carriage return went to the child (Return pressed, or pasted): a command may have
    /// run. libghostty's IO thread.
    private var _onReturn: (@Sendable () -> Void)?
    var onReturn: (@Sendable () -> Void)? {
        get { stateLock.withLock { _onReturn } }
        set { stateLock.withLock { _onReturn = newValue } }
    }

    // MARK: A transfer in the terminal (technical-design.md §6.6)

    /// Sees each chunk of output (after the tap, before colouring) for the start of a
    /// transfer. Reader thread.
    private var watch: TerminalWatch?
    func setWatch(_ w: TerminalWatch?) { stateLock.withLock { watch = w } }
    /// While set, it gets the output instead of the terminal and the input instead of the child.
    private var takeover: TerminalTakeover?
    /// For the takeover: show, send, release.
    let port = TerminalPort()
    init() { port.bridge = self }

    var isTakenOver: Bool { stateLock.withLock { takeover != nil } }

    func take(_ t: TerminalTakeover) -> Bool {
        stateLock.withLock {
            guard takeover == nil else { return false }
            takeover = t
            return true
        }
    }

    func release(_ t: TerminalTakeover?) {
        stateLock.withLock { if t == nil || takeover === t { takeover = nil } }
    }

    /// Text for the terminal from the takeover, on any thread but libghostty's IO thread
    /// (which calls `received` while holding the terminal's lock this write waits for).
    func show(_ data: Data) {
        guard !data.isEmpty else { return }
        passing {
            writeLock.withLock {
                guard let s = surface else { return }
                data.withUnsafeBytes { TerminalEngine.write(s, $0) }
            }
            data.withUnsafeBytes { remember($0) }
        }
        afterOutput?()
    }

    /// Bytes for the child from the takeover. `wait`: until they are in the kernel (a pty);
    /// a tmux pane's input is queued either way.
    func send(_ data: Data, wait: Bool) {
        guard !data.isEmpty else { return }
        if let p = stateLock.withLock({ program }) {
            if wait { p.writeAndWait(data) } else { p.write(data) }
        } else {
            sink?(data)
        }
    }

    /// libghostty → child (keys, paste, replies). On libghostty's IO thread.
    func received(_ bytes: UnsafeRawBufferPointer) {
        guard bytes.count > 0 else { return }
        if let q = stateLock.withLock({ question }) {
            let others = q.take(bytes)
            if q.isComplete { stateLock.withLock { if question === q { question = nil } } }
            if !others.isEmpty { others.withUnsafeBytes { passOn($0) } }
            return
        }
        passOn(bytes)
    }

    private func passOn(_ bytes: UnsafeRawBufferPointer) {
        if let t = stateLock.withLock({ takeover }) {
            t.input(bytes)
            return
        }
        if bytes.contains(0x0D), let r = onReturn { r() }
        if bytes.count == 1, bytes[0] == 0x0C { stateLock.withLock { clearing = inBinding } }
        let (p, quiet, dark) = stateLock.withLock { (program, DispatchTime.now().uptimeNanoseconds < quietUntil, self.dark) }
        var data = Data(bytes)
        if SchemeReport.contains(data) {
            data = quiet && p?.atShellPrompt ?? true ? SchemeReport.strip(data) : SchemeReport.setting(data, dark: dark)
            if data.isEmpty { return }
        }
        if let p { p.write(data) } else { sink?(data) }
    }

    /// On libghostty's IO thread.
    func resized(cols: UInt16, rows: UInt16, pxWidth: UInt32, pxHeight: UInt32) {
        let (p, m, mirrors) = stateLock.withLock { () -> ((any TerminalProgram)?, TerminalMemory?, [Int: (mirror: TerminalMirror, saved: Int)]) in
            let new = _size.cols != cols || _size.rows != rows
            _size = (cols, rows, pxWidth, pxHeight)
            resize += 1
            redraw = .asked
            return (program, memory, new ? self.mirrors : [:])
        }
        for m in mirrors.values { m.mirror(.outdated) }
        let n = stateLock.withLock { resize }
        p?.resize((cols, rows, pxWidth, pxHeight))
        m?.set(columns: Int(cols), rows: Int(rows))
        onResize?(cols, rows)
        // Nobody draws anything for it (a program that only prints): the lines are cut anew.
        Self.quiet.asyncAfter(deadline: .now() + 0.04) { [self] in
            if stateLock.withLock({ resize == n && redraw == .asked }) { onRedrawn?() }
        }
    }

    // MARK: The prompt drawn again (technical-design.md §4.4)

    /// After a new size libghostty goes on showing its last picture until the shell says that
    /// its prompt is drawn (OSC 133 B), for half a second at most. powerlevel10k never says it:
    /// every change of the layout stood still that long. Said for it, as soon as it is done.
    private enum Redraw { case none, asked, coming }
    private var redraw = Redraw.none
    private var resize = 0
    /// The shell begins to draw; and what is missing at the end (nil: nothing). Reader thread.
    var promptBegins: (@Sendable () -> Void)?
    var promptEnd: (@Sendable () -> Data?)?
    /// The terminal shows its lines at the new size. Any thread.
    var onRedrawn: (@Sendable () -> Void)?
    /// The pieces of one redraw follow each other within a fraction of a millisecond.
    static let redrawGap: Int32 = 4

    /// Reader thread, before it waits for more output.
    func waiting(_ hasMore: (Int32) -> Bool) {
        guard stateLock.withLock({ redraw == .coming }), !hasMore(Self.redrawGap) else { return }
        stateLock.withLock { if redraw == .coming { redraw = .none } }
        if let end = promptEnd?() {
            passing {
                writeLock.withLock {
                    guard let s = surface else { return }
                    end.withUnsafeBytes { TerminalEngine.write(s, $0) }
                }
            }
        }
        onRedrawn?()
    }

    // MARK: Programs a server keeps (technical-design.md §23.7)

    /// Told of what is in the output for carTerm; `true`: what the terminal showed is about to
    /// be written, `false`: it has been. Reader thread; set before the program starts.
    private var serverPast: (scanner: ServerPast, missing: Data, front: @Sendable (String) -> Void, told: @Sendable (ServerTerminal, Bool) -> Void)?
    /// `missing`: said in place of what the terminal showed when that is gone. `front`: told what
    /// is in front there, by a machine without ssh.
    func watchForPast(missing: Data, front: @escaping @Sendable (String) -> Void, _ told: @escaping @Sendable (ServerTerminal, Bool) -> Void) { serverPast = (ServerPast(), missing, front, told) }

    /// Child → terminal, on the reader thread. Colouring happens before the write lock.
    func output(_ bytes: UnsafeRawBufferPointer, write: (UnsafeMutableRawPointer, UnsafeRawBufferPointer) -> Void) {
        guard let told = serverPast?.told, let (chunk, pieces) = serverPast?.scanner.take(bytes) else { return printed(bytes, write: write) }
        guard let chunk else { return printed(bytes, write: write) }
        for p in pieces {
            switch p {
            case .output(let r): chunk.withUnsafeBytes { printed(UnsafeRawBufferPointer(rebasing: $0[r]), write: write) }
            case .new: told(.new, false)
            case .front(let f): serverPast?.front(f)
            case .missing:
                replay(serverPast?.missing ?? Data())
                told(.missing, false)
            case .past(let d):
                guard let past = ServerPast.unpacked(d) else { continue }
                waitWhileHeld()
                told(.back, true)
                let rest = catchUp(TerminalScreen.following(past, palette: [:]))
                if !rest.isEmpty { replay(rest) }
                told(.back, false)
            }
        }
    }

    private func printed(_ bytes: UnsafeRawBufferPointer, write: (UnsafeMutableRawPointer, UnsafeRawBufferPointer) -> Void) {
        waitWhileHeld()
        if let t = stateLock.withLock({ tap }), let own = t(bytes) {
            if !own.isEmpty { own.withUnsafeBytes { deliver($0, write: write) } }
            return
        }
        deliver(bytes, write: write)
    }

    private func deliver(_ bytes: UnsafeRawBufferPointer, write: (UnsafeMutableRawPointer, UnsafeRawBufferPointer) -> Void) {
        let (w, current) = stateLock.withLock { (watch, takeover) }
        if let current {
            current.output(bytes)
            return
        }
        if let w, let (shown, t) = w(bytes, port), take(t) {
            let n = max(0, min(shown, bytes.count))
            if n > 0 { plain(UnsafeRawBufferPointer(rebasing: bytes[..<n]), write: write) }
            if n < bytes.count { t.output(UnsafeRawBufferPointer(rebasing: bytes[n...])) }
            return
        }
        plain(bytes, write: write)
    }

    /// What a program says about itself (OSC 7501, §5.9), nil when the terminal was reset.
    /// Reader thread; the same report twice in a row comes once.
    var onProgramReport: (@Sendable (ProgramReport?) -> Void)?
    private var statusScanner = ProgramStatusScanner()
    private var lastReport: ProgramReport??

    private func note(_ bytes: UnsafeRawBufferPointer, answering: Bool) {
        for f in statusScanner.scan(bytes) {
            let report: ProgramReport?
            switch f {
            // Before libghostty sees this chunk: a program that asks for the device attributes
            // right after takes their answer coming first for a no. In a tmux pane tmux itself
            // gives that answer at once; ours would come too late, as stray input.
            case .query: if answering { stateLock.withLock { program }?.write(ProgramStatusScanner.answer) }; continue
            case .report(let r): report = r
            case .reset: report = nil
            }
            guard lastReport != .some(report) else { continue }
            lastReport = .some(report)
            onProgramReport?(report)
        }
    }

    private func plain(_ bytes: UnsafeRawBufferPointer, write: (UnsafeMutableRawPointer, UnsafeRawBufferPointer) -> Void) {
        note(bytes, answering: true)
        if stateLock.withLock({ () -> Bool in defer { if redraw == .asked { redraw = .coming } }; return redraw == .asked }) { promptBegins?() }
        let clears = stateLock.withLock { defer { clearing = false }; return clearing } && isMidway?() != true
        passing {
            let coloured = transform?(bytes)
            writeLock.withLock {
                guard let s = surface else { return }
                if clears { Self.eraseHistory.withUnsafeBytes { write(s, $0) } }
                if let coloured {
                    coloured.withUnsafeBytes { write(s, $0) }
                } else {
                    write(s, bytes)
                }
            }
            if clears { Self.eraseHistory.withUnsafeBytes { remember($0) } }
            if let coloured { coloured.withUnsafeBytes { remember($0) } } else { remember(bytes) }
        }
        afterOutput?()
    }
    private static let eraseHistory = Data("\u{1B}[3J".utf8)
}
