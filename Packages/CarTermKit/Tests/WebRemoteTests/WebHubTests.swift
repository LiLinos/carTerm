import Foundation
import Testing
@testable import WebRemote

@Suite struct WebHubTests {
    @Test func whereThisMacIs() throws {
        let me = WebMachines.Machine(id: "m", name: "Mac", url: URL(string: "https://mac.tail1.ts.net")!, shape: "circle", color: "#fff")
        let v = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(WebMachines(me))) as? [String: [[String: String]]])
        #expect(v == ["machines": [["id": "m", "name": "Mac", "url": "https://mac.tail1.ts.net", "shape": "circle", "color": "#fff"]]])
        #expect(try String(decoding: JSONEncoder().encode(WebMachines(nil)), as: UTF8.self) == #"{"machines":[]}"#)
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
