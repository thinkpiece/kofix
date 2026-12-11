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
        root = FileManager.default.temporaryDirectory.appendingPathComponent("nfd2nfc-test-\(UUID())").path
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
        #expect(Converter.collisionMessage(source: source, peers: [source, "한글.txt"]) != nil)
        #expect(Converter.collisionMessage(source: source, peers: [source, "other.txt"]) == nil)
        let first = "e\u{301}\u{323}.txt"
        let second = "e\u{323}\u{301}.txt"
        #expect(Converter.collisionMessage(source: first, peers: [first, second]) != nil)
        #expect(Converter.collisionMessage(source: second, peers: [first, second]) != nil)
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
        #expect(remaining[0].hasPrefix(".nfd2nfc-"))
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
}
