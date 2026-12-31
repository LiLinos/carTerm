import Testing
@testable import WebRemote

@Suite struct TailnetPeerTests {
    private func node(_ name: String, _ os: String, _ user: Int, on: Bool = true) -> String {
        #""nodekey:\#(name)":{"HostName":"X","DNSName":"\#(name).tail1234.ts.net.","OS":"\#(os)","Online":\#(on),"UserID":\#(user)}"#
    }

    @Test func thoseThatMayHaveAPage() {
        let nodes = [node("a-shared", "linux", 7), node("desk-PC", "windows", 1), node("build", "linux", 1), node("mac", "macOS", 1), node("phone", "iOS", 1), node("off", "linux", 1, on: false)]
        let json = #"{"BackendState":"Running","Self":{"DNSName":"me.tail1234.ts.net.","OS":"macOS","UserID":1},"Peer":{\#(nodes.joined(separator: ","))}}"#
        let all = TailnetPeer.all(json)
        #expect(all.map(\.name) == ["build.tail1234.ts.net", "desk-pc.tail1234.ts.net", "a-shared.tail1234.ts.net"])
        #expect(all.map(\.systemName) == ["Linux", "Windows", "Linux"])
        #expect(TailnetPeer.all(json, atMost: 1).count == 1)
    }

    @Test func nobody() {
        #expect(TailnetPeer.all("").isEmpty && TailnetPeer.all(#"{"Peer":null}"#).isEmpty)
    }
}
