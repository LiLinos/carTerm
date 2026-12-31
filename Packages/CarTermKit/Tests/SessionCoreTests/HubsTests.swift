import Foundation
import Testing
@testable import SessionCore

/// §23.14 第 1 步: several services at a time.
@Suite struct HubsTests {
    @Test func whatOneOfThemLeft() {
        let h = Hubs(host: "nas", isOurs: true, before: ["old-box", "nas"], wanted: ["gpu-01", "web-prod", "nas"])
        #expect(h.names == ["nas"])
        #expect(h.isOurs("nas"))
        #expect(h.before == ["old-box"])
        #expect(h.keeper(of: "gpu-01") == "nas")
        #expect(h.keeper(of: "web-prod") == "nas")
        #expect(h.keeper(of: "nas") == nil)
        #expect(h.kept(by: "nas") == ["gpu-01", "web-prod"])

        let none = Hubs(host: nil, isOurs: true, before: ["old-box"], wanted: ["gpu-01"])
        #expect(none.names.isEmpty && none.keepers.isEmpty)
        #expect(none.before == ["old-box"])
    }

    @Test func aProgramOfThisMacsWithoutAService() {
        // "断线后程序继续运行" was on for a machine and is off: what was put there goes later.
        var h = Hubs()
        h.left("gpu-01")
        h.left("gpu-01")
        #expect(h.before == ["gpu-01"] && h.names.isEmpty)
        h.cleared("gpu-01")
        #expect(h.before.isEmpty)
        // One that this Mac uses as a service is none of those.
        h.add("nas", isOurs: true)
        h.left("nas")
        #expect(h.before.isEmpty)
    }

    @Test func oneMoreAndOneLess() throws {
        var h = Hubs()
        h.add("nas", isOurs: true)
        h.add("desk-pc", isOurs: false)
        #expect(h.names == ["nas", "desk-pc"])
        #expect(h.isOurs("nas") && !h.isOurs("desk-pc"))
        // Again: nothing twice.
        h.add("nas", isOurs: true)
        #expect(h.names == ["nas", "desk-pc"])
        h.remove("nas", leaves: true)
        #expect(h.names == ["desk-pc"])
        #expect(h.before == ["nas"])
        // And comes back: what is there is its own again.
        h.add("nas", isOurs: true)
        #expect(h.before.isEmpty)
        // As the build before kept it, when one of them gave out the page for all (第 1 步):
        // each has its own now, and what was written about that is passed over.
        let old = try JSONDecoder().decode(Hubs.self, from: Data(#"{"names":["nas","desk-pc"],"page":"nas","keepers":{"gpu-01":"nas"},"before":[],"ours":["nas"]}"#.utf8))
        #expect(old.names == ["nas", "desk-pc"] && old.keeper(of: "gpu-01") == "nas" && old.isOurs("nas"))
    }

    @Test func whoKeepsAMachine() {
        var h = Hubs()
        h.add("nas", isOurs: true)
        h.add("desk-pc", isOurs: false)
        #expect(h.keeper(of: "gpu-01") == nil)
        h.keep("gpu-01", by: "nas")
        h.keep("build-box", by: "desk-pc")
        #expect(h.keeper(of: "gpu-01") == "nas")
        #expect(h.keeper(of: "build-box") == "desk-pc")
        // Only one that is used, and never for one that has a service itself.
        h.keep("web-prod", by: "nowhere")
        h.keep("desk-pc", by: "nas")
        h.keep("nas", by: "nas")
        #expect(h.keeper(of: "web-prod") == nil)
        #expect(h.keeper(of: "desk-pc") == nil)
        #expect(h.keeper(of: "nas") == nil)
        h.keep("gpu-01", by: "desk-pc")
        #expect(h.kept(by: "nas").isEmpty)
        #expect(h.kept(by: "desk-pc") == ["build-box", "gpu-01"])
        h.keep("gpu-01", by: nil)
        #expect(h.keeper(of: "gpu-01") == nil)
        // Gone: its machines are whoever's opens them.
        h.remove("desk-pc", leaves: false)
        #expect(h.keeper(of: "build-box") == nil)
        #expect(h.before.isEmpty)
        // A machine that gets a service of its own keeps its own.
        h.keep("gpu-01", by: "nas")
        h.add("gpu-01", isOurs: true)
        #expect(h.keeper(of: "gpu-01") == nil)
        #expect(h.keepers["gpu-01"] == nil)
    }

    @Test func otherNames() {
        var h = Hubs(host: "nas", isOurs: true, before: ["old-box"], wanted: ["gpu-01"])
        h.rename("nas", "attic")
        #expect(h.names == ["attic"] && h.isOurs("attic") && !h.isOurs("nas"))
        #expect(h.keeper(of: "gpu-01") == "attic")
        h.rename("gpu-01", "gpu")
        #expect(h.keeper(of: "gpu") == "attic" && h.keeper(of: "gpu-01") == nil)
        h.rename("old-box", "box")
        #expect(h.before == ["box"])
        h.heard("attic", isOurs: false)
        #expect(!h.isOurs("attic"))
        h.cleared("box")
        #expect(h.before.isEmpty)
        // Gone for good: nothing of it is left.
        h.remove("attic", leaves: false)
        h.cleared("attic")
        #expect(h == Hubs())
    }

    @Test func itIsKept() throws {
        var h = Hubs()
        h.add("nas", isOurs: true)
        h.keep("gpu-01", by: "nas")
        let again = try JSONDecoder().decode(Hubs.self, from: JSONEncoder().encode(h))
        #expect(again == h)
    }

    @Test func theMarkOfATab() {
        // This Mac alone: the machines' own marks, as ever.
        #expect(TabSign(machine: "gpu-01", keeper: "mac", name: "gpu-01", alone: true) == TabSign(mark: "gpu-01", machine: nil))
        #expect(TabSign(machine: "mac", keeper: "mac", name: "这台 Mac", alone: true) == TabSign(mark: "mac", machine: nil))
        // With others: whose service has it, and the machine in words where that is another.
        #expect(TabSign(machine: "mac", keeper: "mac", name: "这台 Mac", alone: false) == TabSign(mark: "mac", machine: nil))
        #expect(TabSign(machine: "nas", keeper: "nas", name: "nas", alone: false) == TabSign(mark: "nas", machine: nil))
        #expect(TabSign(machine: "gpu-01", keeper: "nas", name: "gpu-01", alone: false) == TabSign(mark: "nas", machine: "gpu-01"))
        #expect(TabSign(machine: "gpu-01", keeper: "mac", name: "gpu-01", alone: false) == TabSign(mark: "mac", machine: "gpu-01"))
    }

    @Test func whatPingSaid() {
        let one = """
        PING 10.0.4.13 (10.0.4.13): 56 data bytes
        64 bytes from 10.0.4.13: icmp_seq=0 ttl=64 time=3.104 ms

        --- 10.0.4.13 ping statistics ---
        1 packets transmitted, 1 packets received, 0.0% packet loss
        round-trip min/avg/max/stddev = 3.104/3.104/3.104/nan ms
        """
        #expect(HubRetry.pinged(one).map { ($0 * 1_000_000).rounded() } == 3104)
        // ping6 spells it differently.
        #expect(HubRetry.pinged("1 packets transmitted, 1 packets received, 0.0% packet loss\nround-trip min/avg/max/std-dev = 0.085/0.085/0.085/0.000 ms\n").map { ($0 * 1_000_000).rounded() } == 85)
        #expect(HubRetry.pinged("--- 10.0.4.99 ping statistics ---\n1 packets transmitted, 0 packets received, 100.0% packet loss\n") == nil)
        #expect(HubRetry.pinged("") == nil)
        #expect(HubRetry.pinged("ping: cannot resolve nowhere.invalid: Unknown host\n") == nil)
    }

    @Test func theNameBeforeTheTitle() {
        let kept = TabSign(machine: "gpu-01", keeper: "nas", name: "gpu-01", alone: false), own = TabSign(machine: "nas", keeper: "nas", name: "nas", alone: false)
        #expect(kept.title("nvtop") == ("gpu-01", "nvtop"))
        #expect(kept.title("gpu-01") == ("gpu-01", ""))
        #expect(kept.title("gpu-01 agent-deck") == ("gpu-01", "agent-deck"))
        #expect(kept.title("gpu-012") == ("gpu-01", "gpu-012"))
        #expect(own.title("train.py") == (nil, "train.py"))
    }

    @Test func triesGetRarer() {
        var r = HubRetry()
        #expect((0..<8).map { _ in r.next() } == [2, 4, 8, 16, 32, 60, 60, 60])
        r.reset()
        #expect(r.next() == 2)
    }
}

private extension TabSign {
    init(mark: String, machine: String?) {
        self.init(machine: "", keeper: "", name: "", alone: true)
        (self.mark, self.machine) = (mark, machine)
    }
}
