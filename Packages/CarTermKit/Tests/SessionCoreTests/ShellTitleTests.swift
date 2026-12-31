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

    @Test func aConsoleOfWindows() {
        #expect(ShellTitle.inConsole(#"Administrator: C:\WINDOWS\System32\WindowsPowerShell\v1.0\powershell.exe"#) == "")
        #expect(ShellTitle.inConsole(#"管理员：C:\Windows\system32\cmd.exe - ping  -t 10.0.0.1"#) == "ping  -t 10.0.0.1")
        #expect(ShellTitle.inConsole(#"D:\my tools\pwsh.EXE"#) == "")
        for git in ["MINGW64:/c/Users/me/网店 shop", "UCRT64:/", "CLANGARM64:/c"] { #expect(ShellTitle.inConsole(git) == "") }
        for other in ["MINGW64: a talk", "vim a.exe", #"C:\work\notes.txt"#, #"C:\a.exe is new"#, "✳ claude", ""] { #expect(ShellTitle.inConsole(other) == other) }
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
