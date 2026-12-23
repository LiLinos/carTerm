import Foundation

extension Git {
    /// The branch checked out around a folder of this Mac, or the start of the commit when
    /// there is none; nil outside a repository. Reads two small files, runs nothing.
    public static func branch(containing directory: String) -> String? {
        var dir = URL(fileURLWithPath: directory).standardizedFileURL
        while true {
            let dot = dir.appendingPathComponent(".git")
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: dot.path, isDirectory: &isFolder) {
                var place = dot
                if !isFolder.boolValue {
                    // A worktree or submodule: `gitdir: <path>`.
                    guard let s = try? String(contentsOf: dot, encoding: .utf8), s.hasPrefix("gitdir: ") else { return nil }
                    place = URL(fileURLWithPath: s.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: dir)
                }
                guard let head = try? String(contentsOf: place.appendingPathComponent("HEAD"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
                let prefix = "ref: refs/heads/"
                return head.hasPrefix(prefix) ? String(head.dropFirst(prefix.count)) : String(head.prefix(7))
            }
            guard dir.path != "/" else { return nil }
            dir.deleteLastPathComponent()
        }
    }
}
