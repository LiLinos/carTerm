import Foundation
import Testing
@testable import TerminalEngine

@Suite struct OutputHighlighterTests {
    typealias Role = HighlightPalette.Role

    func run(_ h: OutputHighlighter, _ s: String, colours: Bool = true) -> String {
        let bytes = Array(s.utf8)
        let out = bytes.withUnsafeBytes { h.process($0, colours: colours) }
        return out.map { String(decoding: $0, as: UTF8.self) } ?? s
    }
    func hl(_ s: String) -> String { run(OutputHighlighter(), s) }
    /// `s` as the highlighter colours it; an error is bold too.
    func c(_ role: Role, _ s: String) -> String {
        role == .error ? "\u{1B}[1;38;5;\(role.index)m\(s)\u{1B}[22;39m" : "\u{1B}[38;5;\(role.index)m\(s)\u{1B}[39m"
    }
    /// Removes exactly the sequences the highlighter adds.
    func strip(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}\\[(?:1;)?38;5;\\d+m", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\u{1B}\\[(?:22;)?39m", with: "", options: .regularExpression)
    }

    @Test func lsLongLine() {
        let line = "drwxr-xr-x@  9 africarlee  staff   288 Oct 14 10:54 .android\r\n"
        let out = hl(line)
        // d r w x | r - x | r - x
        #expect(out.hasPrefix(c(.kind, "d") + c(.info, "r") + c(.warn, "w") + c(.success, "x") + c(.info, "r") + "-" + c(.success, "x")))
        #expect(out.contains(c(.number, "288")))
        #expect(out.contains(c(.datetime, "Oct 14 10:54")))
        #expect(strip(out) == line)
        // Directory and link names are blue; file names stay plain.
        #expect(out.contains(c(.info, ".android")))
        #expect(hl("lrwxr-xr-x  1 a staff  25 Nov 23 07:21 projects -> /srv/x\n").contains(c(.info, "projects -> /srv/x")))
        let file = hl("-rw-r--r--@  1 a  staff  41 Mar  4  2026 .bashrc\n")
        #expect(file.hasSuffix(" .bashrc\n"))
        #expect(strip(file) == "-rw-r--r--@  1 a  staff  41 Mar  4  2026 .bashrc\n")
    }

    @Test func keywordsAndTokens() {
        #expect(hl("Error: permission denied\n") == c(.error, "Error") + ": " + c(.info, "permission") + " " + c(.error, "denied") + "\n")
        #expect(hl("warning: deprecated\n").contains(c(.warn, "warning")))
        #expect(hl("Tests passed, all OK\n").contains(c(.success, "passed")))
        #expect(hl("listen 192.168.1.20:22 on 2026-11-25 04:46:24\n").contains(c(.datetime, "192.168.1.20:22")))
        #expect(hl("2026-11-25 04:46:24 started\n").hasPrefix(c(.datetime, "2026-11-25 04:46:24")))
        #expect(hl("see https://example.com/a?b=1 now").contains(c(.info, "https://example.com/a?b=1")))
        #expect(hl("cat /etc/hosts ~/x ./a ../b").contains(c(.path, "/etc/hosts")))
        #expect(hl("cat /etc/hosts ~/x ./a ../b").contains(c(.path, "~/x")))
        #expect(hl("ls -al --color=auto").contains(c(.option, "-al")))
        #expect(hl("ls -al --color=auto").contains(c(.option, "--color=auto")))
        #expect(hl("echo \"hi there\" 'x'").contains(c(.string, "\"hi there\"")))
        #expect(hl("used 42% of 0x1F").contains(c(.number, "42%")))
        #expect(hl("used 42% of 0x1F").contains(c(.number, "0x1F")))
    }

    @Test func leavesWordsAndIdentifiersAlone() {
        // No colour inside words, file names or versions glued to letters.
        #expect(hl("errorless v2 abc123 file.txt") == "errorless v2 abc123 file.txt")
        #expect(hl("a-b well-known") == "a-b well-known")
    }

    @Test func programColoursArePreserved() {
        // ls --color: the coloured name stays as the program drew it; after the reset, plain
        // text is coloured again.
        let s = "\u{1B}[01;34merror_dir\u{1B}[0m error\n"
        #expect(hl(s) == "\u{1B}[01;34merror_dir\u{1B}[0m " + c(.error, "error") + "\n")
        // 38;2 / 38;5 set the foreground too; 48 (background) alone does not.
        #expect(hl("\u{1B}[38;5;208merror\u{1B}[39m") == "\u{1B}[38;5;208merror\u{1B}[39m")
        #expect(hl("\u{1B}[48;5;1merror") == "\u{1B}[48;5;1m" + c(.error, "error"))
        // Reverse video is left alone.
        #expect(hl("\u{1B}[7merror\u{1B}[27m") == "\u{1B}[7merror\u{1B}[27m")
    }

    func run(_ h: OutputHighlighter, _ s: String, fullScreen: Bool) -> String {
        let out = Array(s.utf8).withUnsafeBytes { h.process($0, colours: true, fullScreen: fullScreen) }
        return out.map { String(decoding: $0, as: UTF8.self) } ?? s
    }

    @Test func fullScreenPrograms() {
        // tmux / vim (alternate screen): coloured by default, plain when that is switched off.
        let h = OutputHighlighter()
        #expect(run(h, "\u{1B}[?1049h", fullScreen: true) == "\u{1B}[?1049h")
        #expect(run(h, "error 42\r\n", fullScreen: true) == c(.error, "error") + " " + c(.number, "42") + "\r\n")
        #expect(run(h, "error 42\r\n", fullScreen: false) == "error 42\r\n")
        _ = run(h, "\u{1B}[?1049l", fullScreen: false)
        #expect(run(h, "error", fullScreen: false) == c(.error, "error"))
    }

    @Test func escapeSequencesWithIntermediates() {
        // ESC ( 0 switches to line drawing (tmux borders); its final byte is not text.
        #expect(hl("\u{1B}(0qqq\u{1B}(B error") == "\u{1B}(0qqq\u{1B}(B " + c(.error, "error"))
        #expect(hl("\u{1B}(0") == "\u{1B}(0")
        #expect(hl("\u{1B}#8") == "\u{1B}#8")
        // Split across reads.
        let h = OutputHighlighter()
        #expect(run(h, "\u{1B}(") == "\u{1B}(")
        #expect(run(h, "0 1") == "0 " + c(.number, "1"))
    }

    @Test func stateSurvivesChunkBoundaries() {
        // An escape sequence split across reads keeps its meaning, and goes on when it is whole.
        let h = OutputHighlighter()
        #expect(run(h, "a\u{1B}[3") == "a")
        #expect(run(h, "1merror") == "\u{1B}[31merror")          // still red from the program
        #expect(run(h, "\u{1B}[0m error") == "\u{1B}[0m " + c(.error, "error"))
        // An OSC title containing words is not touched, even split.
        let h2 = OutputHighlighter()
        #expect(run(h2, "\u{1B}]0;error ") == "\u{1B}]0;error ")
        #expect(run(h2, "42\u{07}ok") == "42\u{07}" + c(.success, "ok"))
    }

    @Test func passThroughCases() {
        // Disabled, bulk output, and bytes that are not UTF-8.
        #expect(run(OutputHighlighter(), "error", colours: false) == "error")
        let big = String(repeating: "error ", count: 3000)
        #expect(run(OutputHighlighter(), big) == big)
        let bad: [UInt8] = Array("error ".utf8) + [0xFF, 0x20, 0x41]
        #expect(bad.withUnsafeBytes { OutputHighlighter().process($0, colours: true) } == nil)
        // Text survives untouched apart from the added sequences.
        let sample = "total 1744\r\n-rw-r--r--  1 root wheel  41 Mar  4  2026 .bashrc\r\nfatal: not a git repository\r\n"
        #expect(strip(hl(sample)) == sample)
    }

    /// Every theme: everything readable on its background, and errors, bold besides, more so
    /// than whatever only helps to read.
    @Test func coloursOnEveryTheme() throws {
        for t in TerminalTheme.builtIn {
            let bg = try #require(HighlightPalette.RGB(hex: t.background ?? "#282c34"))
            let p = t.highlights
            for role in Role.allCases {
                #expect(p[role].contrast(with: bg) >= 4.5, "\(t.id) \(role) \(p[role].hex)")
            }
            for role in [Role.info, .kind, .number, .datetime, .option, .path, .string] {
                #expect(p[.error].contrast(with: bg) > p[role].contrast(with: bg), "\(t.id) \(role)")
            }
        }
        #expect(abs(HighlightPalette.RGB(0xffffff).contrast(with: .init(0)) - 21) < 0.01)
        // carTerm's own dark theme shows the colours as they are written down.
        #expect(TerminalTheme.carTermDark.highlights == HighlightPalette.dark)
    }

    /// The colours are entries of the terminal's colour table: the theme says what they are.
    @Test func coloursAreInTheConfiguration() {
        for t in TerminalTheme.builtIn {
            for role in Role.allCases { #expect(t.configLines.contains("palette = \(role.index)=\(t.highlights[role].hex)")) }
        }
        #expect(TerminalTheme.carTermDark.highlights != TerminalTheme.carTermLight.highlights)
    }

    /// A program that names one of those entries still gets the colour it means.
    @Test func reservedEntriesAreSaidInFull() {
        #expect(hl("\u{1B}[38;5;57mx") == "\u{1B}[38;2;95;0;255mx")
        #expect(hl("\u{1B}[1;48;5;54;38;5;15mx") == "\u{1B}[1;48;2;95;0;135;38;5;15mx")
        #expect(hl("\u{1B}[38:5:63mx") == "\u{1B}[38;2;95;95;255mx")
        #expect(hl("\u{1B}[4;58;5;55mx") == "\u{1B}[4;58;2;95;0;175mx")
        // Also in bulk, with the colouring off, and cut in two by a read.
        #expect(run(OutputHighlighter(), "\u{1B}[38;5;57m", colours: false) == "\u{1B}[38;2;95;0;255m")
        let h = OutputHighlighter()
        #expect(run(h, "a \u{1B}[38;5;5") == "a ")
        #expect(run(h, "7mb") == "\u{1B}[38;2;95;0;255mb")
        // Everything else passes as it came: other entries, full colours with a 54 in them,
        // blink (5) next to a reserved number's digits, key modes.
        for s in ["\u{1B}[38;5;53m", "\u{1B}[38;5;64m", "\u{1B}[38;2;5;57;54m", "\u{1B}[48;2;38;5;57m", "\u{1B}[5;57m",
                  "\u{1B}[38:2::5:57:54m", "\u{1B}[>4;2m", "\u{1B}[m"] {
            #expect(hl(s) == s, "\(s.debugDescription)")
        }
    }

    @Test func aDirectorysSizeIsNotAYear() {
        // 4096 is the size of nearly every directory on Linux.
        for (line, name) in [("drwxr-xr-x 4 demo demo 4096 Dec 20 09:12 app\r\n", "app"),
                             ("drwxr-xr-x  4 a  staff  128 Dec  3  2025 my dir\n", "my dir"),
                             ("drwxr-xr-x  2 root root 4096 12月 20 09:12 数据 备份\n", "数据 备份"),
                             ("drwxr-xr-x 2 a a 4.0K 20 Dec 09:12 app\n", "app"),
                             ("drwxr-xr-x 2 a a 4096 2026-12-20 09:12 app\n", "app"),
                             ("drwxr-xr-x 2 a a 4096 2026-12-20 09:12:33.123456789 +0800 app\n", "app"),
                             ("lrwxrwxrwx 1 a a 2048 12-20 09:12 x -> /srv/x\n", "x -> /srv/x")] {
            let out = hl(line)
            #expect(out.contains(c(.info, name)), "\(out.debugDescription)")
            #expect(strip(out) == line)
        }
        #expect(hl("drwxr-xr-x 4 demo demo 4096 Dec 20 09:12 app\n").contains(c(.number, "4096") + " " + c(.datetime, "Dec 20 09:12") + " "))
        #expect(hl("-rw-r--r-- 1 a a 7 12月 22 21:56 x\n").contains(c(.datetime, "12月 22 21:56")))
        #expect(hl("于 12月20日发布").contains(c(.datetime, "12月20日") + "发布"))
    }

    /// Chinese is written without spaces: it ends a word, a URL and a path like one would.
    @Test func nextToChinese() {
        #expect(hl("发生error了") == "发生" + c(.error, "error") + "了")
        #expect(hl("共3个文件，监听127.0.0.1，端口8080") == "共" + c(.number, "3") + "个文件，监听" + c(.datetime, "127.0.0.1") + "，端口" + c(.number, "8080"))
        #expect(hl("见https://example.com/a?b=1，然后继续") == "见" + c(.info, "https://example.com/a?b=1") + "，然后继续")
        #expect(hl("打开 https://example.com/x看看") == "打开 " + c(.info, "https://example.com/x") + "看看")
        #expect(hl("“https://example.com/x”。") == "“" + c(.info, "https://example.com/x") + "”。")
        #expect(hl("完成100%，用时2.5秒") == "完成" + c(.number, "100%") + "，用时" + c(.number, "2.5") + "秒")
        #expect(hl("修改/etc/hosts即可") == "修改" + c(.path, "/etc/hosts") + "即可")
        #expect(hl("放在~/.config里") == "放在" + c(.path, "~/.config") + "里")
        #expect(hl("加--force强制") == "加" + c(.option, "--force") + "强制")
        #expect(hl("于2026年12月20日发布") == "于" + c(.datetime, "2026年12月20日") + "发布")
        #expect(hl("在10:30开始") == "在" + c(.datetime, "10:30") + "开始")
        // A path of Chinese names as before; "or" is no path; words of Latin letters are whole.
        #expect(hl("cat /data/报告/第1章.txt") == "cat " + c(.path, "/data/报告/第1章.txt"))
        for s in ["前端/backend", "是/否", "errorless的v2版", "变量名abc123不变", "naïf éerror"] { #expect(hl(s) == s, "\(s)") }
    }

    /// What programs say in a Chinese locale has the colours of its English counterpart; the
    /// same words in a sentence have none.
    @Test func chineseMessages() {
        #expect(hl("ls: 无法访问 'x': 没有那个文件或目录\n") == "ls: " + c(.error, "无法访问") + " " + c(.string, "'x'") + ": " + c(.error, "没有那个文件或目录") + "\n")
        #expect(hl("bash: /root: 权限不够").hasSuffix(c(.error, "权限不够")))
        #expect(hl("bash: foo：未找到命令").hasSuffix(c(.error, "未找到命令")))
        #expect(hl("make: *** [all] 错误 1") == "make: *** [all] " + c(.error, "错误") + " " + c(.number, "1"))
        #expect(hl("a.c:3:1: 致命错误：x.h：没有那个文件或目录").contains(c(.error, "致命错误") + "："))
        #expect(hl("警告：已弃用") == c(.warn, "警告") + "：" + c(.warn, "已弃用"))
        #expect(hl("连接超时\r\n") == c(.warn, "连接超时") + "\r\n")
        #expect(hl("构建失败\r\n") == "构建" + c(.error, "失败") + "\r\n")
        #expect(hl("登录失败：3 次").contains(c(.error, "失败") + "："))
        for s in ["这样就无法打开了。", "如果失败，会再试", "常见的错误有几种", "检查完了，没有失败", "0 个失败", "没有error", "给出警告信息"] { #expect(hl(s) == s.replacingOccurrences(of: "0 个", with: c(.number, "0") + " 个"), "\(s)") }
        #expect(hl("10 个失败").contains(c(.error, "失败")))
    }

    // MARK: What a program left behind (technical-design.md §4.7)

    let start = "\u{1B}]133;C\u{07}", done = "\u{1B}]133;D;137\u{07}"

    @Test func aKilledProgramsModesAreTakenBack() {
        let h = OutputHighlighter()
        _ = run(h, start)
        _ = run(h, "\u{1B}[?1000h\u{1B}[?1002h\u{1B}[?1003h\u{1B}[?1006h\u{1B}[?1004h\u{1B}[?2004h\u{1B}[?25l\u{1B}[>1u")
        #expect(run(h, done) == done + "\u{1B}[?25h" + [1000, 1002, 1003, 1004, 1006, 2004].map { "\u{1B}[?\($0)l" }.joined() + "\u{1B}[<1u")
        #expect(h.outputState.modes.on == [25] && h.outputState.keys.isEmpty)
        // Once: the next command has nothing to take back.
        #expect(run(h, start) == start)
        #expect(run(h, done) == done)
        // Ended with ESC \\, that comes first.
        _ = run(h, start + "\u{1B}[?1003h")
        #expect(run(h, "\u{1B}]133;D\u{1B}\\$ ") == "\u{1B}]133;D\u{1B}\\\u{1B}[?1003l$ ")
    }

    /// A program that tidies up, and what the shell had on before the command.
    @Test func modesOfTheShellStay() {
        let h = OutputHighlighter()
        _ = run(h, "\u{1B}[?2031h\u{1B}[=5u" + start)
        _ = run(h, "\u{1B}[?1049h\u{1B}[?1003h\u{1B}[?25l x \u{1B}[?25h\u{1B}[?1003l\u{1B}[?1049l")
        #expect(run(h, done) == done)
        #expect(h.outputState.modes.on == [2031, 25])
        // What a program is not known to leave by accident is left to the user.
        _ = run(h, start + "\u{1B}[?5h")
        #expect(run(h, done) == done)
    }

    @Test func aDeadFullScreenProgramsScreenGoes() {
        let h = OutputHighlighter()
        _ = run(h, start + "\u{1B}[?1049h\u{1B}[?1002h\u{1B}[>5u")
        // A shell inside it says so (mc): not the end of it.
        #expect(run(h, done) == done)
        #expect(h.isAlternateScreen)
        h.shellInFront = { true }
        #expect(run(h, done) == done + "\u{1B}[?1049l\u{1B}[?1002l")
        #expect(!h.isAlternateScreen && !h.outputState.full && h.outputState.keys.isEmpty)
        #expect(run(h, "error") == c(.error, "error"))
        // The way it came.
        _ = run(h, start + "\u{1B}[?47h")
        #expect(run(h, done) == done + "\u{1B}[?47l")
    }

    /// `clear` empties the history before the screen, whose rows go into it.
    @Test func clearEmptiesTheHistoryAsWell() {
        let h = OutputHighlighter()
        #expect(run(h, "\u{1B}[3J\u{1B}[H\u{1B}[2J") == "\u{1B}[3J\u{1B}[H\u{1B}[2J\u{1B}[3J")
        // ⌃L keeps it; so does a program that empties it, writes, and clears the screen later.
        #expect(run(h, "\u{1B}[H\u{1B}[2J") == "\u{1B}[H\u{1B}[2J")
        #expect(run(h, "\u{1B}[3Jx\u{1B}[2J") == "\u{1B}[3Jx\u{1B}[2J")
        #expect(run(h, "\u{1B}[2J\u{1B}[3J\u{1B}[H") == "\u{1B}[2J\u{1B}[3J\u{1B}[H")
    }

    @Test func numbersInNamesStayPlain() {
        for s in ["demo@web-01 x", "retry-3 of node-07", "shop-db-1", "fastapi-0.115.0-py3-none-any.whl"] { #expect(hl(s) == s) }
        #expect(hl("exit -1") == "exit -" + c(.number, "1"))
        #expect(hl("lines 1-5") == "lines " + c(.number, "1") + "-" + c(.number, "5"))
    }

    @Test func errorsAreRealOnes() {
        // None counted, or a name: not the strongest colour on the screen.
        for s in ["Build finished with 0 errors", "no errors", "12 tests, 0 failed", "ls: error.log", "x86_64-unknown-linux",
                  "event payment-failed", "src/error.ts", "java.lang.Exception"] {
            #expect(!hl(s).contains("38;5;\(Role.error.index)m"), "\(s)")
        }
        for s in ["10 errors", "Error: x", "[ERROR] y", "npm ERR! code 1", "FAILED (errors=1)", "it failed.", "no such process", "未找到: not found"] {
            #expect(hl(s).contains("\u{1B}[1;38;5;\(Role.error.index)m"), "\(s)")
        }
        // A program's own bold is not ended by an error's.
        #expect(hl("\u{1B}[1man error here") == "\u{1B}[1man \u{1B}[38;5;\(Role.error.index)merror\u{1B}[39m here")
        #expect(hl("\u{1B}[1mb\u{1B}[22m error") == "\u{1B}[1mb\u{1B}[22m " + c(.error, "error"))
    }

    /// Reads end anywhere: a word is coloured whole or not at all.
    @Test func wordsAcrossReads() {
        func parts(_ p: [String]) -> [String] { let h = OutputHighlighter(); return p.map { run(h, $0) } }
        // Typed one key at a time: the 1 belongs to the name.
        #expect(parts(["ssh ", "w", "e", "b", "1"]) == ["ssh ", "w", "e", "b", "1"])
        #expect(parts(["e", "r", "r", "o", "r"]) == ["e", "r", "r", "o", "r"])
        // A number goes on in the colour it began with.
        #expect(parts(["port 80", "80 open"]) == ["port " + c(.number, "80"), c(.number, "80") + " open"])
        #expect(parts(["cat /usr/lo", "cal/bin x"]) == ["cat " + c(.path, "/usr/lo"), c(.path, "cal/bin") + " x"])
        // What turns out to be another word stays as it is.
        #expect(parts(["port 80", "x"]) == ["port " + c(.number, "80"), "x"])
        // Across a colour change as well; a space, a new line or a jump starts over.
        #expect(parts(["web\u{1B}[31m\u{1B}[0m1"]) == ["web\u{1B}[31m\u{1B}[0m1"])
        #expect(parts(["web", " 1"]) == ["web", " " + c(.number, "1")])
        #expect(parts(["web\r\n", "1"]) == ["web\r\n", c(.number, "1")])
        #expect(parts(["web\u{1B}[5G", "1"]) == ["web\u{1B}[5G", c(.number, "1")])
        // A line editor goes back over what it wrote and writes it again.
        #expect(parts(["web1", "\u{08}2", "\u{1B}[2Db3"]) == ["web1", "\u{08}2", "\u{1B}[2Db3"])
        #expect(parts(["ab 1", "\u{08}\u{08}\u{08}7"]) == ["ab " + c(.number, "1"), "\u{08}\u{08}\u{08}" + c(.number, "7")])
    }

    @Test func charactersCutInTwo() {
        // The rest of the read keeps its colours; the bytes of the cut character pass as they are.
        let whole = Array("ok 你好 42 错误 error\n".utf8)
        for cut in 1..<whole.count {
            let h = OutputHighlighter()
            var out = Data()
            for part in [Data(whole[..<cut]), Data(whole[cut...])] {
                part.withUnsafeBytes { out.append(h.process($0, colours: true) ?? part) }
            }
            let text = String(decoding: out, as: UTF8.self)
            #expect(strip(text) == "ok 你好 42 错误 error\n", "cut at \(cut)")
            #expect(cut <= 2 || text.hasPrefix(c(.success, "ok")), "cut at \(cut)")
        }
        let cutBytes: [UInt8] = Array("error ".utf8) + [0xE4, 0xBD]     // first two bytes of 你
        let out = cutBytes.withUnsafeBytes { OutputHighlighter().process($0, colours: true) }
        #expect(out == Data(c(.error, "error").utf8) + Data([0x20, 0xE4, 0xBD]))
    }

    /// What the service has to make of the same output (`Service/src/colour.rs`, §23.8): it goes by
    /// these rules, but reads output with a program of its own. `make service` and
    /// `Service/build.sh test` once the file has changed.
    @Test func theServicesExamples() throws {
        struct Case: Codable, Equatable { var full = true; var pieces: [String], said: [String] }
        struct Rules: Codable, Equatable { var on = true, full = true; var pattern: String, groups: [String], names: String, entries: [String: Int] }
        struct All: Codable, Equatable { var rules: Rules, cases: [Case] }
        // A character for each byte.
        func text(_ d: some Sequence<UInt8>) -> String { String(String.UnicodeScalarView(d.map { Unicode.Scalar($0) })) }
        func made(_ pieces: [[UInt8]], full: Bool = true) -> Case {
            let h = OutputHighlighter(), n = Ticks()
            h.clock = { n.next() }
            h.shellInFront = { true }
            return Case(full: full, pieces: pieces.map(text), said: pieces.map { p in text(p.withUnsafeBytes { h.process($0, colours: true, fullScreen: full) } ?? Data(p)) })
        }
        let e = "\u{1B}", login = """
        total 1744\r\ndrwxr-xr-x@  9 africarlee  staff   288 Oct 14 10:54 .android\r\n-rwsr-xr-T  1 root wheel  41 Mar  4  2026 run.sh\r\n
        lrwxrwxrwx 1 a a 2048 12-20 09:12 x -> /srv/x\r\ndrwxr-xr-x  2 root root 4096 12月 20 09:12 数据 备份\r\n
        Error: permission denied, listen 192.168.1.20:22 on 2026-11-25 04:46:24, see https://example.com/a?b=1 now\r\n
        cat /etc/hosts ~/x ./a ../b --color=auto -al "hi there" 'x' 42% of 0x1F v2 abc123 file.txt web-01 6c:4b:90:11:22:33\r\n
        ls: 无法访问 'x': 没有那个文件或目录\r\n发生error了，共3个文件，监听127.0.0.1，见https://example.com/a?b=1，修改/etc/hosts即可\r\n
        0 errors, no errors, 10 errors, error.log, 没有error, 0 个失败, 构建失败\r\n警告：已弃用 naïf éerror 👍 done\r\n
        """.replacingOccurrences(of: "\n\r", with: "\r")
        let all = Array(login.utf8)
        var cases = [made([all]), made([all], full: false)] + [1, 7, 64].map { n in made(stride(from: 0, to: all.count, by: n).map { Array(all[$0..<min($0 + n, all.count)]) }) }
        for p in [
            ["\(e)[01;34merror_dir\(e)[0m error \(e)[38;5;208merror\(e)[39m \(e)[48;5;1merror\(e)[m \(e)[7merror\(e)[27m \(e)[1man error\(e)[22m error \(e)[38;2;1;2;3merror\(e)[39;4merror"],
            ["a\(e)[3", "1merror", "\(e)[0m error \(e)]0;error ", "42\u{07}ok \(e)(0error\(e)(B \(e)Perror\(e)\\ok"],
            ["\(e)[38;5;57mx\(e)[1;48;5;54;38;5;15mx\(e)[38:5:63mx\(e)[4;58;5;55mx\(e)[38;5;53m\(e)[38;2;5;57;54m\(e)[5;57m\(e)[38:2::5:57:54m\(e)[>4;2m", "a \(e)[38;5;5", "7mb"],
            ["ssh ", "w", "e", "b", "1 port 80", "80 open web\(e)[31m\(e)[0m1", " web\r\n", "1 web\(e)[5G", "1 web1", "\u{08}2", "\(e)[2Db3 1", "\u{08}\u{08}\u{08}7"],
            ["\(e)[3J\(e)[H\(e)[2J", "\(e)[H\(e)[2J\(e)[3Jx\(e)[2J"],
            ["\(e)]133;C\u{07}\(e)[?1000h\(e)[?1006h\(e)[?2004h\(e)[?25l\(e)[>1u", "\(e)]133;D;137\u{07}", "\(e)]133;C\u{07}\(e)]133;D\u{07}\(e)]133;C\u{07}\(e)[?1003h\(e)]133;D\(e)\\$ "],
            ["\(e)[?2031h\(e)]133;C\u{07}\(e)[?1049h\(e)[?1002h\(e)[>5u ok", "\(e)]133;D\u{07}ok"],
        ] { cases += [made(p.map { Array($0.utf8) }), made(p.map { Array($0.utf8) }, full: false)] }
        let r = OutputHighlighter.rules
        let now = All(rules: .init(pattern: r.pattern, groups: r.groups, names: r.names, entries: r.entries), cases: cases)
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../Service/tests/colour.json").standardizedFileURL
        guard (try? JSONDecoder().decode(All.self, from: Data(contentsOf: file))) != now else { return }
        let j = JSONEncoder()
        j.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try (j.encode(now) + Data("\n".utf8)).write(to: file)
        Issue.record("Service/tests/colour.json was behind; it is written anew: run Service/build.sh test")
    }
    final class Ticks: @unchecked Sendable {
        private var n: UInt64 = 0
        func next() -> UInt64 { n += 1_000_000_000; return n }
    }

    // MARK: Triggers (technical-design.md §17.3)

    typealias Tap = (highlights: [UserHighlight], lines: Bool, partial: Bool)
    func rule(_ pattern: String, fg: UInt32? = nil, bg: UInt32? = nil) -> UserHighlight {
        UserHighlight(id: UUID(), regex: try! NSRegularExpression(pattern: pattern),
                      foreground: fg.map(HighlightPalette.RGB.init), background: bg.map(HighlightPalette.RGB.init))
    }
    func run(_ h: OutputHighlighter, _ s: String, tap: Tap, colours: Bool = true) -> String {
        let d = Data(s.utf8)
        return d.withUnsafeBytes { h.process($0, colours: colours, triggers: tap).map { String(decoding: $0, as: UTF8.self) } ?? s }
    }
    let fgOn = "\u{1B}[38;2;1;2;3m", bgOn = "\u{1B}[48;2;4;5;6m", fgOff = "\u{1B}[39m", bgOff = "\u{1B}[49m"

    @Test func aUserHighlightOverridesTheBuiltInColours() {
        let tap: Tap = ([rule("disk .* failed", fg: 0x010203)], false, false)
        // "failed" alone is red by the built-in rules; inside the user's match it is the user's.
        #expect(run(OutputHighlighter(), "disk sda failed now\n", tap: tap) == "\(fgOn)disk sda failed\(fgOff) now\n")
        // Outside the match the built-in rules go on.
        #expect(run(OutputHighlighter(), "error: disk sda failed\n", tap: tap) == "\(c(.error, "error")): \(fgOn)disk sda failed\(fgOff)\n")
        // With the built-in colouring switched off, the user's still applies.
        #expect(run(OutputHighlighter(), "error: disk sda failed\n", tap: tap, colours: false) == "error: \(fgOn)disk sda failed\(fgOff)\n")
        #expect(run(OutputHighlighter(), "nothing to see\n", tap: tap, colours: false) == "nothing to see\n")
    }

    @Test func aBackgroundAloneKeepsTheBuiltInTextColours() {
        let tap: Tap = ([rule("job \\d+ failed", bg: 0x040506)], false, false)
        #expect(run(OutputHighlighter(), "job 42 failed\n", tap: tap)
            == "\(bgOn)job \(c(.number, "42")) \(c(.error, "failed"))\(bgOff)\n")
        let both: Tap = ([rule("job \\d+", fg: 0x010203, bg: 0x040506)], false, false)
        #expect(run(OutputHighlighter(), "job 42\n", tap: both, colours: false) == "\(fgOn)\(bgOn)job 42\(fgOff)\(bgOff)\n")
    }

    @Test func earlierUserRulesClaimTheirTextFirst() {
        let tap: Tap = ([rule("abc", fg: 0x010203), rule("bcd|xyz", bg: 0x040506)], false, false)
        // "bcd" overlaps the first rule's "abc": the second rule only gets "xyz".
        #expect(run(OutputHighlighter(), "abcd xyz\n", tap: tap, colours: false) == "\(fgOn)abc\(fgOff)d \(bgOn)xyz\(bgOff)\n")
    }

    @Test func userHighlightsLeaveProgramColoursAndFullScreenAlone() {
        let tap: Tap = ([rule("failed", fg: 0x010203)], false, false)
        // The program set a foreground, or a background: its text is not touched.
        #expect(run(OutputHighlighter(), "\u{1B}[32mfailed\u{1B}[0m failed\n", tap: tap, colours: false)
            == "\u{1B}[32mfailed\u{1B}[0m \(fgOn)failed\(fgOff)\n")
        #expect(run(OutputHighlighter(), "\u{1B}[44mfailed\u{1B}[49m failed\n", tap: tap, colours: false)
            == "\u{1B}[44mfailed\u{1B}[49m \(fgOn)failed\(fgOff)\n")
        // A full-screen program's screen is not output.
        let h = OutputHighlighter()
        #expect(run(h, "\u{1B}[?1049hfailed", tap: tap, colours: false) == "\u{1B}[?1049hfailed")
        #expect(run(h, "\u{1B}[?1049lfailed", tap: tap, colours: false) == "\u{1B}[?1049l\(fgOn)failed\(fgOff)")
        // Bulk output passes through.
        let big = String(repeating: "failed ", count: 3000)
        #expect(run(OutputHighlighter(), big, tap: tap, colours: false) == big)
    }

    /// Lines as the triggers get them.
    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var got: [String] = []
        func add(_ lines: [[UInt8]], _ unfinished: [UInt8]?) {
            lock.withLock {
                got += lines.map { String(decoding: $0, as: UTF8.self) }
                if let unfinished { got.append("…" + String(decoding: unfinished, as: UTF8.self)) }
            }
        }
        var all: [String] { lock.withLock { got } }
    }
    func lines(_ chunks: [String], partial: Bool = false) -> [String] {
        let h = OutputHighlighter(), sink = Lines()
        h.onLines = sink.add
        for s in chunks { _ = run(h, s, tap: ([], true, partial), colours: false) }
        return sink.all
    }

    /// Lines come only when a trigger asks, or while the terminal itself asks (a login).
    @Test func linesComeWithoutATriggerOnlyWhenAskedFor() {
        let h = OutputHighlighter(), sink = Lines()
        h.onLines = sink.add
        _ = run(h, "nobody asked\n", tap: ([], false, false), colours: false)
        #expect(sink.all.isEmpty)
        h.linesAlways = true
        _ = run(h, "me@nas's password: \nWelcome\n", tap: ([], false, false), colours: false)
        #expect(sink.all == ["me@nas's password: ", "Welcome"])
        h.linesAlways = false
        _ = run(h, "later\n", tap: ([], false, false), colours: false)
        #expect(sink.all.count == 2)
    }

    @Test func linesAreAssembledWithoutEscapeSequences() {
        #expect(lines(["one\ntwo\r\nthree"]) == ["one", "two"])
        // Split across reads, with colours in between, and a UTF-8 character cut in two.
        #expect(lines(["build \u{1B}[31mfai", "led\u{1B}[0m in 3s\n"]) == ["build failed in 3s"])
        let cut = Array("好的\n".utf8)
        let h = OutputHighlighter(), sink = Lines()
        h.onLines = sink.add
        for part in [Data(cut[0..<2]), Data(cut[2...])] { part.withUnsafeBytes { _ = h.process($0, colours: false, triggers: ([], true, false)) } }
        #expect(sink.all == ["好的"])
        // A carriage return without a line feed: the line is written over (a progress bar).
        #expect(lines(["10%\r50%\r100% done\n"]) == ["100% done"])
        // Backspace removes what was typed.
        #expect(lines(["lss\u{08} -l\n"]) == ["ls -l"])
        // Empty lines are not reported; a long line is cut.
        #expect(lines(["\n\n"]).isEmpty)
        #expect(lines([String(repeating: "x", count: 5000) + "\n"]).first?.utf8.count == OutputHighlighter.maxLine)
        // Nothing from a full-screen program.
        #expect(lines(["\u{1B}[?1049hstatus line\nmore\n\u{1B}[?1049lback\n"]) == ["back"])
    }

    @Test func anUnfinishedLineIsOfferedWhenAskedFor() {
        #expect(lines(["Password:"]).isEmpty)
        #expect(lines(["Password:"], partial: true) == ["…Password:"])
        #expect(lines(["a\nPass", "word:"], partial: true) == ["a", "…Pass", "…Password:"])
        // After a bare carriage return nothing stands there yet.
        #expect(lines(["50%\r"], partial: true) == ["…50%"] || lines(["50%\r"], partial: true).isEmpty)
        // Without a sink asked for, lines are not built at all.
        let h = OutputHighlighter(), sink = Lines()
        h.onLines = sink.add
        _ = run(h, "one\n", tap: ([], false, false), colours: false)
        #expect(sink.all.isEmpty)
    }

    @Test func bulkByRate() {
        final class Clock: @unchecked Sendable { var now: UInt64 = 5_000_000_000_000 }
        let t = Clock()
        let h = OutputHighlighter()
        h.clock = { t.now }
        let line = "error: build 42 failed at /src/main.c\n"          // 38 bytes, coloured
        let ms: UInt64 = 1_000_000
        // A flood, all within one window: coloured until 25.6 KB, then passed through.
        var outs: [String] = []
        for _ in 0..<1000 { outs.append(run(h, line)); t.now += 10_000 }     // 38 KB in 10 ms
        #expect(outs[0] != line && outs[100] != line)
        #expect(outs[700] == line && outs[999] == line)
        // Still fast in the next window: stays plain from its first read on.
        t.now += 100 * ms
        #expect(run(h, line) == line)
        // A pause: the next output is coloured again.
        t.now += 500 * ms
        #expect(run(h, line) != line)
        // Steady but readable output (1 KB every 50 ms, 20 KB/s) is never held back.
        var plain = 0
        for _ in 0..<80 {
            for _ in 0..<27 { if run(h, line) == line { plain += 1 } }
            t.now += 50 * ms
        }
        #expect(plain == 0)
        // The trigger highlights pause with it.
        let tap = (highlights: [UserHighlight(id: UUID(), regex: try! NSRegularExpression(pattern: "failed"), foreground: .init(0xff0000), background: nil)],
                   lines: false, partial: false)
        func runTap(_ s: String) -> String {
            let out = Array(s.utf8).withUnsafeBytes { h.process($0, colours: false, triggers: tap) }
            return out.map { String(decoding: $0, as: UTF8.self) } ?? s
        }
        t.now += 500 * ms
        #expect(runTap(line) != line)
        for _ in 0..<800 { _ = runTap(line) }
        #expect(runTap(line) == line)
    }
}
