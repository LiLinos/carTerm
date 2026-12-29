import Foundation
import SSHControl
import Testing
@testable import SessionCore

/// tmux control mode (technical-design.md §15). Transcripts are from tmux 3.3a (S4).
@Suite struct TmuxProtocolTests {
    func parse(_ chunks: [String]) -> [TmuxEvent] {
        var p = TmuxLineParser()
        return chunks.flatMap { p.feed(Data($0.utf8)) }
    }

    @Test func attachGreeting() {
        let e = parse(["%begin 1795762614 307 0\n%end 1795762614 307 0\n%window-add @0\n%sessions-changed\n%session-changed $0 spike\n"])
        #expect(e == [.block(ok: true, own: false, lines: []), .windowsChanged, .other("%sessions-changed"),
                      .sessionChanged(id: 0, name: "spike")])
    }

    @Test func repliesKeepTheirLinesAndSayWhoAsked() {
        let e = parse(["%begin 1 313 1\n@0 100x30\n@1 90x25\n%end 1 313 1\n%begin 2 314 1\ncan't find pane: %99\n%error 2 314 1\n"])
        #expect(e == [.block(ok: true, own: true, lines: ["@0 100x30", "@1 90x25"]),
                      .block(ok: false, own: true, lines: ["can't find pane: %99"])])
    }

    @Test func linesInsideAReplyAreNotNotifications() {
        // A captured screen may show protocol-looking text; only the matching %end closes it.
        let e = parse(["%begin 5 400 1\n%output %0 hello\n%end 5 399 1\n%layout-change @0 x\n%end 5 400 1\n%pause %3\n"])
        #expect(e == [.block(ok: true, own: true, lines: ["%output %0 hello", "%end 5 399 1", "%layout-change @0 x"]),
                      .paused(pane: 3)])
    }

    @Test func outputIsUnescapedAndMayArriveInPieces() {
        // The three bytes of 中 arrive in two reads; so does the next line's "%output".
        var p = TmuxLineParser()
        var e = p.feed(Data("%output %12 a\\033[1mb\\134c\\015\\012".utf8))
        e += p.feed(Data([0xE4, 0xB8]))
        e += p.feed(Data([0xAD, 0x0A] + Array("%out".utf8)))
        e += p.feed(Data("put %0 \\\n".utf8))
        #expect(e == [.output(pane: 12, Data("a\u{1B}[1mb\\c\r\n中".utf8)), .output(pane: 0, Data("\\".utf8))])
    }

    @Test func extendedOutputSkipsItsAge() {
        let e = parse(["%extended-output %7 1234 : x : y\\012\n"])
        #expect(e == [.output(pane: 7, Data("x : y\n".utf8))])
    }

    @Test func notifications() {
        let e = parse(["""
        %layout-change @0 aa55,70x20,0,0{35x20,0,0,0,34x20,36,0,2} aa55,70x20,0,0{35x20,0,0,0,34x20,36,0,2} *
        %window-renamed @1 my window
        %window-pane-changed @0 %2
        %session-window-changed $0 @1
        %unlinked-window-close @1
        %subscription-changed s4 $0 @0 1 %0 : /tmp sleep
        %session-renamed work
        %exit detached
        %exit

        """])
        #expect(e == [.layoutChanged(window: 0, layout: "aa55,70x20,0,0{35x20,0,0,0,34x20,36,0,2}",
                                     visible: "aa55,70x20,0,0{35x20,0,0,0,34x20,36,0,2}"),
                      .windowRenamed(window: 1, name: "my window"), .activePaneChanged(window: 0, pane: 2),
                      .activeWindowChanged(window: 1), .windowsChanged,
                      .subscription(name: "s4", pane: 0, value: "/tmp sleep"), .sessionRenamed(name: "work"),
                      .exit(reason: "detached"), .exit(reason: nil)])
    }

    @Test func aZoomedPane() {
        let e = parse(["%layout-change @0 8205,80x24,0,0{40x24,0,0,0,39x24,41,0,1} b25e,80x24,0,0,1 *Z\n"])      // tmux 3.8a
        #expect(e == [.layoutChanged(window: 0, layout: "8205,80x24,0,0{40x24,0,0,0,39x24,41,0,1}", visible: "b25e,80x24,0,0,1")])
        #expect(TmuxLayout.parse("b25e,80x24,0,0,1") == .pane(id: 1, .init(x: 0, y: 0, width: 80, height: 24)))
    }

    @Test func carriageReturnsFromAPtyAreDropped() {
        #expect(parse(["%pause %1\r\n"]) == [.paused(pane: 1)])
    }

    @Test func sendKeysWritesHexInChunks() {
        #expect(TmuxCommand.sendKeys(pane: 3, Data("中\r".utf8)) == ["send-keys -t %3 -H e4 b8 ad 0d"])
        let many = TmuxCommand.sendKeys(pane: 0, Data(repeating: 0x61, count: 1100), chunk: 512)
        #expect(many.count == 3)
        #expect(many[0].split(separator: " ").count == 4 + 512)
        #expect(many[2].split(separator: " ").count == 4 + 76)
        #expect(TmuxCommand.sendKeys(pane: 0, Data()).isEmpty)
    }

    @Test func quotingAndNames() {
        #expect(TmuxCommand.quote("it's #{x}") == "'it'\\''s #{x}'")
        #expect(TmuxCommand.isValidSessionName("main-2_dev"))
        #expect(TmuxCommand.isValidSessionName("工作"))
        #expect(!TmuxCommand.isValidSessionName("a b"))
        #expect(!TmuxCommand.isValidSessionName("a;rm"))
        #expect(!TmuxCommand.isValidSessionName(""))
    }

    @Test func listings() {
        #expect(TmuxWindowInfo.parse("@3\t1\t%7\tb69e,90x25,0,0,1\tb69e,90x25,0,0,1\t\tvim notes") ==
                TmuxWindowInfo(id: 3, active: true, pane: 7, layout: "b69e,90x25,0,0,1", visible: "b69e,90x25,0,0,1", name: "vim notes"))
        // A zoomed pane; a tmux without that variable; a name with a tab in it.
        let zoomed = TmuxWindowInfo.parse("@0\t1\t%2\taa55,70x20,0,0{35x20,0,0,0,34x20,36,0,2}\tb25f,70x20,0,0,2\t训练 A\ta\tb")
        #expect(zoomed?.given == "训练 A" && zoomed?.name == "a\tb")
        #expect(zoomed?.visible == "b25f,70x20,0,0,2" && zoomed?.name == "a\tb")
        #expect(TmuxWindowInfo.parse("@3\t1\t%7\tb69e,90x25,0,0,1\t\t\tsh")?.visible == "b69e,90x25,0,0,1")
        #expect(TmuxWindowInfo.rename(3, "it's -n") == ["rename-window -t @3 -- 'it'\\''s -n'", "set-option -w -t @3 @carterm-name 'it'\\''s -n'"])
        #expect(TmuxWindowInfo.rename(0, "#1 #(id)").first == "rename-window -t @0 -- '##1 ##(id)'")
        #expect(TmuxWindowInfo.parse("garbage") == nil)
        let s = TmuxSessionInfo.parseList("spike\t1\t1\t1795763361\nmain\t3\t0\t1795000000\nbad line\n")
        #expect(s.map(\.name) == ["spike", "main"])
        #expect(s[1].windows == 3 && s[1].attached == 0)
    }
}

@Suite struct TmuxLayoutTests {
    @Test func aSinglePane() {
        #expect(TmuxLayout.parse("a87d,100x30,0,0,0") == .pane(id: 0, .init(x: 0, y: 0, width: 100, height: 30)))
    }

    @Test func nestedSplits() throws {
        let l = try #require(TmuxLayout.parse("ee87,70x20,0,0{20x20,0,0[20x10,0,0,0,20x9,0,11,3],49x20,21,0,2}"))
        guard case .row(let r, let c) = l else { Issue.record("not a row"); return }
        #expect(r == .init(x: 0, y: 0, width: 70, height: 20))
        #expect(c.count == 2)
        #expect(l.panes.map(\.id) == [0, 3, 2])
        #expect(l.panes[1].frame == .init(x: 0, y: 11, width: 20, height: 9))
        #expect(l.panes[2].frame == .init(x: 21, y: 0, width: 49, height: 20))
    }

    @Test func checksumsMatchTmux() {
        // Layouts tmux 3.3a printed itself.
        for s in ["a87d,100x30,0,0,0", "aa55,70x20,0,0{35x20,0,0,0,34x20,36,0,2}", "7405,70x20,0,0{20x20,0,0,0,49x20,21,0,2}",
                  "ee87,70x20,0,0{20x20,0,0[20x10,0,0,0,20x9,0,11,3],49x20,21,0,2}", "be5e,70x20,0,0[70x10,0,0,0,70x9,0,11,3]"] {
            #expect(TmuxLayout.parse(s)?.string == s)
        }
        #expect(TmuxLayout.checksum("70x20,0,0{40x20,0,0,0,29x20,41,0,2}") == "7de5")
    }

    @Test func malformedLayoutsAreRefused() {
        for s in ["", "a87d", "a87d,100x30,0,0", "a87d,100x30,0,0{", "a87d,100x30,0,0{50x30,0,0,1", "a87d,100x30,0,0,0junk"] {
            #expect(TmuxLayout.parse(s) == nil, "\(s)")
        }
    }
}

@Suite struct TmuxQueryFilterTests {
    func run(_ policy: TmuxQueryFilter.Policy, _ chunks: [String]) -> (String, Int) {
        var f = TmuxQueryFilter(policy: policy)
        var out = Data()
        for c in chunks { out.append(f.filter(Data(c.utf8))) }
        return (String(decoding: out, as: UTF8.self), f.dropped)
    }
    let e = "\u{1B}"

    @Test func tmux33AnswersTheseItself() {
        let (out, n) = run(.tmux33, ["a\(e)[cb\(e)[>cc\(e)[5nd\(e)[6ne\(e)[>qf\(e)[>0qg\(e)[18th\(e)[0ci"])
        #expect(out == "abcdefghi")
        #expect(n == 8)
    }

    @Test func theTerminalAnswersWhatTmux33DoesNot() {
        let s = "\(e)[?2026$p\(e)[?u\(e)]11;?\(e)\\\(e)]10;?\u{07}\(e)[=c\(e)[14t\(e)P+q524742\(e)\\\(e)P$qm\(e)\\\(e)[?4m\(e)[?996n"
        let (out, n) = run(.tmux33, [s])
        #expect(out == s)
        #expect(n == 0)
    }

    @Test func unknownVersionsAnswerNothing() {
        let s = "x\(e)[?2026$p\(e)[?u\(e)]11;?\(e)\\\(e)]4;1;?\u{07}\(e)[=c\(e)[14t\(e)P+q524742\(e)\\\(e)P$qm\(e)\\\(e)[?4m\(e)[c\(e)]52;c;?\u{07}y"
        let (out, n) = run(.everything, [s])
        #expect(out == "xy")
        #expect(n == 11)
        #expect(TmuxQueryFilter.Policy.forVersion("3.3a") == .tmux33)
        #expect(TmuxQueryFilter.Policy.forVersion("3.5") == .everything)
        #expect(TmuxQueryFilter.Policy.forVersion("next-3.6") == .everything)
        #expect(TmuxQueryFilter.Policy.forVersion("3.8") == .tmux38)
        #expect(TmuxQueryFilter.Policy.forVersion("next-3.9") == .tmux38)
        #expect(TmuxQueryFilter.Policy.forVersion("4.0") == .tmux38)
        #expect(TmuxQueryFilter.Policy.forVersion("master") == .everything)
    }

    @Test func tmux38AnswersMoreAndTheTerminalTheRest() {
        // Answered by tmux 3.8 itself: taken out.
        let (gone, n) = run(.tmux38, ["\(e)[c\(e)[>c\(e)[5n\(e)[6n\(e)[>q\(e)[?2026$p\(e)[?2004$p\(e)]10;?\(e)\\\(e)]11;?\u{07}\(e)[?996n\(e)P$qm\(e)\\\(e)[18t\(e)[14t"])
        #expect(gone == "")
        #expect(n == 13)
        // Not answered by it: left for the terminal.
        let s = "\(e)[=c\(e)[?u\(e)]4;1;?\(e)\\\(e)]12;?\u{07}\(e)P+q524742\(e)\\\(e)]52;c;?\u{07}\(e)[?4m\(e)[?6n"
        let (kept, m) = run(.tmux38, [s])
        #expect(kept == s)
        #expect(m == 0)
    }

    @Test func versions() {
        #expect(TmuxVersion("3.3a") == TmuxVersion(major: 3, minor: 3))
        #expect(TmuxVersion("next-3.9") == TmuxVersion(major: 3, minor: 9))
        #expect(TmuxVersion("3.10") == TmuxVersion(major: 3, minor: 10))
        #expect(TmuxVersion("3.10")! > TmuxVersion("3.8")!)
        #expect(TmuxVersion("master") == nil)
        #expect(TmuxVersion("") == nil)
    }

    @Test func colourReports() {
        #expect(TmuxCommand.reportColor(pane: 3, osc: 11, red: 1, green: 0.5, blue: 0)
                == "refresh-client -r \"%3:\\033]11;rgb:ffff/8000/0000\\033\\\\\"")
    }

    @Test func ordinarySequencesPassUntouched() {
        let s = "\(e)[1;31mred\(e)[0m\(e)[2 q\(e)[!p\(e)[?25l\(e)[?2026h\(e)]0;title\u{07}\(e)]11;#000000\(e)\\\(e)]52;c;aGk=\u{07}"
            + "\(e)[>1u\(e)[<u\(e)[>4;2m\(e)[8;30;100t\(e)[22;0t\(e)7\(e)8\(e)=\(e)(B\(e)[10;5H中文"
        let (out, n) = run(.everything, [s])
        #expect(out == s)
        #expect(n == 0)
    }

    @Test func markedPromptsAreNotToBeClearedOnResize() {
        let (out, n) = run(.tmux33, ["\(e)]133;A\u{07}$ \(e)]133;B\u{07}", "\(e)]133;A;aid=7", "\(e)\\x\(e)]133;A;redraw=1\u{07}\(e)]133;D;0\u{07}\(e)]133;N\u{07}"])
        #expect(out == "\(e)]133;A;redraw=0\u{07}$ \(e)]133;B\u{07}\(e)]133;A;aid=7;redraw=0\(e)\\x\(e)]133;A;redraw=1\u{07}\(e)]133;D;0\u{07}\(e)]133;N;redraw=0\u{07}")
        #expect(n == 0)
    }

    @Test func aQueryInsideATmuxPassthroughIsNotAQuery() {
        // Claude Code wraps queries for the outer terminal this way; it stays one opaque string.
        let s = "\(e)Ptmux;\(e)\(e)]11;?\u{07}\(e)\(e)[c\(e)\\after\(e)[c"
        let (out, n) = run(.everything, [s])
        #expect(out == "\(e)Ptmux;\(e)\(e)]11;?\u{07}\(e)\(e)[c\(e)\\after")
        #expect(n == 1)
    }

    @Test func sequencesSplitAcrossChunksAreDecidedWhenComplete() {
        let (out, n) = run(.tmux33, ["a\(e)", "[", "6", "nb\(e)[1", ";31mc\(e)]11", ";?", "\(e)", "\\d\(e)[>", "c"])
        #expect(out == "ab\(e)[1;31mc\(e)]11;?\(e)\\d")
        #expect(n == 2)
    }

    @Test func brokenSequencesAreLetThrough() {
        let (out, _) = run(.everything, ["\(e)[12\n\(e)\(e)[c\(e)]11;?\(e)x\(e)[5"])
        // CSI cut by a newline; ESC ESC; an OSC query abandoned for another escape.
        #expect(out == "\(e)[12\n\(e)\(e)]11;?\(e)x")
        let long = "\(e)]1337;File=" + String(repeating: "A", count: 600) + "\u{07}\(e)[c!"
        #expect(run(.everything, [long]).0 == "\(e)]1337;File=" + String(repeating: "A", count: 600) + "\u{07}!")
    }
}

@Suite struct TmuxRestoreTests {
    @Test func whatTheProgramSaidLast() {
        #expect(TmuxRestore.report("blocked permission claude-code run: make test?")
            == "\u{1B}]7501;state=blocked:kind=permission:app=claude-code:msg=\(Data("run: make test?".utf8).base64EncodedString())\u{1B}\\")
        #expect(TmuxRestore.report("working  codex ") == "\u{1B}]7501;state=working:app=codex\u{1B}\\")
        // Before 3.9, or nothing said.
        for l in ["   ", "", "work;ing  x "] { #expect(TmuxRestore.report(l) == "") }
    }

    let e = "\u{1B}"

    @Test func stateParses() throws {
        // S4 §2.7: alternate screen, mouse 1000 + 1006, DECCKM, keypad, hidden cursor, region 3–8, insert.
        let s = try #require(TmuxPaneState.parse("7 0 1 0 22 0 1 1 1 1 0 1 0 0 1 0 2 7 80 23 40"))
        #expect(s.cursorX == 7 && s.cursorY == 0 && s.alternate && s.savedY == 22)
        #expect(!s.cursorVisible && s.insert && s.applicationCursorKeys && s.applicationKeypad && s.wrap && !s.origin)
        #expect(s.mouseStandard && s.mouseSGR && !s.mouseButton && !s.mouseAll)
        #expect(s.scrollTop == 2 && s.scrollBottom == 7 && s.width == 80 && s.height == 23 && s.historySize == 40)
        #expect(TmuxPaneState.parse("1 2 3") == nil)
        #expect(TmuxPaneState.format.hasPrefix("#{cursor_x} #{cursor_y} #{alternate_on}"))
    }

    @Test func aShellPrompt() {
        var s = TmuxPaneState()
        s.width = 20; s.height = 3; s.historySize = 2; s.cursorX = 2; s.cursorY = 1
        let b = TmuxRestore.bytes(state: s, history: ["one", "\(e)[31mtwo"], screen: ["three", "$ ", ""], saved: [])
        #expect(String(decoding: b, as: UTF8.self) ==
                "\(e)cone\(e)[0m\r\n\(e)[31mtwo\(e)[0m\r\nthree\r\n$ \r\n\(e)[0m\(e)[2;3H")
    }

    @Test func noHistoryMeansTheHistoryAnswerIsIgnored() {
        var s = TmuxPaneState()
        s.width = 20; s.height = 2; s.historySize = 0
        // tmux 3.3a answers the history capture with the first screen row when there is none.
        let b = TmuxRestore.bytes(state: s, history: ["$ "], screen: ["$ ", "", "extra"], saved: [])
        #expect(String(decoding: b, as: UTF8.self) == "\(e)c$ \r\n\(e)[0m\(e)[1;1H")
    }

    @Test func aFullScreenProgram() {
        var s = TmuxPaneState.parse("7 0 1 0 2 0 1 1 1 1 0 1 0 0 1 0 1 2 20 3 1")!
        s.height = 3
        let b = TmuxRestore.bytes(state: s, history: ["old"], screen: ["top", "", "bottom"], saved: ["a", "b", "$ vim"])
        #expect(String(decoding: b, as: UTF8.self) ==
                "\(e)cold\(e)[0m\r\na\r\nb\r\n$ vim\(e)[0m\(e)[3;1H\(e)[?1049h\(e)[1;1Htop\(e)[3;1Hbottom\(e)[0m"
                + "\(e)[2;3r\(e)[?1h\(e)=\(e)[4h\(e)[?1000h\(e)[?1006h\(e)[1;8H\(e)[?25l")
    }

    @Test func commandsAskForOneMoment() {
        let c = TmuxRestore.commands(pane: 4, history: 2000)
        #expect(c.count == 5)
        #expect(c[1] == "capture-pane -p -e -q -J -t %4 -S -2000 -E -1")
        #expect(c[3] == "capture-pane -p -e -q -a -t %4 -S 0")
    }
}

@Suite struct TmuxChannelTests {
    /// A stand-in for `tmux -C`: greets, answers each `;`-separated command with a block that
    /// echoes it (`fail…` gets an error and ends its line), writes pane output after `say`, and
    /// leaves on an empty line.
    static let server = #"""
    printf '%%begin 1 1 0\n%%end 1 1 0\n%%session-changed $0 fake\n'
    n=10
    while IFS= read -r line; do
      [ -z "$line" ] && { printf '%%exit\n'; exit 0; }
      rest="$line"
      while :; do
        case "$rest" in *" ; "*) part="${rest%% ; *}"; rest="${rest#* ; }"; more=1;; *) part="$rest"; more=0;; esac
        n=$((n+1))
        printf '%%begin 1 %s 1\n' "$n"
        case "$part" in fail*) printf 'no such thing\n%%error 1 %s 1\n' "$n"; break;; esac
        printf 'echo %s\n%%end 1 %s 1\n' "$part" "$n"
        [ "$part" = say ] && printf '%%output %%5 hi\\015\\012\n'
        [ $more = 0 ] && break
      done
    done
    """#

    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ s: String) { lock.withLock { items.append(s) } }
        var all: [String] { lock.withLock { items } }
    }

    @Test func answersArriveInOrderWithOutputBetween() async throws {
        let log = Log()
        let p = TmuxProcess(Invocation("/bin/sh", ["-c", Self.server]))
        let c = p.channel!
        c.onOutput = { pane, data in log.add("output %\(pane) \(String(decoding: data, as: UTF8.self).debugDescription)") }
        c.onEvent = { e in
            switch e {
            case .block(let ok, false, let lines): log.add("greeting \(ok) \(lines)")
            case .sessionChanged(_, let name): log.add("session \(name)")
            case .exit: log.add("exit")
            default: log.add("event \(e)")
            }
        }
        let status: Int32 = try await withCheckedThrowingContinuation { cont in
            p.onClosed = { status, _ in cont.resume(returning: status) }
            do { try p.start() } catch { cont.resume(throwing: error); return }
            c.send("one") { r in log.add("one: \(r.ok) \(r.lines)") }
            c.send("keys")                                           // unanswered commands keep the order
            c.send(list: ["a", "b"]) { r in log.add("list: \(r.map(\.lines))") }
            c.send(list: ["c", "fail here", "d"]) { r in log.add("failing list: \(r.map(\.ok)) \(r.last?.lines ?? [])") }
            c.send("say") { r in
                log.add("say: \(r.lines)")
                c.detach()
            }
        }
        #expect(status == 0)
        #expect(log.all == ["greeting true []", "session fake", "one: true [\"echo one\"]", "list: [[\"echo a\"], [\"echo b\"]]",
                            "failing list: [true, false] [\"no such thing\"]", "say: [\"echo say\"]",
                            "output %5 \"hi\\r\\n\"", "exit"])
    }

    @Test func aChannelThatCannotStartReportsWhy() async throws {
        let p = TmuxProcess(Invocation("/bin/sh", ["-c", "echo 'tmux: command not found' >&2; exit 127"]))
        let log = Log()
        let (status, err): (Int32, String) = try await withCheckedThrowingContinuation { cont in
            p.onClosed = { status, err in cont.resume(returning: (status, err)) }
            do { try p.start() } catch { cont.resume(throwing: error); return }
            p.channel.send("list-windows") { r in log.add("reply \(r.ok)") }
        }
        #expect(status == 127)
        #expect(err == "tmux: command not found")
        try await Task.sleep(for: .milliseconds(50))
        #expect(log.all == ["reply false"])
    }

    @Test func launchCommands() {
        let find = "command -v tmux >/dev/null 2>&1 || PATH=$PATH:/opt/homebrew/bin:/usr/local/bin:/opt/local/bin; "
        let shell = #"; exec /bin/sh -c 'exec "${SHELL:-/bin/sh}" -l'"#
        #expect(TmuxLaunch.command(session: "main") == "/bin/sh -c '\(find)exec tmux -u -CC new-session -A -s main'" + shell)
        #expect(TmuxLaunch.command(session: "main", socket: "carterm-test", binary: "/opt/tmux")
                == "/bin/sh -c '\(find)exec /opt/tmux -L carterm-test -u -CC new-session -A -s main'" + shell)
        // As carTerm wrote it up to 0.7.11.
        let older = #"tmux -u -CC new-session -A -s 'main'"# + shell
        #expect(TmuxLaunch.returnsToShell(older) && TmuxLaunch.entersControlMode(older))
        // As saved before 0.7.7.
        #expect(TmuxLaunch.returnsToShell(#"tmux -u -CC new-session -A -s 'main'; exec "${SHELL:-/bin/sh}" -l"#))
        // carTerm's own command goes on to a shell and still attaches again when run again.
        #expect(TmuxLaunch.returnsToShell(TmuxLaunch.command(session: "main")))
        #expect(TmuxLaunch.entersControlMode(TmuxLaunch.command(session: "main")))
        #expect(TmuxLaunch.returnsToShell("/bin/zsh -l -c " + SSHCommandLine.shellQuote(TmuxLaunch.command(session: "main"))))
        #expect(!TmuxLaunch.returnsToShell("tmux -CC new -A -s main"))
        #expect(!TmuxLaunch.returnsToShell(nil))
        #expect(TmuxLaunch.entersControlMode("tmux -u -CC new-session -A -s 'main'"))
        #expect(TmuxLaunch.entersControlMode("/usr/local/bin/tmux -CC attach"))
        #expect(!TmuxLaunch.entersControlMode("tmux new -A -s main"))
        #expect(!TmuxLaunch.entersControlMode("vim -CC"))
        #expect(!TmuxLaunch.entersControlMode(nil))
        #expect(TmuxLaunch.listCommand() == SSHCommandLine.shCommand(
            find + "tmux -u list-sessions -F '\(TmuxSessionInfo.format)' 2>/dev/null; true"))
        let local = TmuxLaunch.invocation(nil, controlPath: "/x", command: "exec tmux", localShell: "/bin/zsh")
        #expect(local == Invocation("/bin/zsh", ["-l", "-c", "exec tmux"]))
    }
}

@Suite struct TmuxGatewayTests {
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ s: String) { lock.withLock { items.append(s) } }
        var all: [String] { lock.withLock { items } }
    }

    /// Feeds chunks; returns what the terminal got and what happened on the control side.
    func run(_ chunks: [String]) -> (terminal: String, log: [String]) {
        let log = Log()
        let g = TmuxGateway { d in log.add("write \(String(decoding: d, as: UTF8.self).debugDescription)") }
        g.onStart = { c in
            log.add("start")
            c.onOutput = { pane, d in log.add("output %\(pane) \(String(decoding: d, as: UTF8.self))") }
            c.onEvent = { e in log.add("event \(e)") }
            c.send("list-windows") { r in log.add("reply \(r.ok) \(r.lines)") }
        }
        g.onEnd = { _ in log.add("end") }
        var term = Data()
        for c in chunks {
            let d = Data(c.utf8)
            let t = d.withUnsafeBytes { g.tap($0) }
            term.append(t ?? d)
        }
        return (String(decoding: term, as: UTF8.self), log.all)
    }
    let e = "\u{1B}"

    @Test func ordinaryOutputIsNotCopied() {
        let g = TmuxGateway { _ in }
        for s in ["plain text\r\n", "\u{1B}[1mbold\u{1B}[0m \u{1B}Ptmux;x\u{1B}\\ \u{1B}P+q\u{1B}\\", ""] {
            #expect(Data(s.utf8).withUnsafeBytes { g.tap($0) } == nil)
        }
    }

    @Test func controlModeGoesToTheChannelAndBack() {
        let r = run(["$ tmux -CC\r\n\(e)P1000p%begin 1 2 0\r\n%end 1 2 0\r\n%output %0 hi\r\n%begin 1 3 1\r\n@0\r\n%end 1 3 1\r\n%exit\r\n\(e)\\[detached]\r\n$ "])
        #expect(r.terminal == "$ tmux -CC\r\n[detached]\r\n$ ")
        #expect(r.log == ["start", "write \"list-windows\\n\"", "event block(ok: true, own: false, lines: [])", "output %0 hi",
                          "reply true [\"@0\"]", "event exit(reason: nil)", "end"])
    }

    @Test func markersSplitAcrossChunks() {
        let r = run(["a\(e)", "P10", "00", "p%output %1 x\r\n%exit\r\n\(e)", "\\b"])
        #expect(r.terminal == "ab")
        #expect(r.log.contains("output %1 x"))
        #expect(r.log.last == "end")
    }

    @Test func aCapturedScreenKeepsItsEscapeSequences() {
        // capture-pane -e answers with raw ESC; `ESC \` (an OSC's end) may be in there too.
        // Cut everywhere an ESC could be mistaken for the end.
        let answer = "\(e)[1m\(e)[32muser@host\(e)[0m:\(e)]8;;http://x\(e)\\link\(e)]8;;\(e)\\$ "
        let stream = "\(e)P1000p%begin 1 2 0\r\n%end 1 2 0\r\n%begin 1 3 1\r\n\(answer)\r\n%end 1 3 1\r\n%exit\r\n\(e)\\shell$ "
        for cut in 1..<stream.utf8.count {
            let bytes = Array(stream.utf8)
            let r = run([String(decoding: bytes[..<cut], as: UTF8.self), String(decoding: bytes[cut...], as: UTF8.self)])
            #expect(r.terminal == "shell$ ", "cut at \(cut)")
            #expect(r.log.contains("reply true [\(answer.debugDescription)]"), "cut at \(cut)")
            #expect(r.log.last == "end", "cut at \(cut)")
        }
    }

    @Test func aLookalikeIsLeftToTheTerminal() {
        let r = run(["a\(e)", "P10", "01p", "b\(e)P1000", "qc\(e)"])
        #expect(r.terminal == "a\(e)P1001pb\(e)P1000qc")      // the last ESC is still held
        #expect(r.log.isEmpty)
    }

    @Test func aDeadTerminalEndsTheStream() {
        let log = Log()
        let g = TmuxGateway { _ in }
        g.onStart = { c in c.send("list-windows") { r in log.add("reply \(r.ok)") } }
        g.onEnd = { _ in log.add("end") }
        _ = Data("\(e)P1000p%begin 1 2 0\r\n".utf8).withUnsafeBytes { g.tap($0) }
        g.close()
        g.close()
        #expect(log.all == ["reply false", "end"])
    }

    @Test func aPaneShowsNothingUntilRebuiltAndDropsWhatACaptureCovers() {
        let log = Log()
        let s = TmuxPaneStream(policy: .tmux33) { d in log.add(String(decoding: d, as: UTF8.self)) }
        s.output(Data("early".utf8))
        s.restore(Data("[screen]".utf8))
        s.output(Data("a\(e)[cb".utf8))
        s.gate()
        s.output(Data("during capture".utf8))
        s.restore(Data("[again]".utf8))
        s.output(Data("after".utf8))
        #expect(log.all == ["[screen]", "ab", "[again]", "after"])
        let router = TmuxPaneRouter()
        router.set(s, for: 4)
        router.output(pane: 4, Data("x".utf8))
        router.output(pane: 5, Data("nobody shows this".utf8))
        #expect(log.all.last == "x")
    }
}

@Suite struct TmuxLayoutGeometryTests {
    /// 8 x 16 pt cells, 10 x 6 pt of chrome per pane, 1 pt lines.
    let m = TmuxPaneMetrics(cellWidth: 8, cellHeight: 16, chromeWidth: 10, chromeHeight: 6, divider: 1)
    typealias F = TmuxLayout.Frame

    @Test func aSinglePaneFillsWhenTheLeftoverIsUnderACell() throws {
        let l = try #require(TmuxLayout.parse("a87d,100x30,0,0,0"))
        let lSize = l.size(m)
        #expect(lSize.width == 810 && lSize.height == 486)
        // 5 pt to spare each way: taken. A whole cell or more: left empty.
        #expect(l.place(width: 815, height: 491, m).panes[0] == F(x: 0, y: 0, width: 815, height: 491))
        #expect(l.place(width: 830, height: 520, m).panes[0] == F(x: 0, y: 0, width: 810, height: 486))
        // 7.5 pt would be within a point of another column: not taken.
        #expect(l.place(width: 817.5, height: 486, m).panes[0]?.width == 810)
    }

    @Test func theWindowThatFits() throws {
        let one = try #require(TmuxLayout.parse("a87d,100x30,0,0,0"))
        let a = one.windowSize(fittingWidth: 815, height: 491, m)
        #expect(a.cols == 100 && a.rows == 30)
        let b = one.windowSize(fittingWidth: 809, height: 485, m)
        #expect(b.cols == 99 && b.rows == 29)
        // Two panes side by side: two chromes and a 1 pt line in place of tmux's border cell.
        let two = try #require(TmuxLayout.parse("aa55,70x20,0,0{35x20,0,0,0,34x20,36,0,2}"))
        let twoSize = two.size(m)
        #expect(twoSize.width == 573 && twoSize.height == 326)       // 35 and 34 columns, two chromes, a line
        let fit = two.windowSize(fittingWidth: 815, height: 491, m)
        #expect(fit.cols == 100 && fit.rows == 30)       // (815 - 20 - 1 + 8) / 8 = 100.25
        // And what fits really fits: lay out a window of that size.
        let w = TmuxLayout.row(.init(x: 0, y: 0, width: 100, height: 30),
                               [.pane(id: 0, .init(x: 0, y: 0, width: 50, height: 30)), .pane(id: 2, .init(x: 51, y: 0, width: 49, height: 30))])
        #expect(w.size(m).width <= 815 && w.size(m).height <= 491)
    }

    @Test func nestedSplitsArePlacedByTheirCells() throws {
        let l = try #require(TmuxLayout.parse("ee87,70x20,0,0{20x20,0,0[20x10,0,0,0,20x9,0,11,3],49x20,21,0,2}"))
        // Left column: 20 cols; its panes 10 and 9 rows with a line between. Right: 49 cols.
        let size = l.size(m)
        #expect(size.width == 573)
        #expect(size.height == 326)                  // the taller side: one pane of 20 rows
        let p = l.place(width: size.width, height: size.height, m)
        #expect(p.panes[0] == F(x: 0, y: 0, width: 170, height: 166))
        // 9 rows need 150 pt; the column is 9 pt shorter than the pane beside it (a line and a
        // second chrome instead of tmux's border row), and the bottom pane takes that.
        #expect(p.panes[3] == F(x: 0, y: 167, width: 170, height: 159))
        #expect(p.panes[2] == F(x: 171, y: 0, width: 402, height: 326))
        #expect(p.dividers.count == 2)
        #expect(p.dividers.contains(.init(frame: F(x: 0, y: 166, width: 170, height: 1), vertical: false, pane: 0)))
        // The line beside the left column belongs to a pane on that column's right edge.
        #expect(p.dividers.contains { $0.vertical && $0.frame == F(x: 170, y: 0, width: 1, height: 326) && [0, 3].contains($0.pane) })
    }

    @Test func neighbours() throws {
        let l = try #require(TmuxLayout.parse("ee87,70x20,0,0{20x20,0,0[20x10,0,0,0,20x9,0,11,3],49x20,21,0,2}"))
        #expect(l.neighbour(of: 0, .right) == 2)
        #expect(l.neighbour(of: 0, .down) == 3)
        #expect(l.neighbour(of: 3, .up) == 0)
        #expect(l.neighbour(of: 3, .right) == 2)
        #expect(l.neighbour(of: 2, .left) == 0)      // shares 10 rows with %0, 9 with %3
        #expect(l.neighbour(of: 2, .right) == nil)
        #expect(l.neighbour(of: 0, .up) == nil)
        #expect(l.neighbour(of: 9, .left) == nil)
    }
}
