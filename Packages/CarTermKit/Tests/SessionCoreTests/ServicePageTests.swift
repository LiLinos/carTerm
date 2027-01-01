import Foundation
import SSHControl
import Testing
import TestSupport
@testable import SessionCore

/// Machines without ssh, by the address of their page (technical-design.md §23.13).
@MainActor @Suite struct ServicePageTests {
    /// Stands in for `carterm-service at <address> …`. How the machine stands is what the file of
    /// its port says: `on linux`, `off why`, `unpaired`.
    static let there: String = {
        let d = testFolder.path + "/carterm-page-\(UUID().uuidString)"
        try! FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        try! #"""
        #!/bin/sh
        d=$(dirname "$0"); port=${2##*:}; shift 2; echo "$@" >> "$d/$port.said"
        case $1 in
        watch) cat "$d/$port"; echo 'terminals [{"id":"a"}]'; while read -r _; do cat "$d/$port"; done;;
        forward) case $2 in 9998:*) echo "taken" >&2; exit 1;; esac; echo "on ${2%%:*}"; cat > /dev/null; echo ended >> "$d/$port.said";;
        exec) exec /bin/sh -c "$2";;
        listeners) echo 'LISTEN 0 0 127.0.0.1:7788 0.0.0.0:* users:(("my program",pid=4,fd=0))';;
        esac
        """#.write(toFile: d + "/there", atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d + "/there")
        ServicePage.program = d + "/there"
        return d
    }()
    /// A machine of its own for each test.
    private func machine(_ port: Int, _ stands: String = "on linux") throws -> SSHTarget {
        stand(port, stands)
        return try SSHTarget("pc", page: #require(ServicePage("http://127.0.0.1:\(port)")))
    }
    private func stand(_ port: Int, _ how: String) { try? (how + "\n").write(toFile: Self.there + "/\(port)", atomically: true, encoding: .utf8) }
    private func said(_ port: Int) -> [String] { ((try? String(contentsOfFile: Self.there + "/\(port).said", encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    private func until(_ what: () -> Bool) async -> Bool {
        for _ in 0..<1000 { if what() { return true }; try? await Task.sleep(for: .milliseconds(5)) }
        return false
    }

    @Test func addresses() {
        #expect(ServicePage(" https://Desk-PC.tail1234.ts.net/?a=1#482913\n")?.address == "https://desk-pc.tail1234.ts.net")
        #expect(ServicePage("desk-pc.tail1234.ts.net:8443")?.address == "https://desk-pc.tail1234.ts.net:8443")
        #expect(ServicePage("https://a.b:443")?.address == "https://a.b")
        #expect(ServicePage("http://127.0.0.1:41730/x")?.address == "http://127.0.0.1:41730")
        #expect(ServicePage("https://desk-pc.tail1234.ts.net")?.name == "desk-pc" && ServicePage("http://127.0.0.1:1")?.name == "127")
        #expect(ServicePage("https://[fd7a::1]:8443")?.address == "https://[fd7a::1]:8443")
        for s in ["", "http://desk-pc.tail1234.ts.net", "ssh://a", "https://me@a", "https://a b", "https://$(x)", "http://127.0.0.1", "电脑"] { #expect(ServicePage(s) == nil, "\(s)") }
    }

    @Test func savedOnes() throws {
        let h = SavedHost(hostName: "https://Desk-PC.tail1234.ts.net/", user: "x", port: 5, proxyJump: "gate", service: "3F25").normalized
        #expect(h == SavedHost(name: "desk-pc", hostName: "https://desk-pc.tail1234.ts.net", service: "3F25"))
        let t = try h.target()
        #expect(t.value == "desk-pc" && t.page?.short == "desk-pc.tail1234.ts.net" && t.options.isEmpty && !t.isSSH)
        #expect(throws: SavedHost.Problem.badHost) { try SavedHost(name: "a", hostName: "http://desk-pc").validate() }
        // Not a way to anywhere else.
        #expect(try SavedHost(name: "b", hostName: "10.0.0.2", proxyJump: "desk-pc").target(savedHosts: [h]).options.contains("ProxyJump=desk-pc"))
        // Nor in what ssh and other machines are given.
        #expect(SSHCommandLine.closeMaster(t, controlPath: "/x") == nil && SSHCommandLine.lead(t, controlPath: "/x", "COMMAND", "/s:a:1")?.arguments.suffix(2) == ["forward", "/s:a:1"])
        #expect(RemoteListeners.invocation(on: t, controlPath: "/x").arguments.last == "listeners")
        var v = SettingsValues(), back = SettingsValues()
        v.savedHosts = [h]
        #expect(back.read(hosts: v.hostsObject(home: "/Users/me"), home: "/Users/me", known: .init(themes: [:], shortcuts: [])) == [])
        #expect(back.savedHosts == [h])
    }

    @Test func tabs() throws {
        let t = try SSHTarget("pc", page: #require(ServicePage("desk-pc.ts.net"))), web = try SSHTarget("web")
        func runs(_ t: SSHTarget, _ command: String? = nil, again: Bool = false, by hub: SSHTarget? = nil, folder: String? = nil) -> String {
            var s = HostSettings()
            s.remoteCommand = command
            return TerminalLaunch(target: t, controlPath: "/tmp/x", settings: s, sessionMarker: "m-1", again: again, by: hub, loggedIn: hub != nil, folder: folder).command
        }
        let at = SSHCommandLine.shellQuoteIfNeeded(ServicePage.program ?? "/usr/bin/false") + " at https://desk-pc.ts.net shell m-1"
        #expect(runs(t) == at)
        #expect(runs(t, "it's", again: true, folder: "/C:/a b") == at + #" again in '/C:/a b' run 'it'\''s'"#)
        // It has the programs of others, and others those of it.
        #expect(runs(web, "vim", by: t).contains("shell m-1 to web run vim"))
        #expect(runs(t, by: web).contains(" -- web ") && runs(t, by: web).contains("to pc"))
        // As the page starts them when carTerm is closed.
        #expect(SSHCommandLine.exec(t, controlPath: "/x", command: "ls", terminal: "i").arguments == ["at", "https://desk-pc.ts.net", "shell", "i", "run", "ls"])
    }

    @Test func itSaysHowItStands() async throws {
        let c = HostConnection(target: try machine(1), controlPath: "/x")
        var seen: [ConnectionState] = [], terminals: [String] = []
        c.observe { seen.append($0) }
        c.onTerminals = { terminals.append($0) }
        c.send(.terminalStarted)
        #expect(await until { c.state == .ready && !terminals.isEmpty })
        #expect(c.system == "linux" && c.isWatched && terminals == [#"[{"id":"a"}]"#])
        // Asked when something ended: gone, and it is this that notices when it is back.
        stand(1, "off no route")
        #expect(await c.checkOnce() == false)
        #expect(c.state == .disconnected && c.isWatched && !c.isUnpaired)
        stand(1, "unpaired")
        #expect(await c.checkOnce() == false && c.isUnpaired)
        stand(1, "on windows")
        #expect(await c.checkOnce() && c.state == .ready && c.system == "windows" && !c.isUnpaired)
        #expect(seen == [.idle, .authenticating, .ready, .disconnected, .ready])
        #expect(said(1) == ["watch"])
        c.stopPolling()
        #expect(!c.isWatched)
    }

    @Test func onlyAskedOnce() async throws {
        let c = HostConnection(target: try machine(2, "off asleep"), controlPath: "/x")
        #expect(await c.checkOnce() == false)
        #expect(c.state == .idle && !c.isWatched)
        stand(2, "on linux")
        #expect(await c.checkOnce() && c.state == .ready)
    }

    @Test func forwards() async throws {
        let t = try machine(3), store = SettingsStore(defaults: InMemoryDefaults()), c = HostConnection(target: t, controlPath: "/x"), r = ForwardRunner()
        let p = PortForwards(target: t, controlPath: "/x", runner: r, store: store, connection: c)
        p.isLocalPortFree = { _ in true }
        c.send(.checkSucceeded)
        #expect(await p.add(.local(8080, 3000)) == nil && p.running == [.local(8080, 3000)])
        #expect(await p.add(.local(9998, 1)) == "taken")
        #expect(await p.add(PortForward(kind: .remote, listenPort: 1, host: "localhost", hostPort: 22)) != nil)
        await p.stop(.local(8080, 3000))
        #expect(said(3).suffix(2) == ["forward 9998:localhost:1", "ended"] && p.running.isEmpty)
        // Gone with the connection, and back with it.
        #expect(await p.start(.local(8080, 3000)) == nil)
        c.send(.checkFailed)
        #expect(p.running.isEmpty)
        c.send(.checkSucceeded)
        #expect(await until { p.running == [.local(8080, 3000)] })
        // After an update of the app nothing of it runs.
        let next = PortForwards(target: t, controlPath: "/x", runner: r, store: store, connection: HostConnection(target: t, controlPath: "/x"))
        next.running = [.local(8080, 3000)]
        #expect(next.running.isEmpty)
        #expect(r.calls.isEmpty)
        await p.stop(.local(8080, 3000))
    }

    @Test func windowsSpeaksForItself() async throws {
        let t = try machine(4, "on windows"), c = HostConnection(target: t, controlPath: "/x")
        let p = PortForwards(target: t, controlPath: "/x", runner: ProcessSSHRunner(), store: SettingsStore(defaults: InMemoryDefaults()), connection: c)
        #expect(await c.checkOnce())
        #expect(try await p.listeners().get() == [RemoteListener(address: "127.0.0.1", port: 7788, process: "my program")])
        #expect(ServerSample.invocation(on: t, controlPath: "/x", dir: nil, system: "windows").arguments.suffix(2) == ["load", "/C:"])
        #expect(ServerSample.invocation(on: t, controlPath: "/x", dir: "/srv", system: "linux").arguments[2] == "exec")
        let s = try #require(ServerSample.parse("@mem\nMemTotal: 1000 kB\nMemAvailable: 400 kB\n@cpu\ncpu 10 0 5 85 0\n@if\nIntel Ethernet 10G 7 9\n@df\n- 100 40 60 40% C:\n"))
        #expect(s.interface == "Intel Ethernet 10G" && s.rxBytes == 7 && s.txBytes == 9 && s.diskMount == "C:" && s.cpuIdle == 85)
        #expect(!ServerLoad(s, previous: nil, seconds: 1).details.contains("15"))
        c.stopPolling()
    }

    /// Its tabs closed, it still says what comes and goes: nobody asks for it.
    @Test func goesOnWithoutTabs() async throws {
        let t = try machine(6, "on linux"), r = HostRegistry(controlPath: "/x"), c = r.connection(for: t)
        r.tabOpened(t)
        #expect(await c.checkOnce() && c.isWatched)
        #expect(r.tabClosed(t) == 0 && c.isWatched)
        c.stopPolling()
    }

    @Test func anAddressIsTyped() {
        #expect(QuickConnect.parse(" https://Desk-PC.tail1234.ts.net/#123456 ") == SavedHost(hostName: "https://desk-pc.tail1234.ts.net"))
        #expect(QuickConnect.parse("https://") == nil)
        #expect(TerminalLink.inWSL("/D:/work/a b") == "/mnt/d/work/a b" && TerminalLink.inWSL("/srv") == "/srv")
    }

    /// It was installed there, and is updated there.
    @Test func nothingIsPutThere() throws {
        let f = try #require(ServerService.parse("system windows\nmachine x86_64\nbuild b1\nversion 0.1\npage 0.1\nid 3F25\nsince 5\nterminals []\n"))
        #expect(ServerService.plan(f, build: "b2", version: "0.2") == .ready)
    }

    /// More than a pipe holds.
    @Test func longAnswersComeWhole() async throws {
        let t = try machine(5)
        let r = await ProcessSSHRunner().run(SSHCommandLine.exec(t, controlPath: "/x", command: "head -c 300000 /dev/zero | tr '\\0' x; head -c 200000 /dev/zero | tr '\\0' y >&2; exit 3"))
        #expect(r.stdout.count == 300_000 && r.stderr.count == 200_000 && r.status == 3)
    }
}
