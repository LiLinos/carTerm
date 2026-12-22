// S5: a windowless app that updates itself with Sparkle: checks in the background,
// quits once the update is ready to install on quit, and logs every step. With Interactive
// in Info.plist it shows a window instead, reads the Desktop folder (a privacy permission)
// and installs when asked (manual.sh).
import AppKit
import Sparkle

let info = Bundle.main.infoDictionary!
let logPath = info["SpikeLog"] as! String
func note(_ s: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) v\(info["CFBundleVersion"]!) \(s)\n"
    if let h = FileHandle(forWritingAtPath: logPath) {
        h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile()
    } else { try? line.write(toFile: logPath, atomically: false, encoding: .utf8) }
}

let interactive = info["Interactive"] != nil
/// Next to the log: run the interactive app unattended, without asking for a permission.
let unattended = FileManager.default.fileExists(atPath: logPath + ".auto")

final class Panel: NSObject {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 220), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let text = NSTextField(wrappingLabelWithString: "")
    let button = NSButton(title: "安装更新并重新打开", target: nil, action: nil)
    var lines: [String] = []
    var install: (() -> Void)?
    override init() {
        super.init()
        window.title = "\(info["CFBundleName"]!) — 版本 \(info["CFBundleVersion"]!)"
        window.isReleasedWhenClosed = false
        text.frame = NSRect(x: 20, y: 60, width: 420, height: 140)
        button.frame = NSRect(x: 260, y: 16, width: 180, height: 32)
        button.isEnabled = false; button.target = self; button.action = #selector(go)
        window.contentView!.addSubview(text); window.contentView!.addSubview(button)
        window.center(); window.orderFront(nil)
    }
    func say(_ s: String) { note(s); lines.append(s); text.stringValue = lines.joined(separator: "\n") }
    @objc func go() { say("正在安装…"); install?() }
    func readDesktop() {
        if unattended { return say("桌面：跳过") }
        say("正在读取“桌面”文件夹…")
        let start = Date()
        DispatchQueue.global().async {
            let r = Result { try FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/Desktop").count }
            let t = String(format: "%.1f 秒", Date().timeIntervalSince(start))
            DispatchQueue.main.async {
                switch r {
                case .success: self.say("桌面：可以读取（\(t)）")
                case .failure(let e): self.say("桌面：不能读取（\(t)）\(e.localizedDescription)")
                }
            }
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate, SPUUpdaterDelegate {
    var controller: SPUStandardUpdaterController!
    var panel: Panel?
    func applicationDidFinishLaunching(_ n: Notification) {
        note("launched pid \(getpid()) at \(Bundle.main.bundlePath)")
        if interactive { panel = Panel(); panel!.readDesktop() }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if !self.controller.updater.sessionInProgress { self.controller.updater.checkForUpdatesInBackground() }
        }
        if interactive && !unattended { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 40) { note("timeout"); NSApp.terminate(nil) }
    }
    func updater(_ u: SPUUpdater, didFindValidUpdate item: SUAppcastItem) { note("found \(item.versionString)") }
    func updaterDidNotFindUpdate(_ u: SPUUpdater, error: Error) {
        if let panel { panel.say("已是最新版本。") } else { note("no update") }
        if !interactive || unattended { NSApp.terminate(nil) }
    }
    func updater(_ u: SPUUpdater, didDownloadUpdate item: SUAppcastItem) { note("downloaded") }
    func updater(_ u: SPUUpdater, didExtractUpdate item: SUAppcastItem) { note("extracted") }
    func updater(_ u: SPUUpdater, didAbortWithError error: Error) {
        let e = error as NSError
        let inner = e.userInfo[NSUnderlyingErrorKey].map { " <- \($0)" } ?? ""
        note("abort \(e.code): \(e.localizedDescription)\(inner)")
        if e.code != 1001 { panel?.say("更新失败：\(e.localizedDescription)") }
        if e.code != 1001 && !interactive { NSApp.terminate(nil) }
    }
    func updater(_ u: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock: @escaping () -> Void) -> Bool {
        if let panel {
            panel.say("版本 \(item.versionString) 已下载，可以安装。")
            panel.install = immediateInstallationBlock; panel.button.isEnabled = true
            if unattended { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { panel.go() } }
            return true
        }
        note("ready to install \(item.versionString) on quit; quitting")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.terminate(nil) }
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { interactive }
    func applicationWillTerminate(_ n: Notification) { note("quit") }
}

let app = NSApplication.shared
app.setActivationPolicy(interactive ? .regular : .prohibited)
let delegate = Delegate()
app.delegate = delegate
app.run()
