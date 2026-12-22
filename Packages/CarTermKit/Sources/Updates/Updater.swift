import Foundation
import Sparkle

/// Updates through Sparkle (technical-design.md §9.9): checks once a day, downloads in the
/// background and installs when the app quits, or at once when asked; it never restarts the
/// app by itself.
@MainActor
public final class Updater {
    private let controller: SPUStandardUpdaterController
    private let delegate = UpdaterDelegate()

    /// nil without a feed address in Info.plist. Only the builds the release workflow makes
    /// have one: a build of one's own is signed by someone else and stays as it is.
    public init?() {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty else { return nil }
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: delegate, userDriverDelegate: nil)
    }

    public func start() { controller.startUpdater() }

    /// "检查更新…": says so when there is nothing new; offers a downloaded update at once.
    public func check() { controller.checkForUpdates(nil) }

    /// The version that is downloaded and goes in place at the next quit.
    public var waiting: String? { delegate.waiting?.version }
    public var onWaiting: ((String) -> Void)? {
        get { delegate.onWaiting }
        set { delegate.onWaiting = newValue }
    }
    /// Puts it in place now: carTerm quits and comes back.
    public func installNow() {
        guard let w = delegate.waiting else { return }
        delegate.isRelaunching = true
        w.install()
    }

    /// carTerm is quit to come back as the new version (§20: its programs go on).
    public var isRelaunching: Bool { delegate.isRelaunching }

    /// One switch for checking and downloading; Sparkle keeps it in the user defaults.
    public var isAutomatic: Bool {
        get { controller.updater.automaticallyChecksForUpdates && controller.updater.automaticallyDownloadsUpdates }
        set {
            controller.updater.automaticallyChecksForUpdates = newValue
            controller.updater.automaticallyDownloadsUpdates = newValue
        }
    }
}

@MainActor
private final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
    var isRelaunching = false
    var waiting: (version: String, install: () -> Void)?
    var onWaiting: ((String) -> Void)?

    /// "安装并重新启动" in Sparkle's window. Nothing to postpone: the quit that follows hands
    /// the programs over first.
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        isRelaunching = true
        return false
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { isRelaunching = true }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        waiting = (item.displayVersionString, immediateInstallHandler)
        onWaiting?(item.displayVersionString)
        return true
    }
}
