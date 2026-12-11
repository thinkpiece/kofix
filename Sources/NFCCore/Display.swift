import Foundation

/// Shows characters that are invisible or that a terminal would act on as
/// escapes: controls (including the C1 range a mis-encoded name is full of),
/// format characters such as the soft hyphen and bidirectional overrides,
/// line separators, private-use and unassigned code points.
public func visibleText(_ value: String) -> String {
    var result = String.UnicodeScalarView()
    for scalar in value.unicodeScalars {
        switch scalar {
        case "\n": result.append(contentsOf: "\\n".unicodeScalars)
        case "\r": result.append(contentsOf: "\\r".unicodeScalars)
        case "\t": result.append(contentsOf: "\\t".unicodeScalars)
        default:
            switch scalar.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator:
                let hex = String(scalar.value, radix: 16, uppercase: true)
                result.append(contentsOf: "\\u{\(hex)}".unicodeScalars)
            default:
                result.append(scalar)
            }
        }
    }
    return String(result)
}
