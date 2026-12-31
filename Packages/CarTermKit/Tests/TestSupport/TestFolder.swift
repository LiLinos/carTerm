import Foundation

/// Where the tests of one run put their files; goes away with the run. In the user's temporary
/// folder itself they would stay for days, hundreds of megabytes a run, and Foundation knows no
/// other one.
public let testFolder: URL = {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("ct\(getpid())")
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    atexit { try? FileManager.default.removeItem(at: testFolder) }
    return d
}()
