import Foundation
import Testing
@testable import SessionCore
import SSHControl

/// Runs the command the way sshd does (`$SHELL -c COMMAND`), with SHELL a script that
/// records where it started.
@Suite struct ShellStartTests {
    func run(_ command: String, shellScript: String) throws -> (pwd: String, err: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("carterm-shellstart-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fake = root.appendingPathComponent("fake-shell")
        try ("#!/bin/sh\n" + shellScript).write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let out = root.appendingPathComponent("pwd")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        p.environment = ["SHELL": fake.path, "OUT": out.path, "PATH": "/usr/bin:/bin"]
        let err = Pipe()
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return ((try? String(contentsOf: out, encoding: .utf8)) ?? "", e)
    }

    @Test func startsTheLoginShellInTheDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("it's a dir \(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = try run(ShellStart.command(in: dir.path, container: false), shellScript: "pwd -P > \"$OUT\"; echo \"$1\" >> \"$OUT\"")
        let real = realpath(dir.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? dir.path
        #expect(r.pwd == real + "\n-l\n")
    }

    @Test func aMissingDirectoryStillStartsTheShell() throws {
        let r = try run(ShellStart.command(in: "/no/such/dir", container: false), shellScript: "pwd > \"$OUT\"")
        #expect(!r.pwd.isEmpty)
        #expect(r.err.contains("carTerm: 无法进入 /no/such/dir"))
    }

    @Test func containerUsesItsShellPick() {
        let c = ShellStart.command(in: "/workspaces/x", container: true)
        #expect(c.hasPrefix("cd -- '/workspaces/x' || "))
        #expect(c.hasSuffix(Docker.shellScript))
    }
}
