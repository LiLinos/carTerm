import AppKit
import SessionCore
import TerminalEngine

/// The settings as text files in ~/.config/carterm, for a git repository and other Macs
/// (technical-design.md §16.4). While on, the app and the files follow each other; what they
/// hold and how two sides are brought together is `SettingsSync`'s.
@MainActor
final class SettingsFiles {
    static let shared = SettingsFiles()
    /// Switched on or off, or there is something new to say about the files.
    static let didChange = Notification.Name("CarTermSettingsFilesDidChange")
    static let reference = URL(string: "https://github.com/LiLinos/carTerm/blob/master/docs/settings-file.md")!

    private(set) var isOn = false
    /// What is wrong with the files, a line each.
    private(set) var problems: [String] = []
    /// Where the first of them is, when that is a line.
    private var wrongLine: (file: SettingsSync.File, line: Int)?
    private var sync: SettingsSync?
    private var watch: FileWatch?
    private var observer: NSObjectProtocol?
    private var pending: SettingsSync.Cause?

    private static let home = DemoMode.home ?? NSHomeDirectory()
    let folder = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".config/carterm", isDirectory: true)

    /// At launch, before any setting is read. A Mac where the files were put before carTerm
    /// ever ran, or was told to, uses them.
    func start() {
        #if DEBUG
        // Self-tests outside the demo share the author's defaults: they leave the files alone.
        if UserDefaults.standard.string(forKey: "selfTest") != nil, !DemoMode.isOn { return }
        #endif
        let said = AppContext.shared.settings.usesFiles
        guard said ?? SettingsSync.exist(in: folder) else { return }
        begin(said == nil ? .join : .launch, adopt: { v in
            // Nothing is running yet that would have to follow.
            let s = AppContext.shared.settings
            s.preferences = v.preferences
            s.shortcuts = v.shortcuts
            s.triggers = v.triggers
            s.profiles = v.profiles
            s.quickCommands = v.quickCommands
            s.replaceHosts(v)
        })
    }

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        if on { begin(.join) { AppContext.shared.adopt($0) } } else {
            // The files stay where they are.
            AppContext.shared.settings.usesFiles = false
            isOn = false
            sync = nil; watch = nil; problems = []
            observer.map(NotificationCenter.default.removeObserver)
            observer = nil
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// Opens settings.json, or the file with a mistake at its line, in a tab's editor.
    func edit() {
        guard let sync else { return }
        let path = folder.appendingPathComponent((wrongLine?.file ?? .settings).rawValue).path
        guard let w = NSApp.orderedWindows.lazy.compactMap({ $0.windowController as? MainWindowController }).first else {
            NSWorkspace.shared.open(sync.location(.settings)); return
        }
        w.window?.makeKeyAndOrderFront(nil)
        w.editLocal(path, line: wrongLine?.line)
    }

    private func begin(_ cause: SettingsSync.Cause, adopt: (SettingsValues) -> Void) {
        AppContext.shared.settings.usesFiles = true
        isOn = true
        sync = SettingsSync(folder: folder, home: Self.home, known: .init(
            themes: Set([TerminalTheme.automaticID] + TerminalTheme.builtIn.map(\.id)), shortcuts: Set(ShortcutCenter.shared.entries.map(\.id))))
        run(cause, adopt: adopt)
        observer = NotificationCenter.default.addObserver(forName: SettingsStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule(.here, after: 0) }
        }
    }

    /// Together with whatever else changes in the same moment. A change made here is written
    /// even when the files changed at the same time.
    private func schedule(_ cause: SettingsSync.Cause, after seconds: TimeInterval) {
        guard isOn else { return }
        let waiting = pending != nil
        if pending != .here { pending = cause }
        guard !waiting else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let cause = self.pending else { return }
                self.pending = nil
                if self.isOn { self.run(cause) { AppContext.shared.adopt($0) } }
            }
        }
    }

    private func run(_ cause: SettingsSync.Cause, adopt: (SettingsValues) -> Void) {
        let mine = SettingsValues(AppContext.shared.settings), before = problems
        guard let r = sync?.run(mine, cause) else { return }
        problems = r.problems
        wrongLine = r.place.map { ($0.file, $0.line) }
        if r.values != mine { adopt(r.values) }
        for p in problems where !before.contains(p) { appLog.error("settings files: \(p, privacy: .public)") }
        if !r.written.isEmpty { appLog.info("settings files: wrote \(r.written.map(\.rawValue).joined(separator: ", "), privacy: .public)") }
        // Where files are replaced instead of written into, they are new ones each time.
        let places = [folder] + SettingsSync.File.allCases.compactMap { sync?.location($0) }.flatMap { [$0, $0.deletingLastPathComponent()] }
        watch = FileWatch(Set(places.map(\.path))) { [weak self] in self?.schedule(.there, after: 0.2) }
        if cause == .there, problems != before || r.values != mine {
            let line = problems.first { !before.contains($0) } ?? problems.first ?? L("设置文件改了，已经生效")
            for w in NSApp.windows { (w.windowController as? MainWindowController)?.say(line, for: problems.isEmpty ? 3 : 10) }
        }
        if problems != before || r.values != mine { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }
}

/// Tells when one of some files or folders is written to, replaced or removed.
@MainActor
final class FileWatch {
    private var sources: [DispatchSourceFileSystemObject] = []

    init(_ paths: Set<String>, _ changed: @escaping @MainActor () -> Void) {
        for p in paths {
            let fd = open(p, O_EVTONLY)
            guard fd >= 0 else { continue }
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
            s.setEventHandler { MainActor.assumeIsolated(changed) }
            s.setCancelHandler { close(fd) }
            s.resume()
            sources.append(s)
        }
    }

    isolated deinit { sources.forEach { $0.cancel() } }
}
