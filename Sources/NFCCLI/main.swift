import Darwin
import Foundation
import NFCCore

let help = """
Usage: kofix [--dry-run] [--shallow] [--nfc-only | --include-uncertain] [--] PATH [PATH ...]

Fix Korean file and folder names, in place:
  - restore names whose CP949 (EUC-KR) bytes were read as Western European
    text, such as "ÇÑ±Û.txt" for "한글.txt"
  - convert names to Unicode NFC, so they also read correctly on Windows

Folders include all descendants (including hidden items) by default.
File contents are never edited. Symlink names are fixed; targets are not followed.

Options:
  -n, --dry-run        Preview changes without renaming anything
  --shallow            Rename the selected folder and its immediate children only
  --nfc-only           Convert to NFC only; do not restore mis-encoded names
  --include-uncertain  Also restore names that could be valid Western text,
                       such as one isolated syllable ("3¿ù.txt" for "3월.txt").
                       A dry run lists them on lines that start with MAYBE.
  -h, --help           Show this help
  --version            Show version
  --                   Treat all remaining arguments as paths

Examples:
  kofix --dry-run ~/Documents/Shared
  kofix ~/Documents/Shared
  kofix "/path/to/한글 문서.pdf" /path/to/another-folder

Exit codes: 0 = success, 1 = incomplete conversion / scan errors, 2 = usage error.
"""

func quoted(_ value: String) -> String {
    // Escape control and invisible characters in filenames so they cannot alter
    // terminal output, and quotes and backslashes so an escape cannot be forged.
    let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    return "\"" + visibleText(escaped) + "\""
}

func label(_ kind: RepairKind) -> String {
    switch kind {
    case .normalization: return "NFC"
    case .encoding: return "encoding"
    case .uncertainEncoding: return "encoding, uncertain"
    }
}

// Renames by kind for the summary line; uncertain repairs are counted apart.
func kinds(_ encoding: Int, _ uncertain: Int, _ normalization: Int) -> String {
    "\(encoding - uncertain) encoding, \(uncertain) uncertain encoding, \(normalization) NFC"
}

func failUsage(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n\n\(help)\n".utf8))
    exit(2)
}

var paths: [String] = []
var dryRun = false
var recursive = true
var nfcOnly = false
var includeUncertain = false
var positional = false
for argument in CommandLine.arguments.dropFirst() {
    if positional { paths.append(argument); continue }
    switch argument {
    case "--": positional = true
    case "-n", "--dry-run": dryRun = true
    case "--shallow": recursive = false
    case "--nfc-only": nfcOnly = true
    case "--include-uncertain": includeUncertain = true
    case "-h", "--help": print(help); exit(0)
    case "--version": print("kofix 2.0.0"); exit(0)
    default:
        if argument.hasPrefix("-") { failUsage("Unknown option: \(quoted(argument))") }
        paths.append(argument)
    }
}
if nfcOnly && includeUncertain { failUsage("Use either --nfc-only or --include-uncertain, not both.") }
if paths.isEmpty { failUsage("Provide at least one file or folder path.") }
let level: EncodingRepairLevel = nfcOnly ? .off : (includeUncertain ? .all : .confident)

let converter = Converter()
let plan = converter.scan(paths: paths, recursive: recursive, encodingRepair: level)
for issue in plan.issues {
    print("ERROR \(quoted(issue.path)): \(quoted(issue.message))")
}
// Uncertain names are reported in both modes; they are never renamed at this level.
for item in plan.suggestions {
    print("MAYBE \(quoted(item.path)) → \(quoted(item.suggestedName ?? "")) [uncertain; not renamed without --include-uncertain]")
}
if dryRun {
    for change in plan.changes {
        if let problem = change.problem {
            print("SKIP  \(quoted(change.sourcePath)): \(quoted(problem))")
        } else if change.kind == .normalization {
            print("NFC   \(quoted(change.sourcePath)) → \(quoted(change.destinationName)) [\(change.sourceName.utf8.count) → \(change.destinationName.utf8.count) UTF-8 bytes]")
        } else {
            print("FIX   \(quoted(change.sourcePath)) → \(quoted(change.destinationName)) [\(label(change.kind))]")
        }
    }
    print("Preview: \(plan.scannedCount) scanned, \(plan.readyCount) to rename (\(kinds(plan.encodingCount, plan.uncertainEncodingCount, plan.normalizationCount))), \(plan.blockedCount) blocked, \(plan.suggestions.count) uncertain left out, \(plan.issues.count) errors. No changes made.")
    exit(plan.issues.isEmpty && plan.blockedCount == 0 ? 0 : 1)
}

let result = converter.convert(plan)
for outcome in result.outcomes {
    if outcome.succeeded {
        print("OK    \(quoted(outcome.sourcePath)) → \(quoted(outcome.destinationName)) [\(label(outcome.kind))]")
    } else {
        print("ERROR \(quoted(outcome.sourcePath)): \(quoted(outcome.message))")
    }
}
print("Finished: \(plan.scannedCount) scanned, \(result.convertedCount) converted (\(kinds(result.encodingCount, result.uncertainEncodingCount, result.normalizationCount))), \(plan.suggestions.count) uncertain left out, \(result.failedCount) errors.")
exit(result.failedCount == 0 ? 0 : 1)
