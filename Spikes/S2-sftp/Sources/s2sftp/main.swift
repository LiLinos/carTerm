import Foundation
import SFTPCore

// s2sftp — S2 spike CLI. Joins an existing ControlMaster (never authenticates itself).
//
//   s2sftp [--host H] [--cm PATH] [--local] [--chunk N] [--window N] <command> [args]
//     info                 version, extensions, limits, realpath(.)
//     ls [path]
//     get <remote> <local>
//     put <local> <remote>
//     rm <remote>
//
// --cm defaults to ~/.carterm/cm/%C (same as the S1 terminal).
// --chunk 0 means "use limits@openssh.com max read/write length".
// --local talks to /usr/libexec/sftp-server instead of ssh.

func usage() -> Never {
    FileHandle.standardError.write(Data("usage: s2sftp [--host H] [--cm PATH] [--local] [--chunk N] [--window N] info|ls|get|put|rm ...\n".utf8))
    exit(2)
}

func value(_ s: String?) -> String {
    guard let s else { usage() }
    return s
}

func intValue(_ s: String?) -> Int {
    guard let s, let n = Int(s) else { usage() }
    return n
}

var host = "debian_NAS"
var cm = FileManager.default.homeDirectoryForCurrentUser.path + "/.carterm/cm/%C"
var local = false
var chunk = 32 * 1024
var window = 16
var positional: [String] = []

var it = CommandLine.arguments.dropFirst().makeIterator()
while let a = it.next() {
    switch a {
    case "--host": host = value(it.next())
    case "--cm": cm = value(it.next())
    case "--local": local = true
    case "--chunk": chunk = intValue(it.next())
    case "--window": window = intValue(it.next())
    default: positional.append(a)
    }
}
guard let command = positional.first else { usage() }
let args = Array(positional.dropFirst())

func log(_ s: String) { print(s); fflush(stdout) }

let t0 = Date()
let transport = local ? ProcessTransport.localServer() : ProcessTransport.ssh(host: host, controlPath: cm)
let client: SFTPClient
do {
    client = try await SFTPClient.connect(transport)
} catch {
    log("connect failed after \(String(format: "%.0f", Date().timeIntervalSince(t0) * 1000)) ms: \(error)")
    log("ssh stderr: \(transport.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))")
    exit(1)
}
log("handshake: SFTP v\(client.serverVersion) in \(String(format: "%.0f", Date().timeIntervalSince(t0) * 1000)) ms")

do {
    var opts = TransferOptions(chunk: chunk, window: window)
    if chunk == 0 {
        let l = try await client.limits()
        opts.chunk = Int(min(l?.maxReadLength ?? 32768, l?.maxWriteLength ?? 32768))
    }

    switch command {
    case "info":
        log("extensions: \(client.extensions.keys.sorted().joined(separator: ", "))")
        if let l = try await client.limits() {
            log("limits: packet=\(l.maxPacketLength) read=\(l.maxReadLength) write=\(l.maxWriteLength) handles=\(l.maxOpenHandles)")
        }
        log("realpath(.) = \(try await client.realpath("."))")

    case "ls":
        let path = args.first ?? "."
        let entries = try await client.list(path).sorted { $0.filename < $1.filename }
        for e in entries { log(e.longname) }
        log("\(entries.count) entries")

    case "get":
        guard args.count == 2 else { usage() }
        let r = try await client.download(args[0], to: URL(fileURLWithPath: args[1]), options: opts)
        log(String(format: "get %llu bytes in %.2f s = %.1f MiB/s (chunk=%d window=%d requests=%d)",
                   r.bytes, r.seconds, r.mbPerSecond, opts.chunk, opts.window, r.requests))

    case "put":
        guard args.count == 2 else { usage() }
        let r = try await client.upload(URL(fileURLWithPath: args[0]), to: args[1], options: opts)
        log(String(format: "put %llu bytes in %.2f s = %.1f MiB/s (chunk=%d window=%d requests=%d)",
                   r.bytes, r.seconds, r.mbPerSecond, opts.chunk, opts.window, r.requests))

    case "rm":
        for p in args { try await client.remove(p) }

    default:
        usage()
    }
} catch {
    log("error: \(error)")
    client.close()
    exit(1)
}
client.close()
