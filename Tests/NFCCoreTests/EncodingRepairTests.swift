import Foundation
import Testing
@testable import NFCCore

// Expected values come from Python's cp949 codec, written as escapes so that
// no editor or filesystem can renormalize them.
@Suite struct EncodingRepairTests {
    private enum Want {
        case confident(String)
        case uncertain(String)
        case none
    }

    private func describe(_ name: String, confident: Bool) -> String {
        let scalars = name.unicodeScalars.map { String($0.value, radix: 16, uppercase: true) }
        return (confident ? "confident " : "uncertain ") + scalars.joined(separator: " ")
    }

    private func expectRepair(_ source: String, _ want: Want, sourceLocation: SourceLocation = #_sourceLocation) {
        let got = encodingRepair(for: source).map { describe($0.name, confident: $0.isConfident) } ?? "none"
        let wanted: String
        switch want {
        case .confident(let name): wanted = describe(name, confident: true)
        case .uncertain(let name): wanted = describe(name, confident: false)
        case .none: wanted = "none"
        }
        #expect(got == wanted, sourceLocation: sourceLocation)
    }

    @Test func restoresCP949NamesReadAsLatin1() {
        // 한글 문서.txt
        expectRepair("\u{C7}\u{D1}\u{B1}\u{DB} \u{B9}\u{AE}\u{BC}\u{AD}.txt", .confident("\u{D55C}\u{AE00} \u{BB38}\u{C11C}.txt"))
        // 보고서(최종).hwp
        expectRepair("\u{BA}\u{B8}\u{B0}\u{ED}\u{BC}\u{AD}(\u{C3}\u{D6}\u{C1}\u{BE}).hwp", .confident("\u{BCF4}\u{ACE0}\u{C11C}(\u{CD5C}\u{C885}).hwp"))
        // 회의록 2024년 3월.docx
        expectRepair("\u{C8}\u{B8}\u{C0}\u{C7}\u{B7}\u{CF} 2024\u{B3}\u{E2} 3\u{BF}\u{F9}.docx", .confident("\u{D68C}\u{C758}\u{B85D} 2024\u{B144} 3\u{C6D4}.docx"))
        // 카타.txt: its CP949 bytes are also valid UTF-8, and it is still repaired.
        expectRepair("\u{C4}\u{AB}\u{C5}\u{B8}.txt", .confident("\u{CE74}\u{D0C0}.txt"))
        // 韓國語 자료.pdf and 사진①.jpg: hanja and KS symbols beside Hangul.
        expectRepair("\u{F9}\u{DB}\u{CF}\u{D0}\u{E5}\u{DE} \u{C0}\u{DA}\u{B7}\u{E1}.pdf", .confident("\u{97D3}\u{570B}\u{8A9E} \u{C790}\u{B8CC}.pdf"))
        expectRepair("\u{BB}\u{E7}\u{C1}\u{F8}\u{A8}\u{E7}.jpg", .confident("\u{C0AC}\u{C9C4}\u{2460}.jpg"))
    }

    @Test func restoresCP949NamesReadAsWindows1252() {
        // 똠방각하.avi: lead byte 0x8C is U+008C in Latin-1 and U+0152 in Windows-1252.
        expectRepair("\u{8C}c\u{B9}\u{E6}\u{B0}\u{A2}\u{C7}\u{CF}.avi", .confident("\u{B620}\u{BC29}\u{AC01}\u{D558}.avi"))
        expectRepair("\u{152}c\u{B9}\u{E6}\u{B0}\u{A2}\u{C7}\u{CF}.avi", .confident("\u{B620}\u{BC29}\u{AC01}\u{D558}.avi"))
    }

    @Test func restoresNamesThatMixWindows1252AndC1Controls() {
        // 똠갂방각.txt: 0x81 is undefined in Windows-1252 and arrives as U+0081.
        expectRepair("\u{152}c\u{81}A\u{B9}\u{E6}\u{B0}\u{A2}.txt", .confident("\u{B620}\u{AC02}\u{BC29}\u{AC01}.txt"))
    }

    @Test func restoresNamesThatMacOSStoredDecomposed() {
        // NFD of the Latin-1 reading of 회의록.txt (E + grave, A + grave, ...).
        expectRepair("E\u{300}\u{B8}A\u{300}C\u{327}\u{B7}I\u{308}.txt", .confident("\u{D68C}\u{C758}\u{B85D}.txt"))
    }

    @Test func acceptsTheTwoCodesFoundationRejects() {
        // 가격 100€.txt (0xA2E6) and 등록상표®.txt (0xA2E7).
        expectRepair("\u{B0}\u{A1}\u{B0}\u{DD} 100\u{A2}\u{E6}.txt", .confident("\u{AC00}\u{ACA9} 100\u{20AC}.txt"))
        expectRepair("\u{B5}\u{EE}\u{B7}\u{CF}\u{BB}\u{F3}\u{C7}\u{A5}\u{A2}\u{E7}.txt", .confident("\u{B4F1}\u{B85D}\u{C0C1}\u{D45C}\u{AE}.txt"))
    }

    @Test func rejectsUserDefinedCodesThatFoundationAccepts() {
        // 0xC9A1 and 0xFEA1 followed by 한글 (0xC7D1 0xB1DB): Python's cp949 rejects both.
        expectRepair("\u{C9}\u{A1}\u{C7}\u{D1}\u{B1}\u{DB}", .none)
        expectRepair("\u{FE}\u{A1}\u{C7}\u{D1}\u{B1}\u{DB}", .none)
    }

    @Test func rejectsTruncatedOrInvalidByteSequences() {
        expectRepair("\u{C7}\u{D1}\u{B1}\u{DB}\u{C7}", .none)      // lead byte at the end
        expectRepair("\u{C7}\u{D1}\u{B1}\u{DB}\u{FF}", .none)      // 0xFF is never valid
        expectRepair("\u{C7}\u{D1}\u{B1}\u{DB}\u{C7}.txt", .none)  // lead byte before ASCII punctuation
    }

    @Test func resultIsNFC() {
        // 樂원 음악.txt: CP949 0xD1E2 is the compatibility ideograph U+F914; NFC gives U+6A02.
        expectRepair("\u{D1}\u{E2}\u{BF}\u{F8} \u{C0}\u{BD}\u{BE}\u{C7}.txt", .confident("\u{6A02}\u{C6D0} \u{C74C}\u{C545}.txt"))
        // 10Å 측정.txt: CP949 0xA1CA is U+212B; NFC gives U+00C5.
        expectRepair("10\u{A1}\u{CA} \u{C3}\u{F8}\u{C1}\u{A4}.txt", .confident("10\u{C5} \u{CE21}\u{C815}.txt"))
    }

    @Test func isolatedSyllablesAreUncertain() {
        expectRepair("3\u{BF}\u{F9} 5\u{C0}\u{CF}.xlsx", .uncertain("3\u{C6D4} 5\u{C77C}.xlsx"))    // 3월 5일.xlsx
        expectRepair("\u{C0}\u{CC} \u{C3}\u{A5}.pdf", .uncertain("\u{C774} \u{CC45}.pdf"))          // 이 책.pdf
    }

    @Test func syllableShownWithSoftHyphenIsConfidentAlone() {
        // 1강.mp4 and 12화.mp4: trail byte 0xAD is a soft hyphen in Latin-1.
        expectRepair("1\u{B0}\u{AD}.mp4", .confident("1\u{AC15}.mp4"))
        expectRepair("12\u{C8}\u{AD}.mp4", .confident("12\u{D654}.mp4"))
    }

    @Test func softHyphenInsideALatinWordIsNotEvidence() {
        // SÄ<soft hyphen>GEN UND BOHREN.pdf: a discretionary hyphen in a German word.
        expectRepair("S\u{C4}\u{AD}GEN UND BOHREN.pdf", .uncertain("S\u{CE78}GEN UND BOHREN.pdf"))
        // A강.mp4 has the same shape, so it is uncertain as well.
        expectRepair("A\u{B0}\u{AD}.mp4", .uncertain("A\u{AC15}.mp4"))
        // 보고서v2.hwp is still confident through its mixed run of syllables.
        expectRepair("\u{BA}\u{B8}\u{B0}\u{ED}\u{BC}\u{AD}v2.hwp", .confident("\u{BCF4}\u{ACE0}\u{C11C}v2.hwp"))
    }

    @Test func adjacentSyllablesOfOneCharacterClassAreUncertain() {
        // 의학.pdf is all accented letters; 내가.txt is all symbols.
        expectRepair("\u{C0}\u{C7}\u{C7}\u{D0}.pdf", .uncertain("\u{C758}\u{D559}.pdf"))
        expectRepair("\u{B3}\u{BB}\u{B0}\u{A1}.txt", .uncertain("\u{B0B4}\u{AC00}.txt"))
        // Spacer 1½×¾×6 in.step, ½×¼µm.tif, ÆØÅæøå-font.svg
        expectRepair("Spacer 1\u{BD}\u{D7}\u{BE}\u{D7}6 in.step", .uncertain("Spacer 1\u{C313}\u{C561}6 in.step"))
        expectRepair("\u{BD}\u{D7}\u{BC}\u{B5}m.tif", .uncertain("\u{C313}\u{C127}m.tif"))
        expectRepair("\u{C6}\u{D8}\u{C5}\u{E6}\u{F8}\u{E5}-font.svg", .uncertain("\u{D33D}\u{D1A4}\u{888D}-font.svg"))
    }

    @Test func westernNamesWithOneAdjacentPairAreUncertain() {
        // DECLARAÇÃO.pdf, 8½×11 in.pdf, 10¹² Hz.csv, Áætlun 2026.pdf
        expectRepair("DECLARA\u{C7}\u{C3}O.pdf", .uncertain("DECLARA\u{D50C}O.pdf"))
        expectRepair("DECLARA\u{C7}\u{C3}O DE INSCRI\u{C7}\u{C3}O.pdf", .uncertain("DECLARA\u{D50C}O DE INSCRI\u{D50C}O.pdf"))
        expectRepair("8\u{BD}\u{D7}11 in.pdf", .uncertain("8\u{C313}11 in.pdf"))
        expectRepair("10\u{B9}\u{B2} Hz.csv", .uncertain("10\u{BB3E} Hz.csv"))
        expectRepair("\u{C1}\u{E6}tlun 2026.pdf", .uncertain("\u{C958}tlun 2026.pdf"))
    }

    @Test func leavesOrdinaryWesternNamesAlone() {
        // Each of these decodes to a Hangul syllable of the UHC extension only.
        expectRepair("20\u{B0}C.txt", .none)        // 20°C.txt
        expectRepair("\u{C4}rzte.mp3", .none)       // Ärzte.mp3
        expectRepair("\u{C5}rhus.jpg", .none)       // Århus.jpg
        expectRepair("A\u{308}rzte.mp3", .none)     // Ärzte.mp3 stored decomposed
        // These are not valid CP949 at all.
        expectRepair("caf\u{E9}.txt", .none)        // café.txt
        expectRepair("na\u{EF}ve.txt", .none)       // naïve.txt
        expectRepair("\u{A9}2024 notes.txt", .none) // ©2024 notes.txt
        expectRepair("\u{C6}\u{D8}\u{C5}.txt", .none) // ÆØÅ.txt
    }

    @Test func leavesNamesWithOnlyExtensionSyllablesAlone() {
        expectRepair("\u{94}\u{EE}.jpg", .none)   // 뷁.jpg read as Latin-1
        expectRepair("\u{201D}\u{EE}.jpg", .none) // 뷁.jpg read as Windows-1252
    }

    @Test func leavesASCIIAndRealKoreanNamesAlone() {
        expectRepair("report-2024.txt", .none)
        expectRepair("\u{D55C}\u{AE00}.txt", .none)                        // 한글.txt
        expectRepair("\u{1112}\u{1161}\u{11AB}\u{1100}\u{1173}\u{11AF}.txt", .none) // 한글.txt as decomposed jamo
        expectRepair("\u{C7}\u{D1}\u{B1}\u{DB}\u{D55C}.txt", .none)        // mojibake beside real Hangul
        expectRepair("\u{C7}\u{D1}\u{B1}\u{DB}\u{1F600}.txt", .none)       // an emoji has no byte
    }
}
