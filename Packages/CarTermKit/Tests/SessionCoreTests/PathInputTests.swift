import Testing
@testable import SessionCore

@Suite struct PathInputTests {
    @Test func takesThePathOutOfWhatWasCopied() {
        #expect(PathInput.clean("/srv/app") == "/srv/app")
        #expect(PathInput.clean("  /srv/app  \n") == "/srv/app")                 // copied from a terminal
        #expect(PathInput.clean("\n/srv/app\nsecond line") == "/srv/app")
        #expect(PathInput.clean("'/srv/my app'") == "/srv/my app")                // dropped on a terminal
        #expect(PathInput.clean("\"/srv/my app\"") == "/srv/my app")
        #expect(PathInput.clean("/srv/my\\ app/\\(1\\)") == "/srv/my app/(1)")    // zsh completion
        #expect(PathInput.clean("'/srv/a\\b'") == "/srv/a\\b")                    // quoted: as it is
        #expect(PathInput.clean("file:///Users/me/my%20app/") == "/Users/me/my app")
        #expect(PathInput.clean("file:///Users/me/my app") == "/Users/me/my app")
        #expect(PathInput.clean("file://localhost/tmp/x") == "/tmp/x")
        #expect(PathInput.clean("me@nas:/srv/app") == "/srv/app")                // "Copy as scp address"
        #expect(PathInput.clean("nas:~/code") == "~/code")
        #expect(PathInput.clean("me@nas:~") == "~")
        #expect(PathInput.clean("'me@nas:/srv/my app'") == "/srv/my app")
        #expect(PathInput.clean("notes:v2.txt") == "notes:v2.txt")               // a name with a colon
        #expect(PathInput.clean("/srv/a:/b") == "/srv/a:/b")
        #expect(PathInput.clean("deep/er") == "deep/er")
        #expect(PathInput.clean("   \n ") == "")
    }

    @Test func thenResolvedOnTheHost() {
        func go(_ s: String) -> String? { TerminalLink.resolve(PathInput.clean(s), base: "/srv/app", home: "/home/me") }
        #expect(go("deep/er/") == "/srv/app/deep/er")
        #expect(go("../logs") == "/srv/logs")
        #expect(go("nas:~/code") == "/home/me/code")
        #expect(go("~") == "/home/me")
        #expect(go("/") == "/")
    }
}
