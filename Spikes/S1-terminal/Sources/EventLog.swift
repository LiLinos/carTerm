import Foundation

/// Spike-only event log: one line per event on stderr and, when launched with
/// `-log <path>`, appended to that file (LaunchServices launches have no useful stderr).
enum EventLog {
    nonisolated(unsafe) private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withTime, .withColonSeparatorInTime, .withFractionalSeconds]
        return f
    }()

    nonisolated(unsafe) private static let file: FileHandle? = {
        guard let path = UserDefaults.standard.string(forKey: "log") else { return nil }
        FileManager.default.createFile(atPath: path, contents: nil)
        return FileHandle(forWritingAtPath: path)
    }()

    static func log(_ tag: String, _ message: String = "") {
        let line = "[\(formatter.string(from: Date()))] \(tag) \(message)\n"
        let data = Data(line.utf8)
        FileHandle.standardError.write(data)
        file?.write(data)
    }
}
