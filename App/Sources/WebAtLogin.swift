import Foundation
import ServiceManagement
import SessionCore
import TerminalEngine

/// The page can be reached from login on, before carTerm is opened (technical-design.md §23.8):
/// macOS runs carTerm's program once, which starts the service and is gone.
enum WebAtLogin {
    private static var agent: SMAppService { .agent(plistName: "dev.carterm.CarTerm.web.plist") }

    private static var isReal: Bool {
        #if DEBUG
        // Never by itself from a build that is not installed: macOS would tell the author each time.
        return UserDefaults.standard.bool(forKey: "selfTestAtLogin")
        #else
        return !DemoMode.isOn
        #endif
    }

    /// macOS says once that something was added; the user may switch it off there.
    static func set(_ on: Bool) {
        guard isReal else { return }
        do {
            switch (on, agent.status) {
            case (true, .notRegistered), (true, .notFound): try agent.register()
            case (false, .enabled), (false, .requiresApproval): try agent.unregister()
            default: return
            }
            appLog.info("at login: \(on ? "registered" : "unregistered", privacy: .public), status \(agent.status.rawValue)")
        } catch { appLog.error("at login: \(error.localizedDescription, privacy: .public)") }
    }

    /// Registered as it should be, but switched off in System Settings, or not to be had.
    static var isRefused: Bool { isReal && agent.status != .enabled }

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
