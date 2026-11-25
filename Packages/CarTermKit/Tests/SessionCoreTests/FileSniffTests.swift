import Foundation
import Testing
@testable import SessionCore

@Suite struct FileSniffTests {
    @Test func textStaysText() {
        #expect(!FileSniff.isBinary(Data()))
        #expect(!FileSniff.isBinary(Data("#!/bin/sh\necho hi\n".utf8)))
        #expect(!FileSniff.isBinary(Data("中文 UTF-8 文本\n".utf8)))
        // GBK "中文" is not UTF-8 but has no NUL: still text, for the editor.
        #expect(!FileSniff.isBinary(Data([0xD6, 0xD0, 0xCE, 0xC4, 0x0A])))
        // BZh / GIF8-like words inside text further on do not count.
        #expect(!FileSniff.isBinary(Data("notes: BZh and %PDF- are magic\n".utf8)))
    }

    @Test func binaryFormats() {
        #expect(FileSniff.isBinary(Data("%PDF-1.7\n%âãÏÓ\n".utf8)))
        #expect(FileSniff.isBinary(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])))
        #expect(FileSniff.isBinary(Data([0xFF, 0xD8, 0xFF, 0xE0])))
        #expect(FileSniff.isBinary(Data([0x1F, 0x8B, 0x08])))
        #expect(FileSniff.isBinary(Data([0x50, 0x4B, 0x03, 0x04, 0x14])))
        #expect(FileSniff.isBinary(Data([0x7F, 0x45, 0x4C, 0x46, 0x02])))
        #expect(FileSniff.isBinary(Data("RIFF\u{1}\u{1}\u{1}\u{1}WEBPVP8 ".utf8)))
        #expect(FileSniff.isBinary(Data([0x00, 0x00, 0x00, 0x20] + Array("ftypisom".utf8))))
        #expect(FileSniff.isBinary(Data("text then a NUL\0".utf8)))
    }
}
