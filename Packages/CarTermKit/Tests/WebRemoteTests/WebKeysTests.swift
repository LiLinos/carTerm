import CryptoKit
import Foundation
import Testing
@testable import WebRemote

@Suite struct WebKeysTests {
    private let a = WebDevice(id: UUID(uuidString: "3F2504E0-4F89-41D3-9A0C-0305E82C3301")!, name: "iPad", hash: Data([1]), paired: Date(timeIntervalSinceReferenceDate: 1), seen: Date(timeIntervalSinceReferenceDate: 2))
    private let host = WebHost(name: "debian_NAS", detail: "me@nas", shape: "circle", color: "#35ca68", readOnly: nil)
    private var kit: WebAway {
        let l = WebAway.Look(foreground: [1, 2, 3], background: [0, 0, 0], dark: true, name: "x")
        let c = WebColors(terminal: .init(background: "#000", text: "#fff", cursor: "#fff", selection: "#333", ansi: [], others: [:]), ui: [:], dark: true)
        return WebAway(mac: "Mac", tabs: [], hosts: [], shell: .init(argv: ["/bin/zsh"], env: ["A": "b"], cwd: "/Users/me", status: nil), env: ["HOME": "/Users/me"], colors: c, look: l, words: ["here": "本机"], rules: nil)
    }

    @Test func keysAreAnothersNowhere() {
        let k = WebKeys(Data(repeating: 7, count: 32)), url = URL(string: "https://nas.tail1.ts.net")!
        let m = k.machine(host, url, for: a.id)
        #expect(m.key.count == 64 && m == k.machine(host, url, for: a.id) && m.url == "https://nas.tail1.ts.net")
        var other = host
        other.name = "web"
        #expect(Set([m.key, k.machine(other, url, for: a.id).key, k.machine(host, url, for: UUID()).key, WebKeys(WebKeys.random()).machine(host, url, for: a.id).key]).count == 4)
        #expect(k.machine(host, url, for: [a]).keys == [a.id.uuidString: m.key])
        #expect(k.mac.count == 16 && k.mac != WebKeys(WebKeys.random()).mac)
    }

    @Test func whatAServerIsTold() throws {
        let k = WebKeys(Data(repeating: 7, count: 32)), d = k.told(host, lang: "zh", devices: [a], kit: kit)
        let v = try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any]), its = try #require((v["devices"] as? [[String: Any]])?.first), said = try #require(v["kit"] as? [String: Any])
        let key = k.machine(host, URL(string: "https://x")!, for: a.id).key
        #expect(its["id"] as? String == a.id.uuidString && its["hash"] as? String == Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString())
        // Neither the keys nor anything of this Mac's.
        let all = String(decoding: d, as: UTF8.self)
        #expect(!all.contains(key) && !all.contains("Users") && !all.contains("zsh"))
        #expect(said["mac"] as? String == "debian_NAS" && (said["words"] as? [String: String])?["here"] == "debian_NAS" && (said["server"] as? [String: String]) == ["shape": "circle", "color": "#35ca68"])
        #expect(v["mac"] as? String == k.mac && v["lang"] as? String == "zh")
    }

    @Test func howToGetThere() {
        let w = WebWay(Data(#"{"boot":true,"state":"ready","t":"page","url":"https://nas.tail1.ts.net"}"#.utf8))
        #expect(w?.address == .ready(URL(string: "https://nas.tail1.ts.net")!) && w?.atBoot == true)
        let no = WebWay(Data(#"{"boot":false,"state":"failed","t":"page","why":"To not require root, use 'sudo tailscale set --operator=$USER' once."}"#.utf8))
        #expect(no?.wantsOperator == true && no?.atBoot == false)
        #expect(WebWay(Data()) == nil)
    }
}
