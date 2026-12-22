import CarTermPTY
import Darwin
import Foundation
import Testing
@testable import TerminalEngine

/// Programs that outlive carTerm (technical-design.md §20): the keeper, here on a thread, and
/// the reader threads that stop for the next run and go on in it.
@Suite struct ProgramKeeperTests {
    final class Read: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var code: Int32?
        func add(_ b: UnsafeRawBufferPointer) { lock.withLock { data.append(contentsOf: b) } }
        func over(_ c: Int32) { lock.withLock { code = c } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
        var exit: Int32? { lock.withLock { code } }
    }
    final class Served: @unchecked Sendable {
        private let lock = NSLock()
        private var over = 0
        var ended: Int { lock.withLock { over } }
        func end() { lock.withLock { over += 1 } }
    }

    func until(_ seconds: Double = 4, _ done: () -> Bool) async -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(5)) }
        return done()
    }

    func keeper(_ served: Served, _ path: String) -> ProgramKeeper {
        ProgramKeeper(path: path) { listener in
            let l = dup(listener)
            Thread.detachNewThread { carterm_keeper_serve(l); close(l); served.end() }
            return (0, 0)
        }
    }
    func newPath() -> String { NSTemporaryDirectory() + "k\(UInt32.random(in: 0 ... .max))" }

    /// The keeper may not have seen yet that the first carTerm is gone.
    func taken(_ path: String) async -> (held: [ProgramKeeper.Held], isOver: () -> Void)? {
        for _ in 0..<200 {
            if let t = ProgramKeeper.take(from: path) { return t }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    static let counting = "i=0; while [ $i -lt 400 ]; do echo \"n$i.\"; i=$((i+1)); sleep 0.005; done"
    func spawn(_ script: String, id: UUID = UUID(), keeper: ProgramKeeper? = nil) -> HostPTY? {
        HostPTY.spawn(argv: ["/bin/sh", "-c", script], environment: ["PATH": "/usr/bin:/bin"], cwd: "/", cols: 80, rows: 24, id: id, keeper: keeper)
    }

    /// The program of a carTerm that went goes on in the next one: nothing it printed is
    /// missing or comes twice.
    @Test func goesOnInTheNextRun() async throws {
        let served = Served(), path = newPath(), id = UUID(), stop = HostPTY.Stop(), first = Read()
        let k = keeper(served, path)
        let pty = try #require(spawn(Self.counting, id: id, keeper: k))
        pty.keep(nil)
        pty.start(stop: stop, output: first.add, exit: { c, _ in first.over(c) })
        #expect(await until { first.text.contains("n20.") })
        stop.ask()
        #expect(await until { pty.atRest != nil })
        let seen = first.text
        var screen = TerminalScreen(columns: 80, rows: 24, main: .init(text: Data("shown".utf8)))
        screen.unfinished = try #require(pty.atRest)
        pty.keep(try #require(TerminalMemory.holding(screen)))
        // Someone else asks while this carTerm is there: turned away.
        k.flush()
        #expect(ProgramKeeper.take(from: path) == nil)
        k.leaveForTests()

        let left = try #require(await taken(path))
        #expect(left.held.map(\.id) == [id])
        let h = try #require(left.held.first)
        guard case .screen(let s)? = h.memory.flatMap({ TerminalMemory.content(of: $0) }) else { Issue.record("no screen"); return }
        #expect(s == screen)
        let next = Read(), again = HostPTY.adopt(h, keeper: nil), rest = s.unfinished
        #expect(again.pid == pty.pid)
        again.start(first: { rest }, output: next.add, exit: { c, _ in next.over(c) })
        #expect(await until(8) { next.exit != nil })
        let all = String(seen.dropLast(rest.count)) + next.text
        #expect(all.split(separator: "\r\n").map(String.init) == (0..<400).map { "n\($0)." })
        #expect(next.exit == 0)
        left.isOver()
        #expect(first.text == seen)
        // Told to end, and holding nothing.
        #expect(await until { served.ended == 1 })
        #expect(!FileManager.default.fileExists(atPath: path))
        stop.takeBack()
    }

    /// carTerm does not go after all: reading goes on where it stopped.
    @Test func readsOn() async throws {
        let stop = HostPTY.Stop(), read = Read()
        let pty = try #require(spawn(Self.counting))
        pty.start(stop: stop, output: read.add, exit: { c, _ in read.over(c) })
        for n in [10, 60] {
            #expect(await until { read.text.contains("n\(n).") })
            stop.ask()
            #expect(await until { pty.atRest != nil })
            let there = read.text
            try await Task.sleep(for: .milliseconds(60))
            #expect(read.text == there)
            stop.takeBack()
        }
        #expect(await until(8) { read.exit != nil })
        #expect(read.text.split(separator: "\r\n").count == 400)
    }

    /// What a program printed before it ended is still there; and the reader of a program that
    /// is not our child leaves our children alone.
    @Test func aProgramThatEndedMeanwhile() async throws {
        let served = Served(), path = newPath(), k = keeper(served, path)
        let pty = try #require(spawn("printf 'last words'", keeper: k))
        pty.keep(nil)
        k.flush()
        try await Task.sleep(for: .milliseconds(150))
        k.leaveForTests()
        let left = try #require(await taken(path))
        let held = try #require(left.held.first), read = Read()
        let again = HostPTY.adopt(held, keeper: nil)
        again.start(output: read.add, exit: { c, _ in read.over(c) })
        #expect(await until { read.exit != nil })
        #expect(read.text == "last words")
        left.isOver()
        // Still ours to collect.
        let own = Read()
        pty.start(output: own.add, exit: { c, _ in own.over(c) })
        #expect(await until { own.exit != nil })
    }

    /// Nothing to hold and nobody there: it does not stay.
    @Test func endsByItself() async throws {
        let served = Served(), k = keeper(served, newPath())
        let pty = try #require(spawn("sleep 5", keeper: k))
        pty.keep(nil)
        k.flush()
        pty.dropFromKeeper()
        k.flush()
        #expect(served.ended == 0)
        k.leaveForTests()
        #expect(await until { served.ended == 1 })
        pty.start(output: { _ in }, exit: { _, _ in })
        pty.terminate()
    }

    @Test func aSequenceCutByTheStop() async throws {
        let stop = HostPTY.Stop(), read = Read()
        let pty = try #require(spawn("printf 'a\\033[38;5'; sleep 0.4; printf ';1mb'; sleep 1"))
        pty.start(stop: stop, output: read.add, exit: { c, _ in read.over(c) })
        #expect(await until { read.text.hasSuffix("38;5") })
        stop.ask()
        #expect(await until { pty.atRest != nil })
        #expect(pty.atRest == Data("\u{1B}[38;5".utf8))
        stop.takeBack()
        #expect(await until { read.text.hasSuffix(";1mb") })
        pty.terminate()
    }

    // MARK: The last output

    func content(_ m: TerminalMemory) -> TerminalOutput? {
        guard case .output(let o)? = TerminalMemory.content(of: m.fd) else { return nil }
        return o
    }

    @Test func theLastOutput() throws {
        let m = try #require(TerminalMemory.forOutput())
        m.set(columns: 100, rows: 30)
        let line = "0123456789abcdef\r\n"
        Data(line.utf8).withUnsafeBytes { m.append($0) }
        var o = try #require(content(m))
        #expect(o.bytes == Data(line.utf8) && !o.isCut && o.columns == 100 && o.rows == 30)
        #expect(o.sequences == o.bytes)
        // More than it holds, in pieces that do not end with it.
        var all = Data(line.utf8)
        for i in 0..<20000 {
            let d = Data("line \(i) \(String(repeating: "x", count: i % 37))\r\n".utf8)
            d.withUnsafeBytes { m.append($0) }
            all.append(d)
        }
        o = try #require(content(m))
        #expect(o.isCut && o.bytes == all.suffix(TerminalMemory.outputCapacity))
        // Shown from the first whole line on.
        #expect(String(decoding: o.sequences, as: UTF8.self).hasPrefix("line "))
        // One write larger than all of it.
        let big = Data((0..<TerminalMemory.outputCapacity + 777).map { UInt8($0 & 0x7F) })
        big.withUnsafeBytes { m.append($0) }
        #expect(content(m)?.bytes == big.suffix(TerminalMemory.outputCapacity))
    }

    @Test func theStateInItsWords() {
        var s = TerminalOutput.State()
        #expect(TerminalOutput.State(text: s.text) == s)
        s.full = true
        s.modes = TerminalModes(on: [1, 1002, 1006, 2004], off: [25], ansi: [4])
        s.mainKeys = [1, 5]
        s.fullKeys = [31]
        #expect(TerminalOutput.State(text: s.text) == s)
        #expect(TerminalOutput.State(text: "x") == nil)
    }

    static func output(_ text: String, cut: Bool, _ change: (inout TerminalOutput.State) -> Void = { _ in }) -> String {
        var o = TerminalOutput(columns: 80, rows: 24)
        o.bytes = Data(text.replacingOccurrences(of: "^", with: "\u{1B}").utf8)
        o.isCut = cut
        change(&o.state)
        return String(decoding: o.sequences, as: UTF8.self).replacingOccurrences(of: "\u{1B}", with: "^")
    }

    /// A full-screen program's drawing is left out: it draws again.
    @Test func fullScreenPrograms() {
        #expect(Self.output("$ vim^[?1049hdrawing", cut: false) { $0.full = true; $0.mainKeys = [1]; $0.fullKeys = [5]; $0.modes.set(1006, true) }
            == "$ vim^[=0;1u^[>1u^[0m^[?1049h^[2J^[H^[>5u^[?1006h")
        // The way in is no longer there: neither is the text before it.
        #expect(Self.output("drawing\nmore", cut: true) { $0.full = true } == "^[=0;1u^[0m^[?1049h^[2J^[H")
        // It ended since: from there on.
        #expect(Self.output("drawing\nmore^[?1049l$ ls\r\na b", cut: true) { $0.modes.set(2004, true) } == "$ ls\r\na b^[=0;1u^[?2004h")
        // Another one came and went after the text began.
        #expect(Self.output("ne\n$ less^[?1049hx^[?1049l$ ", cut: true) == "$ less^[?1049hx^[?1049l$ ^[=0;1u")
    }
}
