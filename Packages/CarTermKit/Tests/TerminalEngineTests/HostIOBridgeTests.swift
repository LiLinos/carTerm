import Foundation
import Testing
@testable import TerminalEngine

/// The bridge between the pty reader, libghostty's IO thread and the main thread
/// (technical-design.md §4.7).
@Suite struct HostIOBridgeTests {
    /// libghostty's IO thread calls back (resize, input) while holding the terminal lock,
    /// which the reader's write into the terminal waits for. The callbacks must not wait for
    /// the write: they did, and the app froze when a panel was dragged while Claude Code ran.
    @Test func callbacksDoNotWaitForAWriteInProgress() throws {
        let bridge = HostIOBridge()
        let dummy = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
        defer { dummy.deallocate() }
        bridge.attach(surface: dummy)
        let terminal = NSLock()          // libghostty's terminal state lock
        let writing = DispatchSemaphore(value: 0)
        let wrote = DispatchSemaphore(value: 0)
        terminal.lock()                  // the IO thread holds it (processing a resize)
        Thread {
            let bytes: [UInt8] = [0x41]
            bytes.withUnsafeBytes { b in
                bridge.output(b) { _, _ in
                    writing.signal()
                    terminal.lock()      // write_buffer waits for the terminal lock
                    terminal.unlock()
                }
            }
            wrote.signal()
        }.start()
        #expect(writing.wait(timeout: .now() + 5) == .success)
        // Now, still holding the terminal lock, the IO thread calls back.
        let calledBack = DispatchSemaphore(value: 0)
        Thread {
            bridge.resized(cols: 100, rows: 30, pxWidth: 800, pxHeight: 600)
            _ = bridge.foregroundPID
            [UInt8(0x0D)].withUnsafeBytes { bridge.received($0) }
            calledBack.signal()
        }.start()
        let ok = calledBack.wait(timeout: .now() + 2) == .success
        terminal.unlock()                // let everything finish either way
        #expect(ok, "a callback waited for the write in progress: deadlock")
        #expect(wrote.wait(timeout: .now() + 5) == .success)
        if !ok { _ = calledBack.wait(timeout: .now() + 5) }
        #expect(bridge.size.cols == 100)
    }
}
