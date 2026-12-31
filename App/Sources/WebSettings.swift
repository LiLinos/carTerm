import AppKit
import SessionCore
import SSHControl
import TerminalEngine
import WebRemote

/// What is set on a page while this Mac has the service (technical-design.md §23.12): the same
/// questions that the service answers on a server (`Service/src/settings.rs`), here from this
/// Mac's own settings.
@MainActor
enum WebSettings {
    private static var context: AppContext { AppContext.shared }
    private static let home = DemoMode.home ?? NSHomeDirectory()
    private static let themes = [TerminalTheme.automaticID] + TerminalTheme.builtIn.map(\.id)

    static func answer(_ r: WebRequest, device: UUID) async -> WebReply? {
        // The other machine's page is asked, not this one.
        guard Hub.shared.host == nil else { return nil }
        func done(_ t: String, _ n: Int, _ why: String?) -> WebReply { .answer(t, n, why.map { ["why": .string($0)] } ?? [:]) }
        switch r {
        case .machine(let n, let name): return .answer("machine", n, await machine(name))
        case .keep(let n, let name, let was, let set): return done("keep", n, keep(name, was, set))
        case .drop(let n, let name): return done("drop", n, drop(name))
        case .settings(let n): return .answer("settings", n, settings(device))
        case .set(let n, let what, let value):
            switch what {
            case "theme":
                if value == "mac" || themes.contains(value) { WebAccess.shared.pageTheme = value == "mac" ? nil : value }
            case "part": if let d = WebAccess.shared.devices.first(where: { $0.id == UUID(uuidString: value) }) { WebAccess.shared.remove(d) }
            case "code":
                guard value != "end" else { WebAccess.shared.hideCode(); break }
                var a: [String: JSONValue] = ["digits": .string(WebAccess.shared.showCode())]
                if case .ready(let u) = WebAccess.shared.address { a["url"] = .string(u.absoluteString) }
                return .answer("set", n, a)
            case "login":
                guard let t = WebAccess.tabs.first(where: { $0.id.uuidString == value })?.target else { break }
                return done("set", n, await KeyLoginFlow.put(on: t))
            default: break
            }
            return .answer("set", n, [:])
        default: return nil
        }
    }

    // MARK: Machines

    /// The key of its settings, and where it is written; nil: there is none of that name.
    private static func known(_ name: String) -> (key: String, kind: SettingsValues.MachineKind)? {
        if context.settings.savedHosts.contains(where: { $0.name == name }) { return (name, .own) }
        if context.configAliases().contains(name) { return (name, .file) }
        return name == DemoMode.localName ? (Machines.mac, .here) : nil
    }
    /// One tagged red is changed on this Mac alone: a page could else open it for itself.
    private static func isLocked(_ name: String) -> Bool { context.target(for: name).map(AgentService.shared.isProduction) ?? false }

    private static func machine(_ name: String) async -> [String: JSONValue] {
        let k = known(name) ?? ("", .own), entry = SettingsValues(context.settings).machine(k.key, home: home)
        var a: [String: JSONValue] = ["kind": .string("\(k.kind)"), "entry": (try? JSON.object(entry).decode(JSONValue.self)) ?? [:], "themes": shown,
                                      "others": .array(context.hostAliases().filter { $0 != name && context.target(for: $0)?.isSSH == true }.map { .string($0) })]
        if k.kind == .file, let t = context.target(for: name) {
            var s = DemoMode.summary(name)
            if s == nil { s = await context.registry.effectiveConfig(for: t)?.summary }
            a["detail"] = s.map { .string($0) }
        }
        if k.kind != .here, isLocked(name) { a["locked"] = true }
        return a
    }

    private static func keep(_ name: String, _ was: String?, _ set: JSON.Object) -> String? {
        let store = context.settings, name = name.trimmingCharacters(in: .whitespaces)
        var its: (key: String, kind: SettingsValues.MachineKind) = ("", .own)
        if let was {
            guard let k = known(was) else {
                // Asked twice, when the answer to the first was lost.
                return known(name) != nil && was != name ? nil : L("没有这台机器")
            }
            its = k
            if its.kind != .here, isLocked(was) { return L("红色的机器要在 Mac 上改。") }
        }
        if was != name {
            if its.kind != .own { return L("这个名称要在 Mac 上改。") }
            if known(name) != nil { return L("已有名为“\(name)”的连接，请换一个名称。") }
        }
        do {
            let old = SettingsValues(store), key = its.kind == .here ? its.key : name
            let new = try old.changing(key, was: was == nil ? nil : its.key, its.kind, set: set, home: home, known: .init(themes: Set(themes), shortcuts: []))
            if let was, was != name, let h = new.savedHosts.first(where: { $0.name == name }) {
                // What else goes by its name goes along.
                store.saveHost(h, replacing: was)
                try? context.passwords.rename(was, to: name)
                Hub.shared.renamed(was, name)
            }
            context.adopt(new)
            if new.hostSettings[key]?.themeID != old.hostSettings[was ?? key]?.themeID { NotificationCenter.default.post(name: AppContext.profilesDidChange, object: nil) }
            WebAccess.shared.machinesChanged(name, was ?? name)
            return nil
        } catch { return error.why }
    }

    private static func drop(_ name: String) -> String? {
        guard let k = known(name), k.kind == .own else { return nil }
        if isLocked(name) { return L("红色的机器要在 Mac 上改。") }
        context.remove(name)
        WebAccess.shared.machinesChanged(name)
        return nil
    }

    // MARK: The page

    /// What a theme looks like, in four colours.
    private static func four(_ c: WebColors) -> JSONValue { .array([c.terminal.background, c.terminal.text, c.terminal.ansi[2], c.terminal.ansi[4]].map(JSONValue.string)) }
    private static let shown: JSONValue = .array(themes.map { id in
        let c = PagePaint(id).colors
        var o: [String: JSONValue] = ["id": .string(id), "colors": four(c)]
        if let l = c.light { o["light"] = four(l.colors) }
        if !id.hasPrefix("carterm") { o["name"] = .string(TerminalTheme.named(id).name) }
        return .object(o)
    })

    private static func settings(_ device: UUID) -> [String: JSONValue] {
        let web = WebAccess.shared
        let devices = web.devices.map { d -> JSONValue in
            ["id": .string(d.id.uuidString), "name": .string(d.name), "seen": .number(d.seen.timeIntervalSince1970), "me": .bool(d.id == device), "here": .bool(web.isConnected(d))]
        }
        guard case .array(let l) = shown else { return [:] }
        return ["name": .string(DemoMode.localName), "theme": .string(web.pageTheme ?? "mac"), "themes": .array([["id": "mac", "colors": four(WebColors(Palette.current, Palette.currentTheme))]] + l),
                "devices": .array(devices), "sessions": .number(Double(WebAccess.tabs.count { $0.isRunning })),
                "version": .string(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")]
    }
}
