import Darwin
import Foundation
import NFCCore

let help = """
Usage: nfd2nfc [--dry-run] [--shallow] [--] PATH [PATH ...]

Convert file and folder names to Unicode NFC, in place.
Folders include all descendants (including hidden items) by default.
File contents are never edited. Symlink names are converted; targets are not followed.

Options:
  -n, --dry-run  Preview changes without renaming anything
  --shallow     Rename the selected folder and its immediate children only
  -h, --help    Show this help
  --version     Show version
  --            Treat all remaining arguments as paths

Examples:
  nfd2nfc --dry-run ~/Documents/Shared
  nfd2nfc ~/Documents/Shared
  nfd2nfc "/path/to/한글 문서.pdf" /path/to/another-folder

Exit codes: 0 = success, 1 = incomplete conversion / scan errors, 2 = usage error.
"""

func quoted(_ value: String) -> String {
    // Escape control characters in filenames so they cannot alter terminal output.
    String(reflecting: value)
}

func failUsage(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n\n\(help)\n".utf8))
    exit(2)
}

var paths: [String] = []
var dryRun = false
var recursive = true
var positional = false
for argument in CommandLine.arguments.dropFirst() {
    if positional { paths.append(argument); continue }
    switch argument {
    case "--": positional = true
    case "-n", "--dry-run": dryRun = true
    case "--shallow": recursive = false
    case "-h", "--help": print(help); exit(0)
    case "--version": print("nfd2nfc 1.0.0"); exit(0)
    default:
        if argument.hasPrefix("-") { failUsage("Unknown option: \(quoted(argument))") }
        paths.append(argument)
    }
}
if paths.isEmpty { failUsage("Provide at least one file or folder path.") }

let converter = Converter()
let plan = converter.scan(paths: paths, recursive: recursive)
for issue in plan.issues {
    print("ERROR \(quoted(issue.path)): \(quoted(issue.message))")
}
if dryRun {
    for change in plan.changes {
        if let problem = change.problem {
            print("SKIP  \(quoted(change.sourcePath)): \(quoted(problem))")
        } else {
            print("NFC   \(quoted(change.sourcePath)) → \(quoted(change.destinationName)) [\(change.sourceName.utf8.count) → \(change.destinationName.utf8.count) UTF-8 bytes]")
        }
    }
    print("Preview: \(plan.scannedCount) scanned, \(plan.readyCount) to rename, \(plan.blockedCount) blocked, \(plan.issues.count) errors. No changes made.")
    exit(plan.issues.isEmpty && plan.blockedCount == 0 ? 0 : 1)
}

let result = converter.convert(plan)
for outcome in result.outcomes {
    if outcome.succeeded {
        print("OK    \(quoted(outcome.sourcePath)) → \(quoted(outcome.destinationName))")
    } else {
        print("ERROR \(quoted(outcome.sourcePath)): \(quoted(outcome.message))")
    }
}
print("Finished: \(plan.scannedCount) scanned, \(result.convertedCount) converted, \(result.failedCount) errors.")
exit(result.failedCount == 0 ? 0 : 1)
