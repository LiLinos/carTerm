import AppKit

/// Other apps and the Finder bring something (technical-design.md §13 与系统配合): an ssh://
/// link, a folder dropped on the Dock icon or opened with carTerm, or picked in the Finder's
/// menu ▸ 服务. And the help menu, which leads out.
extension AppDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        // They come before the windows of this launch are there.
        guard hasStarted else { fromOutside += urls; return }
        take(urls)
    }

    func take(_ urls: [URL]) {
        for folder in Self.folders(urls) { windowInFront { $0.openLocal(in: folder) } }
        // One question at a time, whatever a page sends.
        if let link = urls.first(where: { $0.scheme?.lowercased() == "ssh" }) {
            windowInFront { w in Links.connect(link.absoluteString, in: w.window) }
        }
    }

    /// Each once, a file's own folder for a file; no more than a handful of tabs.
    private static func folders(_ urls: [URL]) -> [String] {
        var out: [String] = []
        for u in urls where u.isFileURL {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDirectory) else { continue }
            let path = isDirectory.boolValue ? u.path : u.deletingLastPathComponent().path
            if !out.contains(path) { out.append(path) }
        }
        return Array(out.prefix(8))
    }

    /// The Finder's 服务 ▸ 在 carTerm 中打开 (NSServices in project.yml names this method).
    @objc func openInCarTerm(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return }
        application(NSApp, open: urls)
    }

    // MARK: ssh:// links

    private static let sshLink = URL(string: "ssh://host")!
    static var opensSSHLinks: Bool {
        NSWorkspace.shared.urlForApplication(toOpen: sshLink).flatMap { Bundle(url: $0)?.bundleIdentifier } == Bundle.main.bundleIdentifier
    }

    /// Off gives them back to Terminal, as macOS comes.
    static func openSSHLinks(_ on: Bool) async throws {
        let ws = NSWorkspace.shared
        guard let app = on ? Bundle.main.bundleURL : ws.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        try await ws.setDefaultApplication(at: app, toOpenURLsWithScheme: "ssh")
    }

    // MARK: 帮助

    private static let home = "https://github.com/LiLinos/carTerm"
    private func show(_ page: String) { if let u = URL(string: Self.home + page) { Links.hand(over: u) } }

    @objc func showGuide(_ sender: Any?) { show("/blob/master/docs/guide" + (AppLanguage.running.hasPrefix("zh") ? ".zh-CN" : "") + ".md") }
    @objc func showReleases(_ sender: Any?) { show("/releases") }
    @objc func reportProblem(_ sender: Any?) { show("/issues") }
    @objc func showShortcuts(_ sender: Any?) {
        showPreferences(sender)
        preferences?.showShortcuts()
    }
}
