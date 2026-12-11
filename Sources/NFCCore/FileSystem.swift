import Darwin
import Foundation

// Swift String equality deliberately treats NFD and NFC as equal. Filename
// spelling must be compared as bytes, including in dictionary and set keys.
func sameBytes(_ lhs: String, _ rhs: String) -> Bool {
    lhs.utf8.elementsEqual(rhs.utf8)
}

func byteKey(_ value: String) -> Data { Data(value.utf8) }

struct FileIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let kind: mode_t

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        kind = info.st_mode & S_IFMT
    }

    var isDirectory: Bool { kind == S_IFDIR }

    /// Pipes, sockets and device files keep their names: another program may
    /// be using the path, and such entries are never shared with Windows.
    var isRenamable: Bool { kind == S_IFREG || kind == S_IFDIR || kind == S_IFLNK }
}

/// One entry of a folder, with whether the tool may rename it.
struct DirectoryEntry {
    let name: String
    let isRenamable: Bool
}

struct ConversionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func systemError(_ operation: String, code: Int32 = errno) -> ConversionError {
    ConversionError(message: "\(operation): \(String(cString: strerror(code)))")
}

func identity(at path: String) throws -> FileIdentity {
    var info = stat()
    guard path.withCString({ lstat($0, &info) }) == 0 else {
        throw systemError("Cannot inspect \(path)")
    }
    return FileIdentity(info)
}

func join(_ parent: String, _ name: String) -> String {
    parent == "/" ? "/" + name : parent + "/" + name
}

// A directory descriptor keeps both rename steps in the same directory even
// if another process moves its ancestors. Never pass names through NSURL's
// filesystem representation: use their original UTF-8 bytes.
final class Directory {
    let descriptor: Int32

    init(_ path: String) throws {
        descriptor = path.withCString { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard descriptor >= 0 else { throw systemError("Cannot open \(path)") }
    }

    deinit { Darwin.close(descriptor) }

    func identity() throws -> FileIdentity {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw systemError("Cannot inspect directory") }
        return FileIdentity(info)
    }

    /// Whether two names that differ only in letter case are different
    /// entries here. Unknown counts as not case-sensitive, the cautious answer
    /// for collision checks.
    var isCaseSensitive: Bool { fpathconf(descriptor, _PC_CASE_SENSITIVE) == 1 }

    func identity(of name: String) throws -> FileIdentity {
        var info = stat()
        guard name.withCString({ fstatat(descriptor, $0, &info, AT_SYMLINK_NOFOLLOW) }) == 0 else {
            throw systemError("Cannot inspect \(name)")
        }
        return FileIdentity(info)
    }

    func names() throws -> [String] { try entries().map(\.name) }

    func entries() throws -> [DirectoryEntry] {
        // openat creates an independent directory cursor; dup would share it.
        let copy = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0 else { throw systemError("Cannot read directory") }
        guard let stream = fdopendir(copy) else {
            let failure = systemError("Cannot read directory")
            Darwin.close(copy)
            throw failure
        }
        defer { closedir(stream) }
        var entries: [DirectoryEntry] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw systemError("Cannot finish reading directory") }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(validatingUTF8: $0)
                }
            }
            guard let name else {
                throw ConversionError(message: "Directory contains a filename that is not valid UTF-8")
            }
            if name == "." || name == ".." { continue }
            let isRenamable: Bool
            switch Int32(entry.pointee.d_type) {
            case DT_REG, DT_DIR, DT_LNK: isRenamable = true
            // Some disks do not report the type here. An entry that cannot be
            // inspected counts as renamable, which blocks more, never less.
            case DT_UNKNOWN: isRenamable = (try? identity(of: name))?.isRenamable ?? true
            default: isRenamable = false
            }
            entries.append(DirectoryEntry(name: name, isRenamable: isRenamable))
        }
        return entries.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
    }

    func renameExclusively(_ source: String, to destination: String) throws {
        let result = source.withCString { old in
            destination.withCString { new in
                renameatx_np(descriptor, old, descriptor, new, UInt32(RENAME_EXCL))
            }
        }
        guard result == 0 else {
            let code = errno
            if code == ENOTSUP || code == EINVAL {
                throw ConversionError(message: "The disk does not support safe, non-overwriting renames (\(String(cString: strerror(code))))")
            }
            throw systemError("Cannot rename \(source) to \(destination)", code: code)
        }
    }
}

func realPath(_ path: String) throws -> String {
    guard let pointer = path.withCString({ realpath($0, nil) }) else {
        throw systemError("Cannot resolve \(path)")
    }
    defer { free(pointer) }
    guard let resolved = String(validatingUTF8: pointer) else {
        throw ConversionError(message: "Path is not valid UTF-8")
    }
    return resolved
}

func resolvedInput(_ input: String) throws -> String {
    guard !input.isEmpty && !input.utf8.contains(0) else {
        throw ConversionError(message: "A path must be nonempty and cannot contain a NUL character")
    }
    let expanded = (input as NSString).expandingTildeInPath
    // The path is never simplified as text. The system resolves a symbolic
    // link before a following "..", and a missing folder before ".." is an
    // error, so removing "x/.." here could select a different entry.
    var scalars = (expanded.hasPrefix("/") ? expanded
                   : join(FileManager.default.currentDirectoryPath, expanded)).unicodeScalars
    while scalars.count > 1, scalars.last == "/" { scalars.removeLast() }
    var absolute = String(scalars)
    // The system itself looks the whole path up first. realpath below accepts
    // some paths the system rejects, such as a regular file followed by "..".
    _ = try identity(at: absolute)
    let last = (absolute as NSString).lastPathComponent
    if last == "." || last == ".." {
        // These name a folder itself; its real path gives the entry to rename.
        absolute = try realPath(absolute)
    }
    if absolute == "/" { return absolute }
    let requestedName = (absolute as NSString).lastPathComponent
    let actualParent = try realPath((absolute as NSString).deletingLastPathComponent)
    let directory = try Directory(actualParent)
    let requestedIdentity = try directory.identity(of: requestedName)
    let names = try directory.names()
    if let exact = names.first(where: { sameBytes($0, requestedName) }) {
        return join(actualParent, exact)
    }
    // Finder, shells, or callers may supply NFC even when the stored name is
    // NFD. Recover the actual spelling on normalization-insensitive disks.
    let aliases = names.filter { (try? directory.identity(of: $0)) == requestedIdentity }
    guard aliases.count == 1, let actualName = aliases.first else {
        throw ConversionError(message: "Cannot unambiguously identify the stored filename for \(input)")
    }
    return join(actualParent, actualName)
}
