import Foundation
import Testing
@testable import SessionCore

@Suite struct JSONTextTests {
    func object(_ s: String) throws -> JSON.Object {
        guard case .object(let o) = try JSONText(s).value else { throw JSONText.Problem(line: 0, message: "no object") }
        return o
    }

    /// The text after its content became `new`.
    func changed(_ text: String, to new: String) throws -> String {
        var t = try JSONText(text)
        t.change(from: try object(text), to: try object(new))
        #expect(try object(t.text) == object(new))
        return t.text
    }

    @Test func readsWhatPeopleWrite() throws {
        let o = try object("""
            \u{FEFF}// mine
            {
              "theme": "carterm-dark", /* at night */
              "fontSize": 13.5,
              "path": "C:\\\\x\\ty \\u4e2d\\ud83d\\ude00",
              "list": [1, -2.5e3, true, null,],
            }
            """)
        #expect(o.keys == ["theme", "fontSize", "path", "list"])
        #expect(o["fontSize"] == .number(13.5))
        #expect(o["path"] == .string("C:\\x\ty 中😀"))
        #expect(o["list"] == .array([.number(1), .number(-2500), .bool(true), .null]))
    }

    @Test(arguments: [
        ("{\n  \"a\": 1\n  \"b\": 2\n}", 2), ("{\n  \"a\": 1,\n", 3), ("{\n  a: 1\n}", 2), ("{\n\n  \"a\": dark\n}", 3),
        ("{\n  \"a\": \"x\n}", 2), ("", 1), ("[]", 1), ("{}\n}", 2), ("{\n /* x", 2), ("{\n  \"a\" 1\n}", 2),
        ("{\n<<<<<<< HEAD\n  \"a\": 1\n=======\n", 2), ("{\n  \"a\": 1\n=======\n  \"b\": 2\n}", 3),
    ])
    func saysWhichLineIsWrong(_ text: String, _ line: Int) {
        #expect { _ = try JSONText(text) } throws: { ($0 as? JSONText.Problem)?.line == line }
    }

    @Test func aChangeTouchesItsLineOnly() throws {
        let text = """
            {
              // for the projector
              "fontSize": 15,   // big
              "theme": "carterm",

              "shortcuts": {
                "newTab": "cmd+t",
                "quickPick": "cmd+e"
              },
              "openRules": [{"suffix":"md"}]
            }
            """
        #expect(try changed(text, to: #"{"fontSize": 16, "theme": "carterm", "shortcuts": {"newTab": "cmd+t", "quickPick": "cmd+j"}, "openRules": [{"suffix":"md"}]}"#)
            == text.replacingOccurrences(of: "15", with: "16").replacingOccurrences(of: "cmd+e", with: "cmd+j"))
        // Gone: the whole line, and no comma left before the brace.
        #expect(try changed(text, to: #"{"theme": "carterm", "shortcuts": {"newTab": "cmd+t"}, "openRules": [{"suffix":"md"}]}"#)
            == text.replacingOccurrences(of: "  \"fontSize\": 15,   // big\n", with: "").replacingOccurrences(of: "\"cmd+t\",\n    \"quickPick\": \"cmd+e\"", with: "\"cmd+t\""))
        // New: after the last, which gets a comma.
        #expect(try changed(text, to: #"{"fontSize": 15, "theme": "carterm", "shortcuts": {"newTab": "cmd+t", "quickPick": "cmd+e"}, "openRules": [{"suffix":"md"}], "useRsync": false}"#)
            == text.replacingOccurrences(of: "}]\n", with: "}],\n  \"useRsync\": false\n"))
    }

    @Test func aRenamedHostStaysInItsPlace() throws {
        let text = "{\n  \"web\": {\n    // the old one\n    \"color\": \"red\"\n  },\n  \"db\": {\n    \"user\": \"pg\"\n  }\n}\n"
        #expect(try changed(text, to: #"{"www": {"color": "red"}, "db": {"user": "pg"}}"#) == text.replacingOccurrences(of: "web", with: "www"))
    }

    @Test func whatTheFileHasBesideStays() throws {
        var t = try JSONText("{\n  \"fromTheFuture\": [1],\n  \"fontSize\": 13\n}\n")
        // The app reads neither: one it does not know, the other is the default.
        t.change(from: .init(), to: .init([("theme", .string("x"))]))
        #expect(t.text == "{\n  \"fromTheFuture\": [1],\n  \"fontSize\": 13,\n  \"theme\": \"x\"\n}\n")
        t.change(from: .init([("theme", .string("x"))]), to: .init())
        #expect(t.text == "{\n  \"fromTheFuture\": [1],\n  \"fontSize\": 13\n}\n")
    }

    @Test func emptyAndOneLineFiles() throws {
        #expect(try changed("{}", to: #"{"a": 1}"#) == "{\n  \"a\": 1\n}")
        #expect(try changed("{\n  // nothing yet\n}\n", to: #"{"a": 1, "b": 2}"#) == "{\n  // nothing yet\n  \"a\": 1,\n  \"b\": 2\n}\n")
        #expect(try changed(#"{ "a": 1, "b": 2 }"#, to: #"{"b": 2, "c": 3}"#) == #"{ "b": 2, "c": 3 }"#)
        #expect(try changed(#"{ "a": 1, "b": 2 }"#, to: #"{"a": 1}"#) == #"{ "a": 1 }"#)
        // Two on a line and a comment: the comment stays, the new one gets a line like the last.
        #expect(try changed("{ \"a\": 1, \"b\": 2, // slow disk\n  \"c\": 3 }", to: #"{"a": 1, "c": 4, "d": 5}"#) == "{ \"a\": 1, // slow disk\n  \"c\": 4,\n  \"d\": 5 }")
        #expect(try changed("{\n  \"a\": 1\n}", to: "{}") == "{\n}")
    }

    @Test func layout() throws {
        let o = try object(#"{"web":{"user":"me","forwards":["-L 1:a:1","-D 1080"],"proxy":{"kind":"http","value":"x:1"}},"triggers":[{"name":"a","pattern":"b"}],"none":{}}"#)
        #expect(JSONText(new: o).text == """
            {
              "web": {
                "user": "me",
                "forwards": ["-L 1:a:1", "-D 1080"],
                "proxy": { "kind": "http", "value": "x:1" }
              },
              "triggers": [
                { "name": "a", "pattern": "b" }
              ],
              "none": {}
            }

            """)
    }

    /// Any change to any file gives the content asked for, and keeps the comments of what stays.
    @Test func randomChanges() throws {
        var g = SystemRandomNumberGenerator()
        func leaf() -> String { ["1", "true", "\"x, } // y\"", "[1, 2]", "[]", "null", "{}", "[{\"k\": \"}\"}]"].randomElement(using: &g)! }
        func random(_ depth: Int) -> String {
            let keys = (0..<6).filter { _ in Bool.random(using: &g) }.shuffled(using: &g)
            guard !keys.isEmpty else { return Bool.random(using: &g) ? "{}" : "{\n}" }
            let inline = Int.random(in: 0..<5, using: &g) == 0
            var s = inline ? "{" : "{\n"
            for (n, k) in keys.enumerated() {
                if !inline, Int.random(in: 0..<4, using: &g) == 0 { s += "  // about \(k), {\n" }
                s += (inline ? " " : String(repeating: " ", count: Int.random(in: 0..<4, using: &g))) + "\"k\(k)\" : "
                s += depth < 2 && Bool.random(using: &g) ? random(depth + 1) : leaf()
                if n < keys.count - 1 || Int.random(in: 0..<4, using: &g) == 0 { s += Bool.random(using: &g) ? "," : " ," }
                if !inline { s += [" // end", "", "  /* c */"].randomElement(using: &g)! + "\n" }
            }
            return s + "}"
        }
        for _ in 0..<4000 {
            let a = random(0), b = random(0)
            var t = try JSONText(a)
            t.change(from: try object(a), to: try object(b))
            let after = try? object(t.text)
            #expect(after == (try object(b)), "\(a)\n→ \(b)\n= \(t.text)")
            if after != (try object(b)) { break }
        }
    }
}
