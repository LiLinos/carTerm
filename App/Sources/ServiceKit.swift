import AppKit
import SessionCore
import SSHControl
import TerminalEngine
import WebRemote

/// `CarTerm --service-kit`: how carTerm looks and what it runs on servers, for a service that no
/// Mac tells (technical-design.md §23.12). `make service-kit` puts it into Service/src/kit.json;
/// a release is not made with an old one.
@MainActor
enum ServiceKit {
    private struct Theme: Encodable {
        var id, name: String, dark: Bool, colors: WebColors, look: WebAway.Look
        /// What the sign of a machine is painted with, by its name (`HostMark`) and by its tag.
        var marks: [String], tags: [String: String]
    }
    private struct Kit: Encodable {
        var themes: [Theme]
        /// The one that goes with the device, by day and by night.
        var automatic = ["id": TerminalTheme.automaticID, "light": TerminalTheme.carTermLight.id, "dark": TerminalTheme.carTermDark.id]
        var rules: WebAway.Rules
        /// Run on other machines. In a tab's terminal there: what is in front, and where; what was
        /// there before its screen (`PastPlace`); its tmux client ended.
        var probe = SSHCommandLine.shCommand(there(.place)), past = TabPast.script(find: there(.front(then: "front"))), leave = SSHCommandLine.shCommand(there(.leaveTmux))
        /// The server of files where a login has none, tmux with a session (`SESSION`), and a key
        /// put there (`$1`, `$2`).
        var sftp = SSHCommandLine.sftpServerCommand
        var tmux = TmuxLaunch.plain(TmuxLaunch.command(session: "SESSION")), key = SSHCommandLine.shCommand(KeyLogin.installScript)
        /// Answer the page about a repository, and about ports (§22.12).
        var git = GitPage.script, ports = RemoteListeners.script
    }

    nonisolated private static func there(_ p: DirectoryProbe.Purpose) -> String { DirectoryProbe.script(marker: WebAway.sample, tty: WebAway.sampleTTY, purpose: p) }

    static func json() -> String {
        let themes = TerminalTheme.builtIn.map { t in
            var out: Theme?
            // Some colours are the system's, and those differ by day and by night.
            NSAppearance(named: t.isDark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
                let p = Palette(theme: t), l = TerminalEngine.shared.look(t)
                out = Theme(id: t.id, name: t.id.hasPrefix("carterm") ? "" : t.name, dark: t.isDark, colors: WebColors(p, t), look: .init(foreground: l.foreground, background: l.background, dark: l.dark, name: l.name),
                            marks: HostMark.colors(p).map(\.webHex), tags: Dictionary(uniqueKeysWithValues: HostColor.allCases.map { ($0.rawValue, $0.nsColor.webHex) }))
            }
            return out!
        }
        let r = OutputHighlighter.rules, e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let k = Kit(themes: themes, rules: .init(on: true, full: true, pattern: r.pattern, groups: r.groups, names: r.names, entries: r.entries))
        return String(decoding: (try? e.encode(k)) ?? Data(), as: UTF8.self)
    }
}
