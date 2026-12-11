import Foundation

public struct ScanIssue: Identifiable, Sendable {
    public let id = UUID()
    public let path: String
    public let message: String
}

public struct RenameChange: Identifiable, Sendable {
    public let id = UUID()
    public let sourcePath: String
    public let destinationName: String
    public let isDirectory: Bool
    public let problem: String?
    let sourceIdentity: FileIdentity
    let parentIdentity: FileIdentity

    public var sourceName: String { (sourcePath as NSString).lastPathComponent }
    public var parentPath: String { (sourcePath as NSString).deletingLastPathComponent }
}

public struct ScannedItem: Identifiable, Sendable {
    public let id = UUID()
    public let path: String
    public let isDirectory: Bool
    public let isNFC: Bool

    public var name: String { (path as NSString).lastPathComponent }
}

public struct ConversionPlan: Sendable {
    public let items: [ScannedItem]
    public let changes: [RenameChange]
    public let issues: [ScanIssue]
    public var scannedCount: Int { items.count }
    public var alreadyNFCItems: [ScannedItem] { items.filter(\.isNFC) }
    public var alreadyNFCCount: Int { items.lazy.filter(\.isNFC).count }
    public var readyCount: Int { changes.filter { $0.problem == nil }.count }
    public var blockedCount: Int { changes.count - readyCount }
}

public struct RenameOutcome: Identifiable, Sendable {
    public let id = UUID()
    public let sourcePath: String
    public let destinationName: String
    public let succeeded: Bool
    public let message: String
}

public struct ConversionResult: Sendable {
    public let outcomes: [RenameOutcome]
    public let issues: [ScanIssue]
    public var convertedCount: Int { outcomes.filter(\.succeeded).count }
    public var failedCount: Int { outcomes.count - convertedCount + issues.count }
}

public struct Converter {
    // Internal injection point exercises interrupted renames and rollback using
    // real temporary files in tests, without weakening production rename flags.
    var rename: (Directory, String, String) throws -> Void = {
        try $0.renameExclusively($1, to: $2)
    }

    public init() {}

    /// Read-only scan. Includes hidden items and the selected directory itself.
    /// Symbolic links are entries to rename, never directories to traverse.
    public func scan(paths: [String], recursive: Bool = true) -> ConversionPlan {
        var items: [ScannedItem] = []
        var changes: [RenameChange] = []
        var issues: [ScanIssue] = []
        var visited = Set<Data>()
        var expanded = Set<Data>()
        var parentCache: [Data: (FileIdentity, [String: [String]])] = [:]
        var pending: [(String, Int)] = []
        for path in paths {
            do { pending.append((try resolvedInput(path), 0)) }
            catch { issues.append(ScanIssue(path: path, message: error.localizedDescription)) }
        }

        while let (path, depth) = pending.popLast() {
            do {
                let info = try identity(at: path)
                if visited.insert(byteKey(path)).inserted {
                    let name = (path as NSString).lastPathComponent
                    let normalized = name.precomposedStringWithCanonicalMapping
                    let isNFC = sameBytes(name, normalized)
                    items.append(ScannedItem(path: path, isDirectory: info.isDirectory, isNFC: isNFC))
                    if !isNFC {
                        let parent = (path as NSString).deletingLastPathComponent
                        let cacheKey = byteKey(parent)
                        if parentCache[cacheKey] == nil {
                            let directory = try Directory(parent)
                            let groups = Dictionary(grouping: try directory.names()) {
                                $0.precomposedStringWithCanonicalMapping
                            }
                            parentCache[cacheKey] = (try directory.identity(), groups)
                        }
                        let (parentInfo, groups) = parentCache[cacheKey]!
                        let peers = groups[normalized] ?? []
                        changes.append(RenameChange(
                            sourcePath: path, destinationName: normalized,
                            isDirectory: info.isDirectory,
                            problem: Self.collisionMessage(source: name, peers: peers),
                            sourceIdentity: info, parentIdentity: parentInfo
                        ))
                    }
                }
                if info.isDirectory && (recursive || depth == 0) && expanded.insert(byteKey(path)).inserted {
                    let directory = try Directory(path)
                    guard try directory.identity() == info else {
                        throw ConversionError(message: "Directory changed while scanning; scan again")
                    }
                    pending.append(contentsOf: try directory.names().map { (join(path, $0), depth + 1) })
                }
            } catch {
                issues.append(ScanIssue(path: path, message: error.localizedDescription))
            }
        }

        // Children first, across every input path (including overlapping roots).
        changes.sort {
            let lhs = $0.sourcePath.utf8.filter { $0 == 47 }.count
            let rhs = $1.sourcePath.utf8.filter { $0 == 47 }.count
            if lhs != rhs { return lhs > rhs }
            return $0.sourcePath.utf8.lexicographicallyPrecedes($1.sourcePath.utf8)
        }
        items.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        return ConversionPlan(items: items, changes: changes, issues: issues)
    }

    static func collisionMessage(source: String, peers: [String]) -> String? {
        let target = source.precomposedStringWithCanonicalMapping
        if peers.contains(where: {
            !sameBytes($0, source) && sameBytes($0.precomposedStringWithCanonicalMapping, target)
        }) {
            return "Another entry has the same NFC name; neither entry will be overwritten"
        }
        return nil
    }

    /// Applies only the reviewed plan. Changed entries are rejected, and each
    /// rename is verified against the bytes actually returned by the disk.
    public func convert(_ plan: ConversionPlan) -> ConversionResult {
        var outcomes: [RenameOutcome] = []
        var recoveryRequired = false
        for change in plan.changes {
            var succeeded = false
            var message = "Converted to NFC"
            if recoveryRequired {
                message = "Not attempted: an earlier rename needs recovery"
            } else if let problem = change.problem {
                message = problem
            } else {
                do {
                    try apply(change)
                    succeeded = true
                }
                catch let error as RecoveryError {
                    message = error.localizedDescription
                    recoveryRequired = true
                } catch {
                    message = error.localizedDescription
                }
            }
            outcomes.append(RenameOutcome(
                sourcePath: change.sourcePath, destinationName: change.destinationName,
                succeeded: succeeded, message: message
            ))
        }
        return ConversionResult(outcomes: outcomes, issues: plan.issues)
    }

    private func apply(_ change: RenameChange) throws {
        let directory = try Directory(change.parentPath)
        guard try directory.identity() == change.parentIdentity,
              try directory.identity(of: change.sourceName) == change.sourceIdentity else {
            throw ConversionError(message: "File or directory changed since the preview; scan again")
        }
        let names = try directory.names()
        guard names.contains(where: { sameBytes($0, change.sourceName) }) else {
            throw ConversionError(message: "Filename changed since the preview; scan again")
        }
        if let collision = Self.collisionMessage(source: change.sourceName, peers: names) {
            throw ConversionError(message: collision)
        }

        // On APFS, NFC and NFD resolve to the same entry. A unique intermediate
        // spelling forces the filesystem to store the new UTF-8 bytes.
        let temporary = ".nfd2nfc-\(UUID().uuidString)"
        try rename(directory, change.sourceName, temporary)
        do {
            try rename(directory, temporary, change.destinationName)
        } catch {
            let failure = error
            do { try rename(directory, temporary, change.sourceName) }
            catch {
                throw RecoveryError(message: "Rename failed (\(failure.localizedDescription)). Could not restore the original name (\(error.localizedDescription)). Your item remains at \(join(change.parentPath, temporary)). Restore its name to \(change.sourceName). The batch has stopped.")
            }
            throw ConversionError(message: "\(failure.localizedDescription). Original filename restored.")
        }

        let storedNames = try directory.names()
        guard storedNames.contains(where: { sameBytes($0, change.destinationName) }),
              try directory.identity(of: change.destinationName) == change.sourceIdentity else {
            throw ConversionError(message: "The disk did not retain the NFC filename. HFS+ and some network shares enforce their own normalization; use an APFS destination and scan again.")
        }
    }
}

private struct RecoveryError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
