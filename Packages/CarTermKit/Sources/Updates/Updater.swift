import Foundation
import Sparkle

/// Updates through Sparkle (technical-design.md §9.9): checks once a day, downloads in the
/// background and installs when the app quits; it never restarts the app by itself, which
/// would end the user's sessions.
@MainActor
public final class Updater {
    private let controller: SPUStandardUpdaterController

    /// nil without a feed address in Info.plist. Only the builds the release workflow makes
    /// have one: a build of one's own is signed by someone else and stays as it is.
    public init?() {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty else { return nil }
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    }

    public func start() { controller.startUpdater() }

    /// "检查更新…": says so when there is nothing new; offers a downloaded update at once.
    public func check() { controller.checkForUpdates(nil) }

    /// One switch for checking and downloading; Sparkle keeps it in the user defaults.
    public var isAutomatic: Bool {
        get { controller.updater.automaticallyChecksForUpdates && controller.updater.automaticallyDownloadsUpdates }
        set {
            controller.updater.automaticallyChecksForUpdates = newValue
            controller.updater.automaticallyDownloadsUpdates = newValue
        }
    }
}
