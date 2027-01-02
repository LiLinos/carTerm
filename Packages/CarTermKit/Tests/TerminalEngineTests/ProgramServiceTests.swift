import Darwin
import Foundation
import Testing
import TestSupport
@testable import TerminalEngine

private let serviceProgram = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path + "/../../../../build/service/carterm-service"

/// The service (technical-design.md §23.8), as `make service` built it: programs that go on
/// while no carTerm is there. Not run where there is none.
@Suite(.enabled(if: access(serviceProgram, X_OK) == 0)) struct ProgramServiceTests {
    typealias Read = ProgramKeeperTests.Read

    static let look = TerminalLook(foreground: [1, 2, 3], background: [250, 251, 252], dark: false, name: "test 1")
    static let size: TerminalSize = (80, 24, 800, 480)

    func until(_ seconds: Double = 5, _ done: () -> Bool) async -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(5)) }
        return done()
    }

    /// One carTerm after the other, with the same service.
    final class Runs {
        let path = testFolder.path + "/s\(UInt32.random(in: 0 ... .max))"
        private(set) var service: ProgramService
        private(set) var stop = HostPTY.Stop()
        init() throws { service = try #require(ProgramService(program: serviceProgram, path: path)); service.isOn = true }
        func next() throws { stop = .init(); service = try #require(ProgramService(program: serviceProgram, path: path)); service.isOn = true }

        func open(_ script: String, id: UUID = UUID(), stop: HostPTY.Stop? = nil) -> HostPTY? {
            service.open(id, argv: ["/bin/sh", "-c", script], environment: ["PATH": "/usr/bin:/bin"], directory: "/", size: ProgramServiceTests.size)
                .map { HostPTY($0, id: id, keeper: nil, service: service, stop: stop ?? self.stop) }
        }
        func attach(_ id: UUID, _ want: ProgramPast.What = .rest) -> (HostPTY, ProgramPast)? {
            service.attach(id, want: want).map { (HostPTY($0.terminal, id: id, keeper: nil, service: service, stop: stop, isAdopted: true), $0.past) }
        }
        /// As `TerminalSurface.handOver`.
        func leave(_ p: HostPTY, _ id: UUID) async -> Data? {
            stop.ask()
            let rest = await p.rest()
            p.leave(ProgramServiceTests.look, showing: nil, soon: false)
            // Its connection is closed when it goes.
            for _ in 0..<400 { if service.left().ids.contains(id) { return rest }; try? await Task.sleep(for: .milliseconds(5)) }
            return nil
        }
        var pid: pid_t? {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            p.arguments = ["-t", path]
            p.standardOutput = out
            try? p.run()
            let d = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: d, as: UTF8.self).split(separator: "\n").compactMap { pid_t($0) }.first { $0 != getpid() }
        }
    }
    func lines(_ s: String) -> [String] { s.split(separator: "\r\n").map(String.init) }
    func start(_ p: HostPTY, _ r: Read, first: (@Sendable () -> Data)? = nil) { p.start(first: first, output: r.add, exit: { c, _ in r.over(c) }) }

    @Test func runsAProgram() async throws {
        let runs = try Runs(), out = Read()
        let p = try #require(runs.open("stty size; read a; echo got $a; read b; stty size; exit 3"))
        #expect(!p.isAdopted)
        start(p, out)
        #expect(await until { out.text == "24 80\r\n" })
        #expect(p.foregroundPID == p.pid)
        p.write(Data("one\n".utf8))
        #expect(await until { out.text.hasSuffix("got one\r\n") })
        p.resize((100, 30, 1000, 600))
        p.write(Data("\n".utf8))
        #expect(await until { out.exit != nil })
        #expect(out.exit == 3)
        #expect(out.text.hasSuffix("30 100\r\n"))
        // Nothing to look after: it goes, and its socket with it.
        #expect(await until { !FileManager.default.fileExists(atPath: runs.path) })
    }

    /// Nothing that was printed before, while nobody was there, or after is missing or comes
    /// twice; and it is known when it was printed.
    @Test func goesOnWithoutCarTerm() async throws {
        let runs = try Runs(), id = UUID(), first = Read()
        let p = try #require(runs.open(ProgramKeeperTests.counting + "; exit 7", id: id))
        start(p, first)
        #expect(await until { first.text.contains("n20.") })
        #expect(await runs.leave(p, id) != nil)
        try await Task.sleep(for: .milliseconds(1200))
        try runs.next()
        #expect(runs.service.left().ids == [id])
        let (again, past) = try #require(runs.attach(id)), next = Read()
        #expect(again.pid == p.pid)
        #expect(past.what == .rest)
        #expect(runs.service.left().ids == [])
        let written = try #require(past.written)
        start(again, next, first: { let d = past.bytes(); d.withUnsafeBytes(next.add); return Data() })
        #expect(await until(8) { next.exit != nil })
        #expect(lines(first.text + next.text) == (0..<400).map { "n\($0)." })
        #expect(next.exit == 7)
        // Its rows, by the second.
        let missed = lines(String(decoding: next.text.utf8.prefix(past.length), as: UTF8.self)).count
        #expect(abs(written.added - missed) <= 24)
        #expect((2...3).contains(written.times.count))
        #expect(zip(written.times, written.times.dropFirst()).allSatisfy { $0[0] + $0[1] == $1[0] && $0[2] < $1[2] })
        #expect(first.text.count > 0 && first.exit == nil)
    }

    @Test func endedMeanwhile() async throws {
        let runs = try Runs(), id = UUID()
        let p = try #require(runs.open("sleep 0.3; echo last words; exit 5", id: id))
        start(p, Read())
        #expect(await runs.leave(p, id) != nil)
        try await Task.sleep(for: .milliseconds(500))
        try runs.next()
        #expect(runs.service.left().ids == [id])
        let (again, past) = try #require(runs.attach(id)), next = Read()
        start(again, next, first: { past.bytes() })
        #expect(await until { next.exit != nil })
        #expect(next.text == "last words\r\n")
        #expect(next.exit == 5)
        #expect(await until { !FileManager.default.fileExists(atPath: runs.path) })
    }

    /// Too much to keep as it came, or a carTerm that ended without a word: what the terminal
    /// shows then, with its history.
    @Test func aPicture() async throws {
        let runs = try Runs(), many = UUID(), crash = UUID()
        let p = try #require(runs.open("read a; i=0; yes 0123456789012345678901234567890123456789012345678901234567890123456789 | head -150000; echo the end; read a", id: many))
        let q = try #require(runs.open("echo before; read a", id: crash, stop: .init())), said = Read()
        start(q, said)
        #expect(await until { said.text == "before\r\n" })
        start(p, Read())
        p.write(Data("\n".utf8))
        #expect(await runs.leave(p, many) != nil)
        try await Task.sleep(for: .milliseconds(1500))
        try runs.next()
        let (_, past) = try #require(runs.attach(many))
        #expect(past.what == .picture)
        #expect(past.size == (80, 24))
        let text = String(decoding: past.bytes(), as: UTF8.self)
        #expect(text.contains("the end"))
        #expect(text.components(separatedBy: "0123456789012").count > 40_000)
        // The other one is still shown by a carTerm.
        #expect(runs.attach(crash) == nil)
        q.terminate()
        runs.service.endAll()
        #expect(await until { said.exit == 128 + SIGHUP })
    }

    /// Without a word: the end of the line.
    @Test func carTermIsGone() async throws {
        let runs = try Runs(), id = UUID()
        var t: ProgramService.Terminal? = runs.service.open(id, argv: ["/bin/sh", "-c", "echo before; sleep 0.3; echo after; read a"], environment: [:], directory: "/", size: Self.size)
        #expect(t != nil)
        try await Task.sleep(for: .milliseconds(150))
        close(t!.master)
        t = nil
        try await Task.sleep(for: .milliseconds(400))
        try runs.next()
        let (p, past) = try #require(runs.attach(id))
        #expect(past.what == .picture && past.written == nil)
        let text = String(decoding: past.bytes(), as: UTF8.self)
        #expect(text.contains("before") && text.contains("after"))
        p.terminate()
    }

    /// Questions a program asks while nobody is there.
    @Test func answers() async throws {
        let runs = try Runs(), id = UUID(), first = Read()
        let ask = "ask() { printf \"$1\"; dd bs=1 count=$2 2>/dev/null | od -An -c | tr -d ' \\n'; echo; }; "
        let script = "stty raw -echo; echo ready; sleep 0.4; " + ask
            + #"ask '\033[6n' 6; ask '\033]11;?\033\\' 25; ask '\033[?996n' 9; ask '\033[14t' 12; ask '\033[>q' 12; stty sane; read a"#
        let p = try #require(runs.open(script, id: id))
        start(p, first)
        #expect(await until { first.text.contains("ready") })
        #expect(await runs.leave(p, id) != nil)
        try await Task.sleep(for: .milliseconds(1500))
        try runs.next()
        let (again, past) = try #require(runs.attach(id))
        let text = String(decoding: past.bytes(), as: UTF8.self)
        #expect(text.contains("033[2;1R") || text.contains("033[2;"), "\(text)")
        #expect(text.contains("]11;rgb:fafa/fbfb/fcfc"), "\(text)")
        #expect(text.contains("033[?997;2n"), "\(text)")
        #expect(text.contains("033[4;480;800t"), "\(text)")
        #expect(text.contains("P>|test1"), "\(text)")
        again.terminate()
    }

    /// A program carTerm had started itself is given to the service as carTerm goes.
    @Test func takesAProgram() async throws {
        let runs = try Runs(), id = UUID(), first = Read()
        let p = try #require(HostPTY.spawn(argv: ["/bin/sh", "-c", ProgramKeeperTests.counting], environment: ["PATH": "/usr/bin:/bin"], cwd: "/", cols: 80, rows: 24, id: id, stop: runs.stop))
        p.service = runs.service
        start(p, first)
        #expect(await until { first.text.contains("n20.") })
        runs.stop.ask()
        var s = TerminalScreen(columns: 80, rows: 24, main: .init(text: Data("shown".utf8)))
        s.unfinished = try #require(await p.rest())
        p.leave(Self.look, showing: s, soon: false)
        #expect(runs.service.left().ids == [id])
        try await Task.sleep(for: .milliseconds(300))
        try runs.next()
        let (again, past) = try #require(runs.attach(id)), next = Read()
        #expect(past.what == .rest)
        start(again, next, first: { let d = past.bytes(); d.withUnsafeBytes(next.add); return Data() })
        #expect(await until(8) { next.exit != nil })
        #expect(lines(first.text + next.text) == (0..<400).map { "n\($0)." })
    }

    /// The service broke: the programs go on, and carTerm reads them itself.
    @Test func withoutTheService() async throws {
        let runs = try Runs(), out = Read(), over = Read(), id = UUID()
        let p = try #require(runs.open("trap '' HUP; " + ProgramKeeperTests.counting + "; read a", id: id))
        p.start(alone: { over.over(1) }, output: out.add, exit: { c, _ in out.over(c) })
        #expect(await until { out.text.contains("n20.") })
        kill(try #require(runs.pid), SIGKILL)
        #expect(await until { over.exit == 1 })
        #expect(await until(8) { out.text.contains("n399.") })
        #expect(out.exit == nil)
        p.resize((90, 20, 0, 0))
        p.write(Data("\n".utf8))
        #expect(await until { out.exit == 0 })
        // The next program gets a new one.
        let q = try #require(runs.open("exit 4")), end = Read()
        start(q, end)
        #expect(await until { end.exit == 4 })
    }

    /// It goes on as another version of itself: the program does not notice, and nothing is lost.
    @Test func becomesAnotherVersion() async throws {
        let runs = try Runs(), id = UUID(), first = Read()
        let p = try #require(runs.open(ProgramKeeperTests.counting + "; exit 9", id: id))
        start(p, first)
        #expect(await until { first.text.contains("n20.") })
        // Not while a carTerm shows it.
        #expect(runs.service.update() == "in use")
        #expect(await runs.leave(p, id) != nil)
        let pid = try #require(runs.pid)
        try runs.next()
        #expect(runs.service.update() == nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(runs.service.left().ids == [id])
        #expect(runs.pid == pid)
        let (again, past) = try #require(runs.attach(id)), next = Read()
        #expect(past.what == .rest && past.written != nil)
        start(again, next, first: { let d = past.bytes(); d.withUnsafeBytes(next.add); return Data() })
        #expect(await until(8) { next.exit != nil })
        #expect(lines(first.text + next.text) == (0..<400).map { "n\($0)." })
        #expect(next.exit == 9)
    }

    /// carTerm quits as ever: nothing is left, not even what does not mind a hangup.
    @Test func quits() async throws {
        let runs = try Runs()
        let p = try #require(runs.open("trap '' HUP; while :; do sleep 0.1; done")), q = try #require(runs.open("cat"))
        start(p, Read()); start(q, Read())
        try await Task.sleep(for: .milliseconds(100))
        runs.service.endAll()
        #expect(await until { kill(p.pid, 0) != 0 && kill(q.pid, 0) != 0 })
        #expect(await until { !FileManager.default.fileExists(atPath: runs.path) })
    }

    /// tmux in control mode: of no use to the next carTerm.
    @Test func endsWithItsLine() async throws {
        let runs = try Runs(), id = UUID()
        var t: ProgramService.Terminal? = runs.service.open(id, argv: ["/bin/cat"], environment: [:], directory: "/", size: Self.size)
        let pid = try #require(t?.pid)
        t?.line.bind()
        close(t!.master)
        t = nil
        #expect(await until { kill(pid, 0) != 0 })
        #expect(runs.service.left().ids == [])
    }

    /// Taking over a terminal from another connection sends `Taken` (253), does not double-read
    /// the pty, and never disables the service (§25.5).
    @Test func takenOverExitsCleanlyWithoutDisablingService() async throws {
        let runs = try Runs(), id = UUID(), first = Read(), second = Read()
        let p = try #require(runs.open("read x; echo got-$x; exit 0", id: id))
        start(p, first)
        try await Task.sleep(for: .milliseconds(100))
        let (other, past) = try #require(runs.service.attach(id, want: .picture, far: true).map {
            (HostPTY($0.terminal, id: id, keeper: nil, service: runs.service, stop: HostPTY.Stop(), isAdopted: true), $0.past)
        })
        start(other, second, first: { past.bytes() })
        #expect(await until { first.exit != nil })
        #expect(first.exit == HostPTY.takenStatus)
        #expect(runs.service.isOn)
        other.write(Data("ok\n".utf8))
        #expect(await until { second.exit != nil })
        #expect(second.exit == 0 && second.text.contains("got-ok"))
        #expect(!first.text.contains("got-ok"))
    }
}
