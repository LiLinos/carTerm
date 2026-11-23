import Testing
@testable import SessionCore

@Suite struct FileModeTests {
    @Test func keepsSpecialBitsAndDropsFileType() {
        #expect(FileMode.applying(0o644, to: 0o100755) == 0o644)
        #expect(FileMode.applying(0o755, to: 0o104700) == 0o4755)      // setuid kept
        #expect(FileMode.applying(0o777, to: 0o041777) == 0o1777)      // sticky dir
        #expect(FileMode.applying(0o7777, to: 0o100000) == 0o777)      // only rwx taken
    }

    @Test func parsesOctal() {
        #expect(FileMode.parseOctal("755") == 0o755)
        #expect(FileMode.parseOctal(" 0640 ") == 0o640)
        #expect(FileMode.parseOctal("4755") == 0o755)
        #expect(FileMode.parseOctal("78") == nil)
        #expect(FileMode.parseOctal("888") == nil)
        #expect(FileMode.parseOctal("75") == nil)
        #expect(FileMode.parseOctal("07555") == nil)
    }

    @Test func formats() {
        #expect(FileMode.octal(0o100644) == "644")
        #expect(FileMode.octal(0o7) == "007")
        #expect(FileMode.symbolic(0o755) == "rwxr-xr-x")
        #expect(FileMode.symbolic(0o640) == "rw-r-----")
    }
}
