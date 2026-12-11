import Darwin
import Foundation
import Testing
@testable import NFCCore

@Suite(.serialized)
final class ConverterTests {
    private var root: String!
    private let converter = Converter()
    private let payload = Data("Contents stay identical. 한글\n".utf8)

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kofix-test-\(UUID())").path
        try makeDirectory(root)
    }

    deinit {
        if let root { try? FileManager.default.removeItem(atPath: root) }
    }

    private func nfd(_ value: String) -> String { value.decomposedStringWithCanonicalMapping }
    private func path(_ name: String) -> String { join(root, name) }

    private func makeDirectory(_ path: String) throws {
        guard path.withCString({ mkdir($0, 0o700) }) == 0 else { throw systemError("mkdir") }
    }

    private func makeFile(_ path: String) throws {
        let fd = path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL, 0o640) }
        guard fd >= 0 else { throw systemError("create fixture") }
        defer { Darwin.close(fd) }
        // The caller's umask must not decide the mode that the tests check.
        guard fchmod(fd, 0o640) == 0 else { throw systemError("chmod fixture") }
        let written = payload.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
        #expect(written == payload.count)
    }

    private func names(_ parent: String? = nil) throws -> [String] {
        try Directory(parent ?? root).names()
    }

    private func assertStored(_ expected: String, in parent: String? = nil, sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(try names(parent).contains { sameBytes($0, expected) }, "Missing exact UTF-8 spelling: \(expected)", sourceLocation: sourceLocation)
    }

    @Test func testSingleKoreanFilePreservesContentIdentityAndPermissions() throws {
        let source = path(nfd("한글 문서.txt"))
        try makeFile(source)
        let before = try identity(at: source)
        let plan = converter.scan(paths: [source])
        #expect(plan.readyCount == 1)
        #expect(plan.issues.isEmpty)
        let result = converter.convert(plan)
        #expect(result.convertedCount == 1 ,"\(result.outcomes)")
        #expect(result.failedCount == 0)
        try assertStored("한글 문서.txt")
        #expect(try identity(at: path("한글 문서.txt")) == before)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path("한글 문서.txt"))) == payload)
        var info = stat()
        #expect(path("한글 문서.txt").withCString { lstat($0, &info) } == 0)
        #expect(info.st_mode & 0o777 == 0o640)
        #expect(converter.scan(paths: [root]).changes.count == 0)
    }

    @Test func testByteComparisonDoesNotUseSwiftCanonicalEquality() throws {
        let original = nfd("한글 café.txt")
        #expect(original == "한글 café.txt") // Swift considers these equal!
        #expect(!(sameBytes(original, "한글 café.txt")))
        try makeFile(path(original))
        #expect(converter.scan(paths: [root]).readyCount == 1)
    }

    @Test func testRecursiveRenameIncludesSelectedDirectoryAndHiddenItems() throws {
        let outer = path(nfd("자료"))
        let inner = join(outer, nfd("보고서"))
        try makeDirectory(outer)
        try makeDirectory(inner)
        try makeFile(join(inner, nfd(".비밀.txt")))
        try makeFile(join(outer, nfd("일정 📅.pdf")))
        let plan = converter.scan(paths: [outer])
        #expect(plan.readyCount == 4)
        let result = converter.convert(plan)
        #expect(result.convertedCount == 4 ,"\(result.outcomes)")
        try assertStored("자료")
        try assertStored("보고서", in: path("자료"))
        try assertStored(".비밀.txt", in: path("자료/보고서"))
        try assertStored("일정 📅.pdf", in: path("자료"))
    }

    @Test func testShallowRenamesImmediateFoldersButDoesNotEnterThem() throws {
        let child = path(nfd("하위"))
        try makeDirectory(child)
        try makeFile(join(child, nfd("파일.txt")))
        try makeFile(path(nfd("문서.txt")))
        let plan = converter.scan(paths: [root], recursive: false)
        #expect(plan.readyCount == 2)
        #expect(converter.convert(plan).convertedCount == 2)
        try assertStored(nfd("파일.txt"), in: path("하위"))
        try assertStored("문서.txt")
    }

    @Test func testOverlappingAndDuplicateInputsAreProcessedOnce() throws {
        let child = path(nfd("자료"))
        try makeDirectory(child)
        try makeFile(join(child, nfd("문서.txt")))
        let plan = converter.scan(paths: [child, root, child, root])
        #expect(plan.scannedCount == 3)
        #expect(plan.readyCount == 2)
        #expect(converter.convert(plan).convertedCount == 2)
    }

    @Test func testNFCInputFindsActualNFDSpellingOnAPFS() throws {
        try makeFile(path(nfd("한글.txt")))
        let plan = converter.scan(paths: [path("한글.txt")])
        #expect(plan.readyCount == 1)
        #expect(sameBytes(plan.changes[0].sourceName, nfd("한글.txt")))
        #expect(converter.convert(plan).convertedCount == 1)
    }

    @Test func testPreviewDoesNotModifyNames() throws {
        let original = nfd("문서.txt")
        try makeFile(path(original))
        let before = try identity(at: path(original))
        let plan = converter.scan(paths: [root])
        #expect(plan.readyCount == 1)
        try assertStored(original)
        #expect(try identity(at: path(original)) == before)
        #expect(try names().count == 1)
    }

    @Test func testNFCDoesNotApplyCompatibilityFolding() throws {
        let original = "① Ａ ㍿ 한글.txt"
        try makeFile(path(original))
        #expect(converter.scan(paths: [root]).changes.isEmpty)
        try assertStored(original)
    }

    @Test func testAccentsAndMixedNormalizationAndEmoji() throws {
        try makeFile(path("한글 " + nfd("café 한글") + " 👩‍💻.txt"))
        let result = converter.convert(converter.scan(paths: [root]))
        #expect(result.convertedCount == 1)
        try assertStored("한글 café 한글 👩‍💻.txt")
    }

    @Test func testSymlinkTargetsAreNeverTraversedAndBrokenLinksAreRenamed() throws {
        let outside = path("outside")
        let selected = path("selected")
        try makeDirectory(outside)
        try makeDirectory(selected)
        try makeFile(join(outside, nfd("외부.txt")))
        let link = join(selected, nfd("연결"))
        #expect(outside.withCString { target in link.withCString { symlink(target, $0) } } == 0)
        let broken = join(selected, nfd("끊김"))
        #expect(broken.withCString { symlink("missing-target", $0) } == 0)
        let plan = converter.scan(paths: [selected])
        #expect(plan.scannedCount == 3)
        #expect(converter.convert(plan).convertedCount == 2)
        try assertStored(nfd("외부.txt"), in: outside)
        try assertStored("연결", in: selected)
        try assertStored("끊김", in: selected)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: join(selected, "연결")) == outside)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: join(selected, "끊김")) == "missing-target")
    }

    @Test func testMissingPathIsReportedAndValidInputStillWorks() throws {
        try makeFile(path(nfd("정상.txt")))
        let plan = converter.scan(paths: [path("missing"), path(nfd("정상.txt"))])
        #expect(plan.issues.count == 1)
        let result = converter.convert(plan)
        #expect(result.convertedCount == 1)
        #expect(result.failedCount == 1)
    }

    @Test func testInvalidPathsAreRejected() {
        let plan = converter.scan(paths: ["", "bad\0path"])
        #expect(plan.issues.count == 2)
        #expect(plan.changes.isEmpty)
    }

    @Test func testCanonicalCollisionsIncludingMultipleDecomposedSpellings() {
        // Such siblings cannot coexist on APFS; validate the grouping logic for
        // normalization-sensitive external disks and network shares separately.
        let source = nfd("한글.txt")
        #expect(Converter.collisionMessage(source: source, siblings: [source, "한글.txt"], level: .confident, caseSensitive: true) != nil)
        #expect(Converter.collisionMessage(source: source, siblings: [source, "other.txt"], level: .confident, caseSensitive: true) == nil)
        let first = "e\u{301}\u{323}.txt"
        let second = "e\u{323}\u{301}.txt"
        #expect(Converter.collisionMessage(source: first, siblings: [first, second], level: .confident, caseSensitive: true) != nil)
        #expect(Converter.collisionMessage(source: second, siblings: [first, second], level: .confident, caseSensitive: true) != nil)
    }

    @Test func testExclusiveRenameCannotOverwriteAnotherFileOrBrokenSymlink() throws {
        try makeFile(path("source"))
        try makeFile(path("existing"))
        let originalIdentity = try identity(at: path("existing"))
        let directory = try Directory(root)
        #expect(throws: (any Error).self) { try directory.renameExclusively("source", to: "existing") }
        #expect(try identity(at: path("existing")) == originalIdentity)
        #expect(path("broken").withCString { symlink("missing", $0) } == 0)
        #expect(throws: (any Error).self) { try directory.renameExclusively("source", to: "broken") }
        #expect(try names().count == 3)
    }

    @Test func testChangedSourceIsRejectedAfterPreview() throws {
        let original = nfd("문서.txt")
        try makeFile(path(original))
        let plan = converter.scan(paths: [root])
        try Directory(root).renameExclusively(original, to: "moved-original")
        try makeFile(path(original))
        let replacement = try identity(at: path(original))
        let result = converter.convert(plan)
        #expect(result.convertedCount == 0)
        #expect(result.failedCount == 1)
        #expect(try identity(at: path(original)) == replacement)
        try assertStored(original)
    }

    @Test func testChangedFilenameIsRejectedEvenWithSameIdentity() throws {
        let original = nfd("문서.txt")
        try makeFile(path(original))
        let plan = converter.scan(paths: [root])
        let directory = try Directory(root)
        try directory.renameExclusively(original, to: "temporary")
        try directory.renameExclusively("temporary", to: "문서.txt")
        let result = converter.convert(plan)
        #expect(result.convertedCount == 0)
        #expect(result.failedCount == 1)
        try assertStored("문서.txt")
    }

    @Test func testFinalRenameFailureRestoresOriginalName() throws {
        let original = nfd("복원.txt")
        try makeFile(path(original))
        var faulty = Converter()
        var calls = 0
        faulty.rename = { directory, from, to in
            calls += 1
            if calls == 2 { throw ConversionError(message: "Simulated final rename failure") }
            try directory.renameExclusively(from, to: to)
        }
        let result = faulty.convert(faulty.scan(paths: [root]))
        #expect(calls == 3)
        #expect(result.failedCount == 1)
        #expect(result.outcomes[0].message.contains("Original filename restored"))
        try assertStored(original)
        #expect(try names().count == 1)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path(original))) == payload)
    }

    @Test func testFailedRollbackKeepsDataAndStopsBeforeRenamingParents() throws {
        let parent = path(nfd("자료"))
        try makeDirectory(parent)
        try makeFile(join(parent, nfd("복원.txt")))
        var faulty = Converter()
        var calls = 0
        faulty.rename = { directory, from, to in
            calls += 1
            if calls > 1 { throw ConversionError(message: "Simulated unavailable disk") }
            try directory.renameExclusively(from, to: to)
        }
        let result = faulty.convert(faulty.scan(paths: [parent]))
        #expect(result.failedCount == 2)
        #expect(calls == 3)
        #expect(result.outcomes[0].message.contains("Your item remains at"))
        #expect(result.outcomes[1].message.contains("Not attempted"))
        try assertStored(nfd("자료"))
        let remaining = try names(parent)
        #expect(remaining.count == 1)
        #expect(remaining[0].hasPrefix(".kofix-"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: join(parent, remaining[0]))) == payload)
    }

    @Test func testFilesystemThatDecomposesNamesIsReportedAsFailure() throws {
        try makeFile(path(nfd("문서.txt")))
        var decomposingDisk = Converter()
        decomposingDisk.rename = { directory, from, to in
            try directory.renameExclusively(from, to: to.decomposedStringWithCanonicalMapping)
        }
        let result = decomposingDisk.convert(decomposingDisk.scan(paths: [root]))
        #expect(result.convertedCount == 0)
        #expect(result.failedCount == 1)
        #expect(result.outcomes[0].message.contains("did not retain"))
        try assertStored(nfd("문서.txt"))
    }

    @Test(.enabled(if: geteuid() != 0)) func testUnreadableDirectoryIsReportedWithoutHidingOtherResults() throws {
        let locked = path("locked")
        try makeDirectory(locked)
        try makeFile(path(nfd("정상.txt")))
        #expect(locked.withCString { chmod($0, 0) } == 0)
        defer { _ = locked.withCString { chmod($0, 0o700) } }
        let plan = converter.scan(paths: [root])
        #expect(plan.issues.count == 1)
        #expect(plan.readyCount == 1)
    }

    // MARK: Encoding repair. Names are CP949 bytes read as Latin-1 or Windows-1252.

    private let brokenName = "\u{C7}\u{D1}\u{B1}\u{DB} \u{B9}\u{AE}\u{BC}\u{AD}.txt" // 한글 문서.txt
    private let restoredName = "\u{D55C}\u{AE00} \u{BB38}\u{C11C}.txt"
    private let uncertainName = "DECLARA\u{C7}\u{C3}O.pdf"       // DECLARAÇÃO.pdf
    private let uncertainTarget = "DECLARA\u{D50C}O.pdf"         // DECLARA플O.pdf

    @Test func testMisencodedKoreanFileIsRestoredWithSameContentAndIdentity() throws {
        try makeFile(path(brokenName))
        let before = try identity(at: path(brokenName))
        let plan = converter.scan(paths: [root])
        #expect(plan.changes.count == 1)
        #expect(plan.changes.first?.kind == .encoding)
        #expect(plan.changes.first.map { sameBytes($0.destinationName, restoredName) } == true)
        let result = converter.convert(plan)
        #expect(result.convertedCount == 1, "\(result.outcomes)")
        #expect(result.failedCount == 0)
        #expect(try names().count == 1)
        try assertStored(restoredName)
        #expect(try identity(at: path(restoredName)) == before)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path(restoredName))) == payload)
        #expect(converter.scan(paths: [root]).changes.isEmpty)
    }

    @Test func testMisencodedFolderIsRestoredAfterItsChildren() throws {
        let folder = path("\u{C0}\u{DA}\u{B7}\u{E1}")          // 자료
        try makeDirectory(folder)
        try makeFile(join(folder, brokenName))
        let plan = converter.scan(paths: [folder])
        #expect(plan.readyCount == 2)
        #expect(converter.convert(plan).convertedCount == 2)
        try assertStored("\u{C790}\u{B8CC}")
        try assertStored(restoredName, in: path("\u{C790}\u{B8CC}"))
    }

    @Test func testMisencodedNameStoredDecomposedIsRestoredInOnePass() throws {
        // 회의록.txt read as Latin-1, then decomposed the way HFS+ stored names.
        try makeFile(path("E\u{300}\u{B8}A\u{300}C\u{327}\u{B7}I\u{308}.txt"))
        let plan = converter.scan(paths: [root])
        #expect(plan.changes.first?.kind == .encoding)
        #expect(converter.convert(plan).convertedCount == 1)
        try assertStored("\u{D68C}\u{C758}\u{B85D}.txt")
        #expect(converter.scan(paths: [root]).changes.isEmpty)
    }

    @Test func testMisencodedSymlinkNameIsRestoredWithoutTouchingItsTarget() throws {
        #expect(path(brokenName).withCString { symlink("missing-target", $0) } == 0)
        #expect(converter.convert(converter.scan(paths: [root])).convertedCount == 1)
        try assertStored(restoredName)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path(restoredName)) == "missing-target")
    }

    @Test func testNormalizationIsStillReportedAsNormalization() throws {
        try makeFile(path(nfd("한글.txt")))
        let plan = converter.scan(paths: [root])
        #expect(plan.changes.first?.kind == .normalization)
        #expect(plan.suggestions.isEmpty)
    }

    @Test func testLevelOffLeavesMisencodedNamesAndStillNormalizes() throws {
        try makeFile(path(brokenName))
        // Ärzte.mp3 stored decomposed: plain normalization work.
        try makeFile(path("A\u{308}rzte.mp3"))
        let plan = converter.scan(paths: [root], encodingRepair: .off)
        #expect(plan.changes.count == 1)
        #expect(plan.changes.first?.kind == .normalization)
        #expect(plan.suggestions.isEmpty)
        #expect(converter.convert(plan).convertedCount == 1)
        try assertStored(brokenName)
        try assertStored("\u{C4}rzte.mp3")
    }

    @Test func testLevelOffNormalizesADecomposedMisencodedNameWithoutRestoringIt() throws {
        // 회의록.txt read as Latin-1 and stored decomposed becomes composed Latin-1 text.
        try makeFile(path("E\u{300}\u{B8}A\u{300}C\u{327}\u{B7}I\u{308}.txt"))
        let plan = converter.scan(paths: [root], encodingRepair: .off)
        #expect(plan.changes.first?.kind == .normalization)
        #expect(converter.convert(plan).convertedCount == 1)
        try assertStored("\u{C8}\u{B8}\u{C0}\u{C7}\u{B7}\u{CF}.txt")
    }

    @Test func testUncertainNameIsSuggestedButNotRenamedByDefault() throws {
        try makeFile(path(uncertainName))
        let plan = converter.scan(paths: [root])
        #expect(plan.changes.isEmpty)
        #expect(plan.blockedCount == 0)
        #expect(plan.suggestions.count == 1)
        #expect(plan.suggestions.first?.suggestedName.map { sameBytes($0, uncertainTarget) } == true)
        let result = converter.convert(plan)
        #expect(result.convertedCount == 0)
        #expect(result.failedCount == 0)
        try assertStored(uncertainName)
    }

    @Test func testUncertainNameThatNeedsNormalizationIsNormalizedAndSuggested() throws {
        // DECLARAÇÃO.pdf stored decomposed.
        try makeFile(path("DECLARAC\u{327}A\u{303}O.pdf"))
        let plan = converter.scan(paths: [root])
        #expect(plan.changes.first?.kind == .normalization)
        #expect(plan.suggestions.count == 1)
        #expect(converter.convert(plan).convertedCount == 1)
        try assertStored(uncertainName)
    }

    @Test func testLevelAllRenamesUncertainNamesAndMarksThem() throws {
        try makeFile(path(uncertainName))
        let plan = converter.scan(paths: [root], encodingRepair: .all)
        #expect(plan.changes.first?.kind == .uncertainEncoding)
        #expect(plan.suggestions.isEmpty)
        #expect(converter.convert(plan).convertedCount == 1)
        try assertStored(uncertainTarget)
    }

    @Test func testOrdinaryWesternNamesAreNeitherRenamedNorSuggested() throws {
        for name in ["20\u{B0}C.txt", "\u{C4}rzte.mp3", "caf\u{E9}.txt"] { try makeFile(path(name)) }
        for level in [EncodingRepairLevel.off, .confident, .all] {
            let plan = converter.scan(paths: [root], encodingRepair: level)
            #expect(plan.scannedCount == 4)
            #expect(plan.changes.isEmpty)
            #expect(plan.suggestions.isEmpty)
        }
    }

    @Test func testTwoEntriesWithTheSameRestoredNameAreBothBlocked() throws {
        // 똠방각하.avi: its first byte 0x8C is U+008C in Latin-1 and U+0152 in Windows-1252.
        let first = "\u{8C}c\u{B9}\u{E6}\u{B0}\u{A2}\u{C7}\u{CF}.avi"
        let second = "\u{152}c\u{B9}\u{E6}\u{B0}\u{A2}\u{C7}\u{CF}.avi"
        try makeFile(path(first))
        try makeFile(path(second))
        let plan = converter.scan(paths: [root])
        #expect(plan.changes.count == 2)
        #expect(plan.blockedCount == 2)
        let result = converter.convert(plan)
        #expect(result.convertedCount == 0)
        #expect(result.failedCount == 2)
        #expect(try names().count == 2)
        try assertStored(first)
        try assertStored(second)
    }

    @Test func testSameRestoredNameBlocksEvenWhenOnlyOneEntryIsSelected() throws {
        let first = "\u{8C}c\u{B9}\u{E6}\u{B0}\u{A2}\u{C7}\u{CF}.avi"
        let second = "\u{152}c\u{B9}\u{E6}\u{B0}\u{A2}\u{C7}\u{CF}.avi"
        try makeFile(path(first))
        try makeFile(path(second))
        let plan = converter.scan(paths: [path(first)])
        #expect(plan.changes.count == 1)
        #expect(plan.blockedCount == 1)
        #expect(converter.convert(plan).convertedCount == 0)
        try assertStored(first)
    }

    @Test func testExistingEntryWithTheRestoredNameIsNeverOverwritten() throws {
        try makeFile(path(brokenName))
        let existing = path(restoredName)
        let fd = existing.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL, 0o600) }
        #expect(fd >= 0)
        #expect(Darwin.write(fd, "keep", 4) == 4)
        Darwin.close(fd)
        let plan = converter.scan(paths: [root])
        #expect(plan.blockedCount == 1)
        #expect(plan.readyCount == 0)
        let result = converter.convert(plan)
        #expect(result.convertedCount == 0)
        #expect(result.failedCount == 1)
        try assertStored(brokenName)
        #expect(try Data(contentsOf: URL(fileURLWithPath: existing)) == Data("keep".utf8))
        #expect(try Data(contentsOf: URL(fileURLWithPath: path(brokenName))) == payload)
    }

    @Test func testEntryThatAppearsAfterThePreviewIsNotOverwritten() throws {
        try makeFile(path(brokenName))
        let plan = converter.scan(paths: [root])
        #expect(plan.readyCount == 1)
        let existing = path(restoredName)
        let fd = existing.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL, 0o600) }
        #expect(fd >= 0)
        #expect(Darwin.write(fd, "keep", 4) == 4)
        Darwin.close(fd)
        let result = converter.convert(plan)
        #expect(result.convertedCount == 0)
        #expect(result.failedCount == 1)
        try assertStored(brokenName)
        #expect(try names().count == 2)
        #expect(try Data(contentsOf: URL(fileURLWithPath: existing)) == Data("keep".utf8))
    }

    @Test func testTargetThatDiffersOnlyInCaseIsBlockedOnCaseInsensitiveVolumes() throws {
        try makeFile(path("probe"))
        guard (try? identity(at: path("PROBE"))) != nil else { return } // case-sensitive volume
        let source = "\u{C7}\u{D1}\u{B1}\u{DB}.TXT"   // 한글.TXT
        try makeFile(path(source))
        try makeFile(path("\u{D55C}\u{AE00}.txt"))    // 한글.txt
        let plan = converter.scan(paths: [path(source)])
        #expect(plan.changes.count == 1)
        #expect(plan.blockedCount == 1)
        #expect(converter.convert(plan).convertedCount == 0)
        try assertStored(source)
        #expect(try names().count == 3)
    }

    @Test func testEncodingRepairIsOneExclusiveRenameWithNoTemporaryName() throws {
        try makeFile(path(brokenName))
        var counting = Converter()
        var renames: [(String, String)] = []
        counting.rename = { directory, from, to in
            renames.append((from, to))
            try directory.renameExclusively(from, to: to)
        }
        #expect(counting.convert(counting.scan(paths: [root])).convertedCount == 1)
        #expect(renames.count == 1)
        #expect(renames.first.map { sameBytes($0.0, brokenName) && sameBytes($0.1, restoredName) } == true)
    }

    @Test func testFailedEncodingRepairLeavesTheOriginalName() throws {
        try makeFile(path(brokenName))
        var faulty = Converter()
        faulty.rename = { _, _, _ in throw ConversionError(message: "Simulated rename failure") }
        let result = faulty.convert(faulty.scan(paths: [root]))
        #expect(result.convertedCount == 0)
        #expect(result.failedCount == 1)
        #expect(result.outcomes.first?.message.contains("Simulated rename failure") == true)
        try assertStored(brokenName)
        #expect(try names().count == 1)
    }

    // MARK: Findings of the independent verification

    private func realRoot() throws -> String {
        guard let pointer = root.withCString({ realpath($0, nil) }) else { throw systemError("realpath") }
        defer { free(pointer) }
        return String(cString: pointer)
    }

    private func isCaseInsensitiveVolume() throws -> Bool {
        try makeFile(path("case-probe"))
        return (try? identity(at: path("CASE-PROBE"))) != nil
    }

    @Test func testSymlinkFollowedByDotDotSelectsTheEntryTheSystemResolves() throws {
        // shortcut -> from/sub, so shortcut/../NAME is from/NAME, not ./NAME.
        try makeDirectory(path("from"))
        try makeDirectory(path("from/sub"))
        #expect(path("shortcut").withCString { symlink("from/sub", $0) } == 0)
        try makeFile(path("from/" + brokenName))
        try makeFile(path(brokenName))
        let plan = converter.scan(paths: [path("shortcut/../" + brokenName)])
        #expect(plan.issues.isEmpty)
        #expect(plan.changes.count == 1)
        let wanted = join(try realRoot(), "from/" + brokenName)
        #expect(plan.changes.first.map { sameBytes($0.sourcePath, wanted) } == true)
        #expect(converter.convert(plan).convertedCount == 1)
        try assertStored(restoredName, in: path("from"))
        try assertStored(brokenName)
    }

    @Test func testMissingFolderFollowedByDotDotIsAScanError() throws {
        try makeFile(path(brokenName))
        let plan = converter.scan(paths: [path("NO_SUCH/../" + brokenName)])
        #expect(plan.issues.count == 1)
        #expect(plan.changes.isEmpty)
        #expect(plan.scannedCount == 0)
    }

    @Test func testDotAndDotDotInputsNameTheFolderItself() throws {
        try makeDirectory(path("from"))
        try makeDirectory(path("from/sub"))
        try makeFile(path("from/" + brokenName))
        let real = try realRoot()
        let viaDotDot = converter.scan(paths: [path("from/sub/..")], recursive: false)
        #expect(viaDotDot.issues.isEmpty)
        #expect(viaDotDot.items.contains { sameBytes($0.path, join(real, "from")) })
        #expect(viaDotDot.changes.count == 1)
        let viaDot = converter.scan(paths: [path("from/.")], recursive: false)
        #expect(viaDot.items.contains { sameBytes($0.path, join(real, "from")) })
        #expect(viaDot.changes.count == 1)
    }

    @Test func testTargetsThatDifferOnlyInCaseCollideWhenTheFolderIgnoresCase() {
        // a-한글뷁 and A-한글뷁, from two different mis-read spellings of 한글뷁.
        let first = "a-\u{C7}\u{D1}\u{B1}\u{DB}\u{94}\u{EE}"
        let second = "A-\u{C7}\u{D1}\u{B1}\u{DB}\u{201D}\u{EE}"
        #expect(Converter.collisionMessage(source: first, siblings: [first, second], level: .confident, caseSensitive: false) != nil)
        #expect(Converter.collisionMessage(source: second, siblings: [first, second], level: .confident, caseSensitive: false) != nil)
        #expect(Converter.collisionMessage(source: first, siblings: [first, second], level: .confident, caseSensitive: true) == nil)
    }

    @Test func testTargetsThatDifferOnlyInCaseAreBothBlockedOnCaseInsensitiveVolumes() throws {
        guard try isCaseInsensitiveVolume() else { return }
        let first = "a-\u{C7}\u{D1}\u{B1}\u{DB}\u{94}\u{EE}"
        let second = "A-\u{C7}\u{D1}\u{B1}\u{DB}\u{201D}\u{EE}"
        try makeFile(path(first))
        try makeFile(path(second))
        let plan = converter.scan(paths: [path(first), path(second)])
        #expect(plan.changes.count == 2)
        #expect(plan.blockedCount == 2)
        #expect(converter.convert(plan).convertedCount == 0)
        try assertStored(first)
        try assertStored(second)
    }

    @Test func testHardLinkThatHoldsTheTargetInAnotherCaseBlocksThePreview() throws {
        guard try isCaseInsensitiveVolume() else { return }
        let source = "\u{C7}\u{D1}\u{B1}\u{DB}.TXT"   // 한글.TXT
        let other = "\u{D55C}\u{AE00}.txt"            // 한글.txt, a second link to the same file
        try makeFile(path(source))
        #expect(path(source).withCString { from in path(other).withCString { link(from, $0) } } == 0)
        let plan = converter.scan(paths: [path(source)])
        #expect(plan.changes.count == 1)
        #expect(plan.blockedCount == 1)
        #expect(converter.convert(plan).convertedCount == 0)
        try assertStored(source)
        try assertStored(other)
    }

    @Test func testPipesAreScannedButNeverRenamed() throws {
        let misread = path("\u{C7}\u{D1}\u{B1}\u{DB}")   // 한글 read as Latin-1
        let decomposed = path(nfd("한글 파이프"))
        #expect(misread.withCString { mkfifo($0, 0o600) } == 0)
        #expect(decomposed.withCString { mkfifo($0, 0o600) } == 0)
        for level in [EncodingRepairLevel.off, .confident, .all] {
            let plan = converter.scan(paths: [root], encodingRepair: level)
            #expect(plan.scannedCount == 3)
            #expect(plan.changes.isEmpty)
            #expect(plan.suggestions.isEmpty)
        }
        try assertStored("\u{C7}\u{D1}\u{B1}\u{DB}")
        try assertStored(nfd("한글 파이프"))
    }

    @Test func testUncertainRepairStaysMarkedInItsOutcome() throws {
        try makeFile(path(uncertainName))
        try makeFile(path(brokenName))
        let result = converter.convert(converter.scan(paths: [root], encodingRepair: .all))
        #expect(result.convertedCount == 2)
        #expect(result.uncertainEncodingCount == 1)
        #expect(result.encodingCount == 2)
        let uncertain = result.outcomes.first { $0.kind == .uncertainEncoding }
        let confident = result.outcomes.first { $0.kind == .encoding }
        #expect(uncertain?.message.contains("uncertain") == true)
        #expect(confident?.message.contains("uncertain") == false)
    }

    @Test func testContenderForTheSameNameThatAppearsAfterThePreviewStopsTheRename() throws {
        // Two mis-read spellings of 똠방각하.avi; the second one arrives after the preview.
        let first = "\u{8C}c\u{B9}\u{E6}\u{B0}\u{A2}\u{C7}\u{CF}.avi"
        let second = "\u{152}c\u{B9}\u{E6}\u{B0}\u{A2}\u{C7}\u{CF}.avi"
        try makeFile(path(first))
        let plan = converter.scan(paths: [root])
        #expect(plan.readyCount == 1)
        try makeFile(path(second))
        let result = converter.convert(plan)
        #expect(result.convertedCount == 0)
        #expect(result.failedCount == 1)
        try assertStored(first)
        try assertStored(second)
        #expect(try names().count == 2)
    }

    @Test func testPipeThatKeepsItsNameDoesNotBlockAFileWithTheSameRestoredName() throws {
        // Two mis-read spellings of 한글뷁: a regular file and a pipe. The pipe stays as it is,
        // so the Korean name is free for the file.
        let file = "\u{C7}\u{D1}\u{B1}\u{DB}\u{201D}\u{EE}"
        let pipe = "\u{C7}\u{D1}\u{B1}\u{DB}\u{94}\u{EE}"
        try makeFile(path(file))
        #expect(path(pipe).withCString { mkfifo($0, 0o600) } == 0)
        let plan = converter.scan(paths: [root])
        #expect(plan.changes.count == 1)
        #expect(plan.blockedCount == 0)
        let result = converter.convert(plan)
        #expect(result.convertedCount == 1, "\(result.outcomes)")
        #expect(result.failedCount == 0)
        try assertStored("\u{D55C}\u{AE00}\u{BDC1}")
        try assertStored(pipe)
    }

    @Test func testPipeThatAlreadyHasTheRestoredNameStillBlocks() throws {
        try makeFile(path(brokenName))
        #expect(path(restoredName).withCString { mkfifo($0, 0o600) } == 0)
        let plan = converter.scan(paths: [root])
        #expect(plan.changes.count == 1)
        #expect(plan.blockedCount == 1)
        #expect(converter.convert(plan).convertedCount == 0)
        try assertStored(brokenName)
        try assertStored(restoredName)
    }

    @Test func testEntryThatKeepsItsNameHoldsOnlyThatName() {
        let file = "\u{C7}\u{D1}\u{B1}\u{DB}\u{201D}\u{EE}"
        let pipe = "\u{C7}\u{D1}\u{B1}\u{DB}\u{94}\u{EE}"
        // Both would be restored to the same name, but the pipe is never renamed.
        #expect(Converter.collisionMessage(source: file, siblings: [file, pipe], kept: [pipe],
                                           level: .confident, caseSensitive: true) == nil)
        #expect(Converter.collisionMessage(source: file, siblings: [file, pipe],
                                           level: .confident, caseSensitive: true) != nil)
        // A kept entry spelled in NFD holds the composed name too: most disks treat them as one.
        let decomposed = nfd(restoredName)
        #expect(Converter.collisionMessage(source: brokenName, siblings: [brokenName, decomposed], kept: [decomposed],
                                           level: .confident, caseSensitive: true) != nil)
    }

    @Test func testRegularFileFollowedByDotDotIsAScanError() throws {
        // The system answers "not a directory" for notdir/.. and for anything below it.
        try makeFile(path("notdir"))
        try makeFile(path(brokenName))
        #expect(path("filelink").withCString { symlink("notdir", $0) } == 0)
        for input in ["notdir/..", "notdir/../" + brokenName, "filelink/..", "filelink/../" + brokenName, "notdir/."] {
            let plan = converter.scan(paths: [path(input)])
            #expect(plan.issues.count == 1, "\(input)")
            #expect(plan.scannedCount == 0, "\(input)")
            #expect(plan.changes.isEmpty, "\(input)")
        }
        try assertStored(brokenName)
    }
}
