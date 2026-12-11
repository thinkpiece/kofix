import Foundation

public struct ScanIssue: Identifiable, Sendable {
    public let id = UUID()
    public let path: String
    public let message: String
}

/// How far encoding repair goes. Normalization to NFC applies at every level.
public enum EncodingRepairLevel: Sendable {
    /// NFC normalization only.
    case off
    /// Restore names that cannot reasonably be valid Western text.
    case confident
    /// Also restore names that could be either, such as one isolated syllable.
    case all
}

public enum RepairKind: Sendable {
    /// NFD (or mixed) to NFC; the name reads the same.
    case normalization
    /// A Korean name restored from CP949 bytes that were read as Latin-1.
    case encoding
    /// The same repair for a name that may also be valid Western text.
    case uncertainEncoding
}

public struct RenameChange: Identifiable, Sendable {
    public let id = UUID()
    public let sourcePath: String
    public let destinationName: String
    public let kind: RepairKind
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
    public let needsRename: Bool
    /// The Korean name an uncertain repair would give. Set only when the scan
    /// level left that repair out, so the user can see it and opt in.
    public let suggestedName: String?

    public var name: String { (path as NSString).lastPathComponent }
}

public struct ConversionPlan: Sendable {
    public let items: [ScannedItem]
    public let changes: [RenameChange]
    public let issues: [ScanIssue]
    public let encodingRepair: EncodingRepairLevel
    public var scannedCount: Int { items.count }
    public var unchangedItems: [ScannedItem] { items.filter { !$0.needsRename } }
    public var unchangedCount: Int { items.lazy.filter { !$0.needsRename }.count }
    public var suggestions: [ScannedItem] { items.filter { $0.suggestedName != nil } }
    public var readyCount: Int { changes.filter { $0.problem == nil }.count }
    public var blockedCount: Int { changes.count - readyCount }
    /// Ready encoding repairs of both kinds; `uncertainEncodingCount` is part of it.
    public var encodingCount: Int { changes.filter { $0.problem == nil && $0.kind != .normalization }.count }
    public var uncertainEncodingCount: Int { changes.filter { $0.problem == nil && $0.kind == .uncertainEncoding }.count }
    public var normalizationCount: Int { readyCount - encodingCount }
}

public struct RenameOutcome: Identifiable, Sendable {
    public let id = UUID()
    public let sourcePath: String
    public let destinationName: String
    public let kind: RepairKind
    public let succeeded: Bool
    public let message: String
}

public struct ConversionResult: Sendable {
    public let outcomes: [RenameOutcome]
    public let issues: [ScanIssue]
    public var convertedCount: Int { outcomes.filter(\.succeeded).count }
    public var failedCount: Int { outcomes.count - convertedCount + issues.count }
    public var encodingCount: Int { outcomes.filter { $0.succeeded && $0.kind != .normalization }.count }
    public var uncertainEncodingCount: Int { outcomes.filter { $0.succeeded && $0.kind == .uncertainEncoding }.count }
    public var normalizationCount: Int { convertedCount - encodingCount }
}

struct NameTarget {
    let name: String
    let kind: RepairKind
    let suggestion: String?
}

public struct Converter {
    // Internal injection point exercises interrupted renames and rollback using
    // real temporary files in tests, without weakening production rename flags.
    var rename: (Directory, String, String) throws -> Void = {
        try $0.renameExclusively($1, to: $2)
    }

    public init() {}

    /// The name an entry should have at this level. The result is always NFC,
    /// and asking again for the result returns it unchanged.
    static func target(for name: String, level: EncodingRepairLevel) -> NameTarget {
        if name.utf8.allSatisfy({ $0 < 0x80 }) {
            return NameTarget(name: name, kind: .normalization, suggestion: nil)
        }
        let normalized = name.precomposedStringWithCanonicalMapping
        guard level != .off, let repair = encodingRepair(forComposed: normalized) else {
            return NameTarget(name: normalized, kind: .normalization, suggestion: nil)
        }
        if repair.isConfident {
            return NameTarget(name: repair.name, kind: .encoding, suggestion: nil)
        }
        if level == .all {
            return NameTarget(name: repair.name, kind: .uncertainEncoding, suggestion: nil)
        }
        return NameTarget(name: normalized, kind: .normalization, suggestion: repair.name)
    }

    /// Read-only scan. Includes hidden items and the selected directory itself.
    /// Symbolic links are entries to rename, never directories to traverse.
    public func scan(paths: [String], recursive: Bool = true,
                     encodingRepair level: EncodingRepairLevel = .confident) -> ConversionPlan {
        var items: [ScannedItem] = []
        var changes: [RenameChange] = []
        var issues: [ScanIssue] = []
        var visited = Set<Data>()
        var expanded = Set<Data>()
        // Per folder: its identity, whether it tells letter case apart, and its
        // entry names grouped by the key of the name each will hold.
        var parentCache: [Data: (FileIdentity, Bool, [Data: [String]])] = [:]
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
                    let target = info.isRenamable ? Self.target(for: name, level: level)
                        : NameTarget(name: name, kind: .normalization, suggestion: nil)
                    let needsRename = !sameBytes(name, target.name)
                    items.append(ScannedItem(path: path, isDirectory: info.isDirectory,
                                             needsRename: needsRename, suggestedName: target.suggestion))
                    if needsRename {
                        let parent = (path as NSString).deletingLastPathComponent
                        let cacheKey = byteKey(parent)
                        if parentCache[cacheKey] == nil {
                            let directory = try Directory(parent)
                            let caseSensitive = directory.isCaseSensitive
                            let groups = Dictionary(grouping: try directory.entries()) {
                                Self.heldKey($0, level: level, caseSensitive: caseSensitive)
                            }.mapValues { $0.map(\.name) }
                            parentCache[cacheKey] = (try directory.identity(), caseSensitive, groups)
                        }
                        let (parentInfo, caseSensitive, groups) = parentCache[cacheKey]!
                        let peers = groups[Self.collisionKey(target.name, caseSensitive: caseSensitive)] ?? []
                        var problem: String?
                        if peers.contains(where: { !sameBytes($0, name) }) {
                            problem = Self.sameNameMessage
                        } else if let existing = try? identity(at: join(parent, target.name)), existing != info {
                            // The disk resolves the new name to another entry in a
                            // way the key above did not predict.
                            problem = Self.sameNameMessage
                        }
                        changes.append(RenameChange(
                            sourcePath: path, destinationName: target.name, kind: target.kind,
                            isDirectory: info.isDirectory, problem: problem,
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
        return ConversionPlan(items: items, changes: changes, issues: issues, encodingRepair: level)
    }

    static let sameNameMessage = "Another entry has, or would get, the same name; neither entry will be overwritten"

    /// Target names with the same key are the same name to the folder. Targets
    /// are NFC, so bytes decide; a folder that ignores letter case also folds case.
    static func collisionKey(_ target: String, caseSensitive: Bool) -> Data {
        if caseSensitive { return byteKey(target) }
        return byteKey(target.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping)
    }

    /// The key of the name an entry holds once every planned rename is done:
    /// its target name if it can be renamed, its own name if it keeps it. A kept
    /// name counts in NFC, because most disks treat both spellings as one name.
    static func heldKey(_ entry: DirectoryEntry, level: EncodingRepairLevel, caseSensitive: Bool) -> Data {
        collisionKey(target(for: entry.name, level: entry.isRenamable ? level : .off).name, caseSensitive: caseSensitive)
    }

    /// A collision is any other entry of the folder that holds the same name:
    /// one that already has it, or one that would also get it. `kept` lists the
    /// siblings that are never renamed, such as pipes.
    static func collisionMessage(source: String, siblings: [String], kept: [String] = [],
                                 level: EncodingRepairLevel, caseSensitive: Bool) -> String? {
        let entries = siblings.map { name in
            DirectoryEntry(name: name, isRenamable: !kept.contains { sameBytes($0, name) })
        }
        let taken = collides(source: source, siblings: entries) {
            heldKey($0, level: level, caseSensitive: caseSensitive)
        }
        return taken ? sameNameMessage : nil
    }

    /// The source is an entry that is being renamed, so it holds its target name.
    static func collides(source: String, siblings: [DirectoryEntry], key: (DirectoryEntry) -> Data) -> Bool {
        let wanted = key(DirectoryEntry(name: source, isRenamable: true))
        return siblings.contains { !sameBytes($0.name, source) && key($0) == wanted }
    }

    /// Applies only the reviewed plan. Changed entries are rejected, and each
    /// rename is verified against the bytes actually returned by the disk.
    public func convert(_ plan: ConversionPlan) -> ConversionResult {
        var outcomes: [RenameOutcome] = []
        var recoveryRequired = false
        // Collision keys by entry name and kind. Most entries of a folder stay the
        // same from one rename to the next, so each key is worked out once per batch.
        var keys: [Data: Data] = [:]
        for change in plan.changes {
            var succeeded = false
            var message: String
            switch change.kind {
            case .normalization: message = "Converted to NFC"
            case .encoding: message = "Restored Korean name"
            case .uncertainEncoding: message = "Restored Korean name (uncertain: it may have been valid Western text)"
            }
            if recoveryRequired {
                message = "Not attempted: an earlier rename needs recovery"
            } else if let problem = change.problem {
                message = problem
            } else {
                do {
                    try apply(change, level: plan.encodingRepair, keys: &keys)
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
                kind: change.kind, succeeded: succeeded, message: message
            ))
        }
        return ConversionResult(outcomes: outcomes, issues: plan.issues)
    }

    private func apply(_ change: RenameChange, level: EncodingRepairLevel, keys: inout [Data: Data]) throws {
        let directory = try Directory(change.parentPath)
        guard try directory.identity() == change.parentIdentity,
              try directory.identity(of: change.sourceName) == change.sourceIdentity else {
            throw ConversionError(message: "File or directory changed since the preview; scan again")
        }
        let entries = try directory.entries()
        guard entries.contains(where: { sameBytes($0.name, change.sourceName) }) else {
            throw ConversionError(message: "Filename changed since the preview; scan again")
        }
        let caseSensitive = directory.isCaseSensitive
        let collides = Self.collides(source: change.sourceName, siblings: entries) { entry in
            var id = byteKey(entry.name)
            id.append(caseSensitive ? 1 : 0)
            id.append(entry.isRenamable ? 1 : 0)
            if let known = keys[id] { return known }
            let key = Self.heldKey(entry, level: level, caseSensitive: caseSensitive)
            keys[id] = key
            return key
        }
        if collides { throw ConversionError(message: Self.sameNameMessage) }

        if change.kind == .normalization {
            // On APFS, NFC and NFD resolve to the same entry. A unique intermediate
            // spelling forces the filesystem to store the new UTF-8 bytes.
            let temporary = ".kofix-\(UUID().uuidString)"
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
        } else {
            // A restored Korean name is a different entry on every filesystem,
            // so one exclusive rename is enough and nothing needs undoing.
            try rename(directory, change.sourceName, change.destinationName)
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
