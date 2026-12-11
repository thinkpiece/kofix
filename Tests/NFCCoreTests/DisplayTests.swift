import Testing
@testable import NFCCore

@Suite struct DisplayTests {
    @Test func invisibleCharactersOfMisreadNamesBecomeVisible() {
        // 1강.mp4 read as Latin-1 holds a soft hyphen; 똠 starts with a C1 control.
        #expect(visibleText("1\u{B0}\u{AD}.mp4") == "1\u{B0}\\u{AD}.mp4")
        #expect(visibleText("\u{8C}c\u{B9}\u{E6}") == "\\u{8C}c\u{B9}\u{E6}")
    }

    @Test func terminalControlCharactersCannotPassThrough() {
        #expect(visibleText("a\n\r\tb\u{1B}[31m\u{9B}\u{7F}") == "a\\n\\r\\tb\\u{1B}[31m\\u{9B}\\u{7F}")
        #expect(visibleText("safe\u{202E}txt.exe") == "safe\\u{202E}txt.exe") // right-to-left override
        #expect(visibleText("line\u{2028}break") == "line\\u{2028}break")
    }

    @Test func ordinaryTextIsUnchanged() {
        #expect(visibleText("한글 café 20°C (1).txt") == "한글 café 20°C (1).txt")
    }
}
