import Foundation
import SessionCore
import SFTPKit
import SSHControl

// Development tool: runs the app's TransferQueue over the app's mux-only SFTP channel.
//   carterm-transfer [--host H] put <local> <remoteDir>
//   carterm-transfer [--host H] get <remote> <localDir>
// Requires a live ControlMaster at the app's ControlPath (~/.carterm/cm/%C).

@MainActor
func run() async -> Int32 {
    var args = Array(CommandLine.arguments.dropFirst())
    var host = "debian_NAS"
    if args.first == "--host", args.count > 1 { host = args[1]; args.removeFirst(2) }
    guard args.count == 3, ["put", "get"].contains(args[0]), let target = try? SSHTarget(host) else {
        print("usage: carterm-transfer [--host H] put <local> <remoteDir> | get <remote> <localDir>")
        return 2
    }
    // CARTERM_CM: a different ControlPath (e.g. a second master = separate TCP connection).
    let controlPath = ProcessInfo.processInfo.environment["CARTERM_CM"]
        ?? ControlPath.pattern(inDirectory: ControlPath.directory(home: NSHomeDirectory(), uid: getuid()))
    // CARTERM_SEPARATE=1: the app's "传输使用独立连接" path (own master, window 16).
    let separate = ProcessInfo.processInfo.environment["CARTERM_SEPARATE"] == "1"
    let queue = TransferQueue {
        let args = separate ? SSHCommandLine.separateSFTPArguments(target, controlPath: controlPath)
                            : SSHCommandLine.sftpArguments(target, controlPath: controlPath)
        return try await SFTPClient.connect(ProcessTransport.ssh(arguments: args))
    }
    if separate { queue.windowOverride = 16 }
    // Experiments: CARTERM_WINDOW (requests per file), CARTERM_FILES (files in flight).
    let env = ProcessInfo.processInfo.environment
    if let w = env["CARTERM_WINDOW"].flatMap(Int.init) { queue.windowOverride = w }
    if let f = env["CARTERM_FILES"].flatMap(Int.init) { queue.maxConcurrentFiles = f }
    let job = args[0] == "put"
        ? queue.upload(URL(fileURLWithPath: args[1]), toDirectory: args[2])
        : queue.download(args[1], toDirectory: URL(fileURLWithPath: args[2]))

    func line() -> String {
        String(format: "%7.1f / %.1f MiB  %5d/%d files  %6.1f MiB/s  %@",
               Double(job.bytesDone) / 1_048_576, Double(job.totalBytes) / 1_048_576,
               job.filesDone, job.totalFiles, job.bytesPerSecond / 1_048_576, "\(job.state)")
    }
    let ticker = Task { @MainActor in
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            if !job.state.isFinished { print("  " + line()); fflush(stdout) }
        }
    }
    await job.wait()
    ticker.cancel()
    let secs = (job.finishedAt ?? Date()).timeIntervalSince(job.startedAt ?? Date())
    print(String(format: "RESULT %@ %.2fs  ", args[0], secs) + line())
    if !job.skipped.isEmpty { print("skipped: \(job.skipped)") }
    return job.state == .done ? 0 : 1
}

exit(await run())
