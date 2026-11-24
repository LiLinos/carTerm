import Testing
@testable import SessionCore

@Suite struct FileKindTests {
    func kind(_ name: String, dir: Bool = false, link: Bool = false, resolved: Bool = true, mode: UInt32? = 0o100644) -> FileKind {
        FileKind.classify(name: name, isDirectory: dir, isSymlink: link, linkResolved: resolved, permissions: mode)
    }

    @Test func likeLsColors() {
        #expect(kind("src", dir: true, mode: 0o040755) == .directory)
        #expect(kind("current", dir: true, link: true) == .symlink)          // a link is a link, even to a dir
        #expect(kind("gone", link: true, resolved: false) == .brokenSymlink)
        #expect(kind("deploy.sh", mode: 0o100755) == .executable)
        #expect(kind("backup.tar.gz") == .archive)
        #expect(kind("pkg.DEB") == .archive)
        #expect(kind("photo.JPG") == .image)
        #expect(kind("clip.mkv") == .video)
        #expect(kind("song.flac") == .audio)
        #expect(kind("notes.txt") == .plain)
        #expect(kind("notes.txt", mode: nil) == .plain)
        // An executable archive is still shown as an archive (dircolors checks extensions first).
        #expect(kind("tool.zip", mode: 0o100755) == .archive)
    }

    @Test func coloursComeFromTheAnsiPalette() {
        #expect(FileKind.directory.ansiIndex == 12)
        #expect(FileKind.executable.ansiIndex == 10)
        #expect(FileKind.plain.ansiIndex == nil)
    }

    @Test func hiddenNames() {
        #expect(FileKind.isHidden(".bashrc"))
        #expect(!FileKind.isHidden(".."))
        #expect(!FileKind.isHidden("a.b"))
    }
}
