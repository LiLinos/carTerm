import AppKit
import SessionCore
import SSHControl

// Started by ssh to ask for a password (technical-design.md §5.4): answer and be gone.
if let status = Askpass.answerIfAsked() { exit(status) }

// `CarTerm --mcp`: an MCP server on stdio for agents started in carTerm's tabs, which is the
// service's (technical-design.md §24.2): this process becomes that one.
if CommandLine.arguments.dropFirst().contains("--mcp") {
    let p = KeptPrograms.serviceProgram
    var words: [UnsafeMutablePointer<CChar>?] = [strdup(p), strdup("mcp"), nil]
    execv(p, &words)
    FileHandle.standardError.write(Data("CarTerm --mcp: \(p): \(String(cString: strerror(errno)))\n".utf8))
    exit(1)
}

// Started by macOS at login, for devices that connect while carTerm is closed (§23.8).
if CommandLine.arguments.dropFirst().contains("--at-login") {
    WebAtLogin.start()
    exit(0)
}

// The service asks while carTerm is closed (§23.8).
if CommandLine.arguments.dropFirst().contains("--for-page") {
    Task { exit(await PageHelper.run()) }
    dispatchMain()
}

// Into the service, when it is built (§23.12).
if CommandLine.arguments.dropFirst().contains("--service-kit") {
    print(MainActor.assumeIsolated { ServiceKit.json() })
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    #if DEBUG
    // A test has no icon in the Dock. macOS 27 would keep it there, as running in the background,
    // for as long as anything goes on in the terminal that it was started from.
    let shows = !UserDefaults.standard.bool(forKey: "selfTestNoActivate")
    #else
    let shows = true
    #endif
    app.setActivationPolicy(shows ? .regular : .accessory)
    app.run()
}
