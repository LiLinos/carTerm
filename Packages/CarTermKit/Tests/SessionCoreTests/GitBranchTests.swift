import Foundation
import Testing
@testable import SessionCore

@Suite struct GitBranchTests {
    @Test func branchAroundAFolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("branch-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        func write(_ s: String, _ path: String) throws {
            let u = root.appendingPathComponent(path)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try s.write(to: u, atomically: true, encoding: .utf8)
        }
        try write("ref: refs/heads/feature/login\n", "repo/.git/HEAD")
        try write("", "repo/src/deep/a")
        #expect(Git.branch(containing: root.path + "/repo") == "feature/login")
        #expect(Git.branch(containing: root.path + "/repo/src/deep") == "feature/login")
        #expect(Git.branch(containing: root.path) == nil)
        // A worktree, on no branch.
        try write("gitdir: ../repo/.git/worktrees/w\n", "w/.git")
        try write("0123456789abcdef\n", "repo/.git/worktrees/w/HEAD")
        #expect(Git.branch(containing: root.path + "/w") == "0123456")
        #expect(Git.branch(containing: "/") == nil)
    }
}
