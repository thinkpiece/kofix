import Foundation

/// A Korean name recovered from CP949 (EUC-KR) bytes that some program read as
/// Latin-1 or Windows-1252, for example "ÇÑ±Û.txt" for "한글.txt".
struct EncodingRepair {
    let name: String
    /// False when valid Western text could produce the same bytes, such as
    /// "DECLARAÇÃO" or "8½×11". Uncertain repairs are applied only on request.
    let isConfident: Bool
}

// Windows-1252 characters of 0x80...0x9F. Its five undefined bytes arrive as
// C1 control characters, which the Latin-1 rule below already covers.
private let windows1252Bytes: [UInt32: UInt8] = [
    0x20AC: 0x80, 0x201A: 0x82, 0x0192: 0x83, 0x201E: 0x84, 0x2026: 0x85, 0x2020: 0x86,
    0x2021: 0x87, 0x02C6: 0x88, 0x2030: 0x89, 0x0160: 0x8A, 0x2039: 0x8B, 0x0152: 0x8C,
    0x017D: 0x8E, 0x2018: 0x91, 0x2019: 0x92, 0x201C: 0x93, 0x201D: 0x94, 0x2022: 0x95,
    0x2013: 0x96, 0x2014: 0x97, 0x02DC: 0x98, 0x2122: 0x99, 0x0161: 0x9A, 0x203A: 0x9B,
    0x0153: 0x9C, 0x017E: 0x9E, 0x0178: 0x9F
]

// Two-byte CP949 codes, indexed by (lead - 0x81) * 256 + trail; 0 is invalid.
// The table follows Python's cp949 codec. Foundation's converter differs in
// 190 codes: it maps the user-defined rows 0xC9 and 0xFE to private-use code
// points, and it rejects 0xA2E6 (€) and 0xA2E7 (®).
private let cp949Table: [UInt32] = {
    let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.dosKorean.rawValue)))
    var table = [UInt32](repeating: 0, count: (0xFE - 0x81 + 1) * 256)
    for lead in 0x81...0xFE where lead != 0xC9 && lead != 0xFE {
        for trail in 0x41...0xFE {
            let bytes = Data([UInt8(lead), UInt8(trail)])
            guard let text = String(data: bytes, encoding: encoding),
                  text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first else { continue }
            table[(lead - 0x81) * 256 + trail] = scalar.value
        }
    }
    table[(0xA2 - 0x81) * 256 + 0xE6] = 0x20AC
    table[(0xA2 - 0x81) * 256 + 0xE7] = 0x00AE
    return table
}()

private enum ByteClass { case letter, symbol, softHyphen }

// The class of the Latin-1 character a byte of a common syllable was shown as.
private func byteClass(_ byte: UInt8) -> ByteClass {
    if byte == 0xAD { return .softHyphen }
    if byte == 0xD7 || byte == 0xF7 || byte < 0xC0 { return .symbol }
    return .letter
}

private func isASCIILetter(_ byte: UInt8) -> Bool {
    (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
}

func encodingRepair(for name: String) -> EncodingRepair? {
    // macOS may have stored the accented letters decomposed; compose them first.
    encodingRepair(forComposed: name.precomposedStringWithCanonicalMapping)
}

/// `composed` must already be NFC.
func encodingRepair(forComposed composed: String) -> EncodingRepair? {
    var bytes: [UInt8] = []
    var isASCII = true
    for scalar in composed.unicodeScalars {
        if scalar.value <= 0xFF {
            bytes.append(UInt8(scalar.value))
        } else if let byte = windows1252Bytes[scalar.value] {
            bytes.append(byte)
        } else {
            return nil
        }
        if scalar.value >= 0x80 { isASCII = false }
    }
    if isASCII { return nil }

    var recovered = String.UnicodeScalarView()
    var hasCommonSyllable = false
    var isConfident = false
    // Classes seen in the current run of adjacent common syllables.
    var runLength = 0
    var runHasLetter = false
    var runHasOther = false
    func closeRun() {
        // Korean bytes mix letters and symbols. A run of one class only also
        // occurs in Western names: "½×¾×" is all symbols, "ÆØÅæ" all letters.
        if runLength >= 2 && runHasLetter && runHasOther { isConfident = true }
        runLength = 0
        runHasLetter = false
        runHasOther = false
    }

    var index = 0
    while index < bytes.count {
        let lead = bytes[index]
        if lead < 0x80 {
            recovered.append(Unicode.Scalar(lead))
            closeRun()
            index += 1
            continue
        }
        guard lead >= 0x81, lead <= 0xFE, index + 1 < bytes.count else { return nil }
        let trail = bytes[index + 1]
        guard let scalar = Unicode.Scalar(cp949Table[(Int(lead) - 0x81) * 256 + Int(trail)]),
              scalar.value != 0 else { return nil }
        recovered.append(scalar)
        // KS X 1001 rows 0xB0...0xC8 hold the 2,350 common Hangul syllables.
        if (0xB0...0xC8).contains(lead) && (0xA1...0xFE).contains(trail) {
            hasCommonSyllable = true
            runLength += 1
            for byte in [lead, trail] {
                if byteClass(byte) == .letter { runHasLetter = true } else { runHasOther = true }
            }
            // A soft hyphen right after a symbol or capital is not Western text,
            // unless it sits inside a Latin word as a discretionary hyphen.
            if trail == 0xAD {
                let before = index > 0 ? bytes[index - 1] : 0
                let after = index + 2 < bytes.count ? bytes[index + 2] : 0
                if !isASCIILetter(before) && !isASCIILetter(after) { isConfident = true }
            }
        } else {
            closeRun()
        }
        index += 2
    }
    closeRun()

    // Extension syllables alone also come from names like "20°C" and "Ärzte".
    guard hasCommonSyllable else { return nil }
    return EncodingRepair(name: String(recovered).precomposedStringWithCanonicalMapping,
                          isConfident: isConfident)
}
