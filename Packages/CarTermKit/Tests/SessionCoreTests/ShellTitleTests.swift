import Testing
@testable import SessionCore

@Suite struct ShellTitleTests {
    private func only(_ t: String) -> Bool { ShellTitle.isOnlyPlace(t, user: "ann", host: "Anns-MacBook-Air.local") }

    @Test func aPlaceOnThisMac() {
        #expect(only("ann@Anns-MacBook-Air:~"))
        #expect(only("ann@Anns-MacBook-Air:~/projects/shop"))
        #expect(only("ann@Anns-MacBook-Air: /private/tmp"))
        #expect(only("ann@anns-macbook-air.local:/etc"))
    }

    @Test func anythingElseIsAName() {
        #expect(!only("ann@web-01:~/projects"))           // another computer, by ssh from here
        #expect(!only("root@Anns-MacBook-Air:/etc"))      // another user
        #expect(!only("ann@Anns-MacBook-Air: building"))  // says more than where
        #expect(!only("vim notes.md"))
        #expect(!only(""))
        #expect(!ShellTitle.isOnlyPlace("@:~", user: "", host: ""))
    }
}
