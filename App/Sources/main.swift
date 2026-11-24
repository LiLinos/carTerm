import AppKit
import SessionCore

// `CarTerm --mcp`: an MCP server on stdio for agents started in carTerm's local tabs
// (technical-design.md §14.1). No window, no libghostty; it talks to the running app.
if CommandLine.arguments.dropFirst().contains("--mcp") {
    let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    MCPStdio.run(version: v)
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
