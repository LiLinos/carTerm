import Foundation
import ServiceManagement
import SessionCore
import TerminalEngine

/// The page can be reached from login on, before carTerm is opened (technical-design.md §23.8):
/// macOS runs carTerm's program once, which starts the service and is gone. A file of carTerm's own
/// in ~/Library/LaunchAgents: `SMAppService` goes by the one record macOS keeps for a bundle
/// identifier, and refuses the installed app where that record is of another build.
enum WebAtLogin {
    private static let label = "dev.carterm.CarTerm.web"

    private static var file: URL? {
        #if DEBUG
        // Never by itself from a build that is not installed; a test names a folder of its own.
        guard let folder = UserDefaults.standard.string(forKey: "selfTestAtLogin") else { return nil }
        return URL(fileURLWithPath: folder).appendingPathComponent(label + ".plist")
        #else
        guard !DemoMode.isOn else { return nil }
        return URL(fileURLWithPath: NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist")
        #endif
    }

    /// macOS says once that something was added; the user may switch it off there.
    static func set(_ on: Bool) {
        guard let file, let program = Bundle.main.executablePath else { return }
        let old = NSDictionary(contentsOf: file)
        do {
            if on {
                let new: NSDictionary = [
                    "Label": label, "ProgramArguments": [program, "--at-login"], "RunAtLoad": true,
                    // The service it starts is to outlive it.
                    "AbandonProcessGroup": true,
                    // As an app. All that runs in the service's terminals inherits this: as
                    // "Background" it is six times slower, and nothing in there can shake it off.
                    "ProcessType": "Interactive",
                    // Whose it is, for the list in System Settings.
                    "AssociatedBundleIdentifiers": Bundle.main.bundleIdentifier ?? "dev.carterm.CarTerm",
                ]
                // Not again at every launch: macOS would take it for something new.
                if new == old { return }
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try new.write(to: file)
            } else if old != nil {
                try FileManager.default.removeItem(at: file)
            } else { return }
            appLog.info("at login: \(on ? "added" : "removed", privacy: .public)")
        } catch { appLog.error("at login: \(error.localizedDescription, privacy: .public)") }
    }

    enum Trouble { case switchedOff, notWritten }
    /// Why it will not be started at login although it is asked for: switched off in System
    /// Settings, or the file could not be written.
    static var trouble: Trouble? {
        guard let file else { return nil }
        guard FileManager.default.fileExists(atPath: file.path) else { return .notWritten }
        return SMAppService.statusForLegacyPlist(at: file) == .requiresApproval ? .switchedOff : nil
    }

    /// `CarTerm --at-login`: the service, if it is to go on without carTerm.
    static func start() {
        let path = KeptPrograms.servicePath, file = URL(fileURLWithPath: path + ".json")
        guard let d = try? Data(contentsOf: file), var all = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        // ssh's agent has another socket since the last login.
        if let agent = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"], var kit = all["kit"] as? [String: Any], var env = kit["env"] as? [String: Any] {
            env["SSH_AUTH_SOCK"] = agent
            kit["env"] = env
            all["kit"] = kit
            if let new = try? JSONSerialization.data(withJSONObject: all) {
                try? new.write(to: file, options: .atomic)
                chmod(file.path, 0o600)
            }
        }
        ProgramService(program: KeptPrograms.serviceProgram, path: path)?.startIfGone()
    }
}
