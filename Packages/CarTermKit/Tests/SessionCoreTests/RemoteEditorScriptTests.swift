import Foundation
import Testing
@testable import SessionCore

/// Runs the editor command the way sshd would (`$SHELL -c COMMAND`), with fake editors
/// that record what they were given (technical-design.md §13 编辑器临时设置).
@Suite(.serialized) struct RemoteEditorScriptTests {
    struct Env {
        let root: URL
        var home: URL { root.appendingPathComponent("home") }
        var bin: URL { root.appendingPathComponent("bin") }
        var out: URL { root.appendingPathComponent("out") }
        var tmp: URL { root.appendingPathComponent("tmp") }
    }

    func makeEnv() throws -> Env {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-editor-\(UUID().uuidString)")
        let e = Env(root: root)
        for d in [e.home, e.bin, e.out, e.tmp] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        // Like a real user: the login shell's own startup files put the editors on PATH
        // (macOS's /etc/zprofile reorders PATH, so the environment alone is not enough).
        for rc in [".zshrc", ".bash_profile"] {
            try "export PATH=\"\(e.bin.path):$PATH\"\n".write(to: e.home.appendingPathComponent(rc), atomically: true, encoding: .utf8)
        }
        func tool(_ name: String, _ body: String) throws {
            let u = e.bin.appendingPathComponent(name)
            try ("#!/bin/sh\n" + body).write(to: u, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
        }
        try tool("vim", """
            if [ "$1" = --version ]; then echo "VIM - Vi IMproved 9.1 (fake)"; exit 0; fi
            for a in "$@"; do printf '%s\\n' "$a"; done > "$OUT/vim.args"
            pwd -P > "$OUT/vim.pwd"
            """)
        try tool("nano", """
            if [ "$1" = --help ]; then echo " -f <file> --rcfile=<file>  -l --linenumbers  -m --mouse  --softwrap"; exit 0; fi
            for a in "$@"; do
              printf '%s\\n' "$a"
              case $a in --rcfile=*) rc=${a#--rcfile=}; cp "$rc" "$OUT/nano.rc"; dirname "$rc" > "$OUT/nano.dir";; esac
            done > "$OUT/nano.args"
            """)
        // Graphical editors' command-line tools, and a pager.
        for name in ["code", "subl", "mate", "pg"] {
            try tool(name, """
                if [ "$1" = --version ]; then echo called > "$OUT/\(name).version"; exit 0; fi
                for a in "$@"; do printf '%s\\n' "$a"; done > "$OUT/\(name).args"
                """)
        }
        try tool("vi", """
            if [ "$1" = --version ]; then echo "nvi 1.81 (fake)"; exit 0; fi
            for a in "$@"; do printf '%s\\n' "$a"; done > "$OUT/vi.args"
            """)
        return e
    }

    @discardableResult
    func run(_ e: Env, shell: String, editor: String?, path: String, readOnly: Bool = false, conveniences: Bool = true,
             line: Int? = nil) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-c", RemoteEditor.command(for: path, conveniences: conveniences, readOnly: readOnly, line: line)]
        var env = ["HOME": e.home.path, "PATH": e.bin.path + ":/usr/bin:/bin", "SHELL": shell,
                   "OUT": e.out.path, "TMPDIR": e.tmp.path, "TERM": "xterm-256color"]
        if let editor { env["EDITOR"] = editor }
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// Runs a local tab's command the way libghostty does (`bash -c "exec -l COMMAND"`).
    @discardableResult
    func runLocal(_ e: Env, _ command: String, shell: String = "/bin/zsh", env extra: [String: String] = [:]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["--noprofile", "--norc", "-c", "exec -l \(command)"]
        p.environment = ["HOME": e.home.path, "PATH": e.bin.path + ":/usr/bin:/bin", "SHELL": shell,
                         "OUT": e.out.path, "TMPDIR": e.tmp.path, "TERM": "xterm-256color", "ENV": ""].merging(extra) { $1 }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// The local editor (technical-design.md §13 编辑器临时设置, 取编辑器与传参): `$VISUAL` or
    /// `$EDITOR` with arguments, as the user's shell would split them; no temporary settings.
    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func localEditorTakesArguments(shell: String) throws {
        let e = try makeEnv()
        defer { try? FileManager.default.removeItem(at: e.root) }
        let path = "/srv/a b/it's.txt"
        func args(_ name: String) -> [String] { lines(e.out.appendingPathComponent("\(name).args")) }

        try runLocal(e, RemoteEditor.localCommand(for: path), shell: shell, env: ["EDITOR": "code --wait"])
        #expect(args("code") == ["--wait", path])
        // Not asked for its version: nothing about how it starts depends on it.
        #expect(!FileManager.default.fileExists(atPath: e.out.appendingPathComponent("code.version").path))
        try runLocal(e, RemoteEditor.localCommand(for: path), shell: shell, env: ["VISUAL": "vim -c 'set nu'", "EDITOR": "code"])
        #expect(args("vim") == ["-c", "set nu", path])          // VISUAL first, quotes kept
        try runLocal(e, RemoteEditor.localCommand(for: path), shell: shell)
        #expect(args("vim") == [path])                           // none set: vim, plain
        let spaced = e.bin.appendingPathComponent("my editor")
        try FileManager.default.copyItem(at: e.bin.appendingPathComponent("subl"), to: spaced)
        try runLocal(e, RemoteEditor.localCommand(for: path), shell: shell, env: ["EDITOR": spaced.path])
        #expect(lines(e.out.appendingPathComponent("subl.args")) == [path])
    }

    @Test func localEditorGoesToTheLine() throws {
        let e = try makeEnv()
        defer { try? FileManager.default.removeItem(at: e.root) }
        func args(_ name: String) -> [String] { lines(e.out.appendingPathComponent("\(name).args")) }
        try runLocal(e, RemoteEditor.localCommand(for: "/x", line: 6), env: ["EDITOR": "vim"])
        #expect(args("vim") == ["+6", "/x"])
        try runLocal(e, RemoteEditor.localCommand(for: "/x", line: 42), env: ["EDITOR": "code --wait"])
        #expect(args("code") == ["--wait", "-g", "/x:42"])
        try runLocal(e, RemoteEditor.localCommand(for: "/x", line: 7), env: ["EDITOR": "subl -w"])
        #expect(args("subl") == ["-w", "/x:7"])
        try runLocal(e, RemoteEditor.localCommand(for: "/x", line: 3), env: ["EDITOR": "mate -w"])
        #expect(args("mate") == ["-w", "-l", "3", "/x"])
        try runLocal(e, RemoteEditor.localCommand(for: "/x", line: 9), env: ["EDITOR": "pg"])
        #expect(args("pg") == ["/x"])                          // unknown: no line, never a "+9" file
    }

    @Test func localPagerTakesArguments() throws {
        let e = try makeEnv()
        defer { try? FileManager.default.removeItem(at: e.root) }
        try runLocal(e, RemoteEditor.localPagerCommand(for: "/a b/it's.log"), env: ["PAGER": "pg -R"])
        #expect(lines(e.out.appendingPathComponent("pg.args")) == ["-R", "/a b/it's.log"])
    }

    func lines(_ u: URL) -> [String] {
        ((try? String(contentsOf: u, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }
    }

    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func vimGetsSettingsBeforeTheVimrcAndWritesNothing(shell: String) throws {
        let e = try makeEnv()
        defer { try? FileManager.default.removeItem(at: e.root) }
        let path = "/srv/a b/it's \"x\".txt"
        try run(e, shell: shell, editor: nil, path: path)      // no $EDITOR: vim is found first
        let args = lines(e.out.appendingPathComponent("vim.args"))
        #expect(args == ["--cmd", RemoteEditor.vimSettings, "--", path])
        #expect(try FileManager.default.contentsOfDirectory(atPath: e.tmp.path).isEmpty)
    }

    /// The editor starts in the file's directory (the files panel follows the tab, §6.4),
    /// with and without the temporary settings.
    @Test(arguments: ["/bin/zsh", "/bin/bash"], [true, false])
    func editorStartsInTheFilesDirectory(shell: String, conveniences: Bool) throws {
        let e = try makeEnv()
        defer { try? FileManager.default.removeItem(at: e.root) }
        let dir = e.root.appendingPathComponent("a dir's")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try run(e, shell: shell, editor: "vim", path: dir.path + "/x.txt", conveniences: conveniences)
        // realpath(3): Foundation's symlink resolution drops /private from /private/var.
        let real = realpath(dir.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? dir.path
        #expect(lines(e.out.appendingPathComponent("vim.pwd")) == [real])
    }

    @Test func editorWithArgumentsKeepsThem() throws {
        let e = try makeEnv()
        defer { try? FileManager.default.removeItem(at: e.root) }
        try run(e, shell: "/bin/zsh", editor: "vim -p", path: "/x")
        #expect(lines(e.out.appendingPathComponent("vim.args")) == ["--cmd", RemoteEditor.vimSettings, "-p", "--", "/x"])
    }

    @Test func editorPathWithSpacesIsOneCommand() throws {
        let e = try makeEnv()
        defer { try? FileManager.default.removeItem(at: e.root) }
        let spaced = e.bin.appendingPathComponent("my vim")
        try FileManager.default.copyItem(at: e.bin.appendingPathComponent("vim"), to: spaced)
        try run(e, shell: "/bin/zsh", editor: spaced.path, path: "/x")
        #expect(lines(e.out.appendingPathComponent("vim.args")) == ["--cmd", RemoteEditor.vimSettings, "--", "/x"])
    }

    @Test func readOnlyAddsTheViewFlag() throws {
        let e = try makeEnv()
        defer { try? FileManager.default.removeItem(at: e.root) }
        try run(e, shell: "/bin/zsh", editor: "vim", path: "/x", readOnly: true)
        #expect(lines(e.out.appendingPathComponent("vim.args")) == ["--cmd", RemoteEditor.vimSettings, "-R", "--", "/x"])
        try run(e, shell: "/bin/zsh", editor: "vim", path: "/y", readOnly: true, conveniences: false)
        #expect(lines(e.out.appendingPathComponent("vim.args")) == ["-R", "--", "/y"])
        try run(e, shell: "/bin/bash", editor: "nano", path: "/z", readOnly: true)
        let nano = lines(e.out.appendingPathComponent("nano.args"))
        #expect(nano.first?.hasPrefix("--rcfile=") == true && nano.dropFirst() == ["-v", "--", "/z"])
    }

    @Test func viThatIsNotVimIsLeftAlone() throws {
        let e = try makeEnv()
        defer { try? FileManager.default.removeItem(at: e.root) }
        try run(e, shell: "/bin/bash", editor: "vi", path: "/x")
        #expect(lines(e.out.appendingPathComponent("vi.args")) == ["/x"])
    }

    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func nanoGetsATemporaryRcfileThatIsRemoved(shell: String) throws {
        let e = try makeEnv()
        defer { try? FileManager.default.removeItem(at: e.root) }
        // The user's own nanorc comes after ours, so their `unset mouse` wins.
        try "unset mouse\nset tabsize 8\n".write(to: e.home.appendingPathComponent(".nanorc"), atomically: true, encoding: .utf8)
        let status = try run(e, shell: shell, editor: "nano", path: "/srv/notes.md")
        #expect(status == 0)
        let rc = lines(e.out.appendingPathComponent("nano.rc"))
        // Only options this nano lists in --help; ours first, the user's after.
        #expect(rc.filter { $0.hasPrefix("set ") || $0.hasPrefix("unset ") } == ["set linenumbers", "set mouse", "set softwrap", "unset mouse", "set tabsize 8"])
        #expect(rc.first?.hasPrefix("# carTerm") == true)
        let args = lines(e.out.appendingPathComponent("nano.args"))
        #expect(args.count == 3 && args[0].hasPrefix("--rcfile=") && args[1] == "--" && args[2] == "/srv/notes.md")
        // The temp dir is gone once nano exits; the user's nanorc is untouched.
        let dir = lines(e.out.appendingPathComponent("nano.dir")).first ?? ""
        #expect(dir.contains("carterm-edit.") && !FileManager.default.fileExists(atPath: dir))
        #expect(try String(contentsOf: e.home.appendingPathComponent(".nanorc"), encoding: .utf8) == "unset mouse\nset tabsize 8\n")
    }

    @Test func staleTempDirsOfOursAreCleanedOthersKept() throws {
        let e = try makeEnv()
        defer { try? FileManager.default.removeItem(at: e.root) }
        let fm = FileManager.default
        let stale = e.tmp.appendingPathComponent("carterm-edit.OLD123")
        let fresh = e.tmp.appendingPathComponent("carterm-edit.NEW456")
        let other = e.tmp.appendingPathComponent("someone-else.OLD")
        for d in [stale, fresh, other] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        let old = Date().addingTimeInterval(-2 * 86400)
        for d in [stale, other] { try fm.setAttributes([.modificationDate: old], ofItemAtPath: d.path) }
        try run(e, shell: "/bin/zsh", editor: "nano", path: "/x")
        #expect(!fm.fileExists(atPath: stale.path))
        #expect(fm.fileExists(atPath: fresh.path) && fm.fileExists(atPath: other.path))
    }

    /// ⌘-click on `file:42` (§13 ⌘ 点击路径): editors that know `+N` start on that line.
    @Test func aLineGoesToEditorsThatTakeIt() throws {
        let e = try makeEnv()
        defer { try? FileManager.default.removeItem(at: e.root) }
        try run(e, shell: "/bin/zsh", editor: "vim", path: "/x", line: 42)
        #expect(lines(e.out.appendingPathComponent("vim.args")) == ["--cmd", RemoteEditor.vimSettings, "+42", "--", "/x"])
        try run(e, shell: "/bin/bash", editor: "vim", path: "/y", conveniences: false, line: 7)
        #expect(lines(e.out.appendingPathComponent("vim.args")) == ["+7", "/y"])
        try run(e, shell: "/bin/bash", editor: "nano", path: "/z", line: 3)
        #expect(lines(e.out.appendingPathComponent("nano.args")).dropFirst() == ["+3", "--", "/z"])
        try run(e, shell: "/bin/zsh", editor: "vi", path: "/w", line: 9)
        #expect(lines(e.out.appendingPathComponent("vi.args")) == ["+9", "/w"])
        // Another editor: no guess at its syntax.
        try FileManager.default.copyItem(at: e.bin.appendingPathComponent("vi"), to: e.bin.appendingPathComponent("hx"))
        try run(e, shell: "/bin/zsh", editor: "hx", path: "/v", line: 5)
        #expect(lines(e.out.appendingPathComponent("vi.args")) == ["/v"])
    }

    @Test func conveniencesOffIsThePlainCommand() {
        #expect(RemoteEditor.command(for: "/x", conveniences: false).contains("CARTERM_EDIT_2=rw CARTERM_EDIT_3=plain"))
    }
}
