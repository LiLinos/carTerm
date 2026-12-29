import Foundation
import Testing
@testable import WebRemote

@Suite struct WebHubTests {
    private let host = WebHost(name: "debian_NAS", detail: "me@nas", shape: "circle", color: "#35ca68", readOnly: nil)

    @Test func whatAServerIsTold() throws {
        let l = WebAway.Look(foreground: [1, 2, 3], background: [0, 0, 0], dark: true, name: "x")
        let c = WebColors(terminal: .init(background: "#000", text: "#fff", cursor: "#fff", selection: "#333", ansi: [], others: [:]), ui: [:], dark: true)
        let box = WebAway.Host(web: .init(name: "box", detail: "me@box", shape: "square", color: "#fff", readOnly: nil), colors: nil, look: nil, reach: [], sftp: [], launch: .init(argv: ["run", "htop"], env: [:], cwd: "", status: nil))
        let kit = WebAway(mac: "Mac", tabs: [], hosts: [box], shell: .init(argv: ["/bin/zsh"], env: ["A": "b"], cwd: "/Users/me", status: nil), env: ["HOME": "/Users/me"], colors: c, look: l, words: ["here": "本机"], rules: nil)
        let me = WebAway.Machine(id: "m", name: "Mac", url: URL(string: "https://mac.tail1.ts.net")!, shape: "circle", color: "#fff")
        let d = kit.told(at: host, lang: "zh", me: me)
        let v = try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any]), said = try #require(v["kit"] as? [String: Any])
        // Nothing of this Mac's but the way to it.
        let all = String(decoding: d, as: UTF8.self)
        #expect(!all.contains("Users") && !all.contains("zsh"))
        #expect(said["mac"] as? String == "debian_NAS" && (said["words"] as? [String: String])?["here"] == "debian_NAS" && (said["server"] as? [String: String]) == ["shape": "circle", "color": "#35ca68"])
        #expect((said["hosts"] as? [[String: Any]])?.count == 1 && (said["machines"] as? [[String: String]])?.first?["url"] == "https://mac.tail1.ts.net")
        #expect(v["lang"] as? String == "zh")
    }

    @Test func howToGetThere() {
        let w = WebWay(Data(#"{"boot":true,"state":"ready","t":"page","url":"https://nas.tail1.ts.net","devices":[{"id":"3F2504E0-4F89-41D3-9A0C-0305E82C3301","name":"iPad","hash":"","paired":1,"seen":2}],"here":["3f2504e0-4f89-41d3-9a0c-0305e82c3301"],"code":false}"#.utf8))
        #expect(w?.address == .ready(URL(string: "https://nas.tail1.ts.net")!) && w?.atBoot == true && w?.isPairing == false)
        #expect(w?.devices.first?.name == "iPad" && w?.here == Set(w?.devices.map(\.id) ?? []))
        let no = WebWay(Data(#"{"boot":false,"state":"failed","t":"page","why":"To not require root, use 'sudo tailscale set --operator=$USER' once."}"#.utf8))
        #expect(no?.wantsOperator == true && no?.atBoot == false)
        #expect(WebWay(Data(#"{"state":"off"}"#.utf8))?.address == .off && WebWay(Data()) == nil)
    }
}
