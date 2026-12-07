import Foundation
import UniformTypeIdentifiers
import Darwin

struct FileItem {
    let url: URL
    let name: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date
    var isHidden: Bool { name.hasPrefix(".") }
    var isArchive: Bool { !isDirectory && url.pathExtension.lowercased() == "zip" }
}

struct TrashEntry: Codable {
    let id: String
    let originalPath: String
    let originalName: String
    let trashedAt: Date
    let storedName: String
    // On iOS bookmarks carry scope implicitly; macOS-only .withSecurityScope is NOT used.
    var scopeBookmark: Data? = nil
    var relativePath: String? = nil
    var wasExternal: Bool? = nil
    var url: URL {
        guard UUID(uuidString: id) != nil, storedName == "payload" else {
            return FileStore.shared.trashURL.appendingPathComponent(".invalid-entry")
        }
        return FileStore.shared.trashURL.appendingPathComponent(id, isDirectory: true)
            .appendingPathComponent(storedName)
    }
}

struct FolderBookmark: Codable {
    let id: String
    var name: String
    var data: Data
}

enum ClipboardMode { case copy, move }

struct StorageError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A committed destination must never be treated as an ordinary retryable source failure.
enum StorageSourceState: String {
    case retained             // No source deletion was attempted.
    case removed
    case removalIncomplete    // Recursive deletion may already have removed some children.
    case notApplicable
}

struct StorageCommittedWarning: LocalizedError {
    let source: URL?
    let destination: URL
    let sourceState: StorageSourceState
    var message: String
    var errorDescription: String? {
        let state: String
        switch sourceState {
        case .retained: state = "未删除原件"
        case .removed: state = "原件已移除"
        case .removalIncomplete: state = "原件移除未完成，可能只剩部分内容"
        case .notApplicable: state = "不涉及原件移除"
        }
        return "已提交到：\(destination.path)；\(state)。请勿重复粘贴。\n\(message)"
    }
}

/// Per-operation I/O seams allow deterministic failure tests without global mutable hooks.
struct StorageTransferIO {
    var rename: (URL, URL) -> Int32 = { source, destination in
        renamex_np(source.path, destination.path, UInt32(RENAME_EXCL))
    }
    var removeSource: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    var cleanupScratch: (StorageScratch) throws -> Void = { try $0.remove() }
}

struct FileOperationFailure {
    let url: URL
    let message: String
}

/// Successful URLs remain available even when a batch throws. Never retry an entire failed batch blindly.
struct FileBatchError: LocalizedError {
    let operation: String
    let completedURLs: [URL]
    let failures: [FileOperationFailure]
    var partialTrashEntries: [TrashEntry] = []
    var committedWarnings: [StorageCommittedWarning] = []
    var completedCount: Int { completedURLs.count }
    var failedCount: Int { failures.count }
    var errorDescription: String? {
        let details = failures.prefix(12).map { "\($0.url.lastPathComponent)：\($0.message)" }.joined(separator: "\n")
        let more = failures.count > 12 ? "\n另有 \(failures.count - 12) 项失败。" : ""
        let warnings = committedWarnings.prefix(12).map { $0.localizedDescription }.joined(separator: "\n")
        let warningMore = committedWarnings.count > 12 ? "\n另有 \(committedWarnings.count - 12) 项提交后警告。" : ""
        let warningText = warnings.isEmpty ? "" : "\n提交后警告 \(committedWarnings.count) 项（不应重试）：\n\(warnings)\(warningMore)"
        return "\(operation)：成功 \(completedCount) 项，失败 \(failedCount) 项。\n\(details)\(more)\(warningText)"
    }
}

/// Reference-counted by ownership, not by a Boolean on FileStore. A paste snapshot keeps its
/// scopes alive even if the UI replaces/clears the clipboard concurrently.
final class StorageAccessLease {
    private var active: [URL] = []
    init(_ urls: [URL]) {
        var seen = Set<String>()
        for url in urls where url.isFileURL && seen.insert(url.standardizedFileURL.path).inserted {
            if url.startAccessingSecurityScopedResource() { active.append(url) }
        }
    }
    deinit { active.reversed().forEach { $0.stopAccessingSecurityScopedResource() } }
}

private final class StorageClipboard {
    let id = UUID()
    let urls: [URL]
    let mode: ClipboardMode
    let scope: URL?
    let lease: StorageAccessLease
    init(urls: [URL], mode: ClipboardMode, scope: URL?) {
        self.urls = urls
        self.mode = mode
        self.scope = scope
        lease = StorageAccessLease((scope.map { [$0] } ?? []) + urls)
    }
}

struct StorageNode {
    let isDirectory: Bool
    let size: Int64
    let modified: Date
    let device: UInt64
    let inode: UInt64
    let seconds: Int64
    let nanoseconds: Int64
    func sameIdentity(as other: StorageNode) -> Bool { device == other.device && inode == other.inode }
    func unchanged(from other: StorageNode) -> Bool {
        sameIdentity(as: other) && size == other.size && seconds == other.seconds && nanoseconds == other.nanoseconds
    }
}

/// Shared low-level helpers. No helper deletes or replaces a pre-existing destination.
enum StorageIO {
    static let fm = FileManager.default
    static let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:<>\"|?*"))

    static func failure(_ operation: String, _ url: URL, code: Int32 = errno) -> StorageError {
        StorageError("\(operation)失败（\(url.lastPathComponent)）：\(String(cString: strerror(code))) [\(code)]")
    }

    static func normalized(_ url: URL) -> URL { url.standardizedFileURL }
    static func canonical(_ url: URL) -> URL { normalized(url).resolvingSymlinksInPath() }
    static func contains(_ parent: URL, _ child: URL, includingSelf: Bool = true) -> Bool {
        // Conservative on case-sensitive providers; APFS commonly aliases case and Unicode forms.
        let a = canonical(parent).path.precomposedStringWithCanonicalMapping.lowercased()
        let b = canonical(child).path.precomposedStringWithCanonicalMapping.lowercased()
        return (includingSelf && a == b) || b.hasPrefix(a == "/" ? "/" : a + "/")
    }

    static func validName(_ value: String) throws -> String {
        let name = value.precomposedStringWithCanonicalMapping
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 240,
              name.rangeOfCharacter(from: forbidden) == nil,
              name == name.trimmingCharacters(in: .whitespacesAndNewlines), !name.hasSuffix(".") else {
            throw StorageError("名称无效：不得为空、以空白或点结尾、超过 240 字节，或包含路径分隔符、控制字符及 :<>\"|?*。")
        }
        return name
    }

    static func suggestedName(_ value: String) -> String {
        var result = String(String.UnicodeScalarView(value.precomposedStringWithCanonicalMapping.unicodeScalars.map {
            forbidden.contains($0) ? UnicodeScalar(95)! : $0
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasSuffix(".") { result.removeLast() }
        if result.isEmpty || result == "." || result == ".." { result = "未命名" }
        return shortenedName(result, maximumBytes: 220)
    }

    /// Reserve byte budgets by shortening the stem, not a normal extension such as .zip.
    private static func shortenedName(_ value: String, maximumBytes: Int) -> String {
        guard value.utf8.count > maximumBytes else { return value }
        let ext = (value as NSString).pathExtension
        let ending = ext.isEmpty ? "" : "." + ext
        if !ending.isEmpty && ending.utf8.count < maximumBytes {
            var stem = (value as NSString).deletingPathExtension
            let budget = maximumBytes - ending.utf8.count
            while stem.utf8.count > budget { stem.removeLast() }
            if stem.isEmpty { stem = "_" }
            return stem + ending
        }
        // An extension alone can itself exceed the filesystem budget; it cannot be kept whole.
        var result = value
        while result.utf8.count > maximumBytes { result.removeLast() }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasSuffix(".") { result.removeLast() }
        return result.isEmpty ? "_" : result
    }

    static func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 // Includes dangling symlinks, unlike fileExists(atPath:).
    }

    static func rawNode(_ url: URL) throws -> StorageNode {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { throw failure("读取属性", url) }
        let type = st.st_mode & mode_t(S_IFMT)
        guard type != mode_t(S_IFLNK) else { throw StorageError("不允许符号链接：\(url.path)") }
        guard type == mode_t(S_IFDIR) || type == mode_t(S_IFREG) else {
            throw StorageError("不支持特殊文件（设备、套接字或管道）：\(url.path)")
        }
        return StorageNode(isDirectory: type == mode_t(S_IFDIR), size: Int64(st.st_size),
                           modified: Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000),
                           device: UInt64(truncatingIfNeeded: st.st_dev), inode: UInt64(st.st_ino),
                           seconds: Int64(st.st_mtimespec.tv_sec), nanoseconds: Int64(st.st_mtimespec.tv_nsec))
    }

    /// Reject symlinks in *every* component. /var and /tmp are OS-owned iOS aliases, not user links.
    @discardableResult static func checked(_ url: URL, directory: Bool? = nil) throws -> StorageNode {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              !url.path.contains("\0") else { throw StorageError("只支持本地文件 URL。") }
        let normalized = normalized(url)
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for part in normalized.pathComponents.dropFirst() {
            current.appendPathComponent(part)
            if current.path == "/var" || current.path == "/tmp" { continue }
            _ = try rawNode(current)
        }
        let node = try rawNode(normalized)
        if let directory = directory, node.isDirectory != directory {
            throw StorageError(directory ? "目标不是文件夹：\(url.path)" : "目标不是普通文件：\(url.path)")
        }
        return node
    }

    static func unique(in folder: URL, name: String) -> URL {
        let safe = suggestedName(name)
        let ext = (safe as NSString).pathExtension
        let stem = ext.isEmpty ? safe : (safe as NSString).deletingPathExtension
        for index in 1...10_000 {
            let suffix = index == 1 ? "" : " (\(index))"
            let candidate = folder.appendingPathComponent(stem + suffix + (ext.isEmpty ? "" : "." + ext))
            if !exists(candidate) { return candidate }
        }
        let prefix = UUID().uuidString + "-"
        return folder.appendingPathComponent(prefix + shortenedName(safe, maximumBytes: 240 - prefix.utf8.count))
    }

    static func makeDirectory(_ url: URL) throws {
        _ = try checked(url.deletingLastPathComponent(), directory: true)
        guard mkdir(url.path, mode_t(0o700)) == 0 else { throw failure("创建文件夹", url) }
    }

    /// Atomic no-clobber rename on Darwin/iOS. Unlike rename()/replaceItem, RENAME_EXCL never overwrites.
    static func renameExclusive(_ source: URL, _ destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw failure("移动", destination)
        }
    }

    static func promote(_ source: URL, into folder: URL, name: String) throws -> URL {
        for _ in 0..<100 {
            let destination = unique(in: folder, name: name)
            if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
            let code = errno
            if code != EEXIST { throw failure("提交文件", destination, code: code) }
        }
        throw StorageError("目标名称持续发生冲突，请稍后重试。")
    }

    static func openRead(_ url: URL, expected: StorageNode? = nil) throws -> Int32 {
        _ = try checked(url, directory: false)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw failure("打开文件", url) }
        var st = stat()
        if fstat(fd, &st) != 0 || (st.st_mode & mode_t(S_IFMT)) != mode_t(S_IFREG) {
            close(fd); throw StorageError("文件在打开时发生变化：\(url.path)")
        }
        if let expected = expected,
           expected.device != UInt64(truncatingIfNeeded: st.st_dev) || expected.inode != UInt64(st.st_ino) || expected.size != Int64(st.st_size) {
            close(fd); throw StorageError("文件在读取前发生变化：\(url.path)")
        }
        return fd
    }

    static func openNew(_ url: URL) throws -> Int32 {
        _ = try checked(url.deletingLastPathComponent(), directory: true)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw failure("创建文件", url) }
        return fd
    }

    static func read(_ fd: Int32, offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, count >= 0, count <= 16 * 1024 * 1024 else { throw StorageError("无效的读取范围。") }
        var data = Data(count: count)
        var done = 0
        while done < count {
            let n = data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Int in
                Darwin.pread(fd, bytes.baseAddress!.advanced(by: done), count - done, off_t(offset + Int64(done)))
            }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw StorageError("文件被截断或读取失败。") }
            done += n
        }
        return data
    }

    static func write(_ data: Data, to fd: Int32) throws {
        var done = 0
        while done < data.count {
            let n = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int in
                Darwin.write(fd, bytes.baseAddress!.advanced(by: done), data.count - done)
            }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw StorageError("写入失败（可能存储空间不足）：\(String(cString: strerror(errno)))") }
            done += n
        }
    }

    static func selection(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        let unique = urls.map(normalized).filter { seen.insert($0.path).inserted }
        // Selecting a directory and its child must never perform a second destructive operation on that child.
        return unique.filter { child in
            !unique.contains { parent in
                parent.path != child.path && child.path.hasPrefix(parent.path + "/")
            }
        }
    }
}

/// Only these UUID directories are ever recursively cleaned up. Identity checks prevent accidentally
/// deleting a replacement directory supplied by a non-cooperating file provider.
final class StorageScratch {
    let url: URL
    private let identity: StorageNode
    init(in folder: URL) throws {
        url = folder.appendingPathComponent(".ntonia-stage-" + UUID().uuidString, isDirectory: true)
        try StorageIO.makeDirectory(url)
        identity = try StorageIO.checked(url, directory: true)
    }
    func remove() throws {
        guard StorageIO.exists(url) else { return }
        guard try StorageIO.checked(url, directory: true).sameIdentity(as: identity) else {
            throw StorageError("暂存目录已被其他操作替换，未清理：\(url.path)")
        }
        try FileManager.default.removeItem(at: url)
    }
    func run<T>(committedSource: URL? = nil, sourceState: StorageSourceState = .notApplicable,
                cleanup: ((StorageScratch) throws -> Void)? = nil, _ body: (URL) throws -> T) throws -> T {
        func clean() throws {
            if let cleanup = cleanup { try cleanup(self) }
            else { try remove() }
        }
        let result: T
        do { result = try body(url) }
        catch {
            let original = error
            do { try clean() }
            catch {
                if var warning = original as? StorageCommittedWarning {
                    warning.message += "\n暂存清理失败：\(url.path)；\(error.localizedDescription)"
                    throw warning
                }
                throw StorageError("\(original.localizedDescription)\n暂存清理失败：\(url.path)；\(error.localizedDescription)")
            }
            throw original
        }
        do { try clean() }
        catch {
            let message = "暂存目录清理失败：\(url.path)；\(error.localizedDescription)"
            if let destination = result as? URL {
                throw StorageCommittedWarning(source: committedSource, destination: destination,
                                              sourceState: sourceState, message: message)
            }
            throw StorageError("操作已提交，但\(message)")
        }
        return result
    }
}

enum StorageCoordinator {
    static func read<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { actual in
            result = Result { try body(actual) }
        }
        if let result = result { return try result.get() }
        if let error = coordinationError { throw error }
        throw StorageError("文件协调失败，未执行读取。")
    }
    static func write<T>(_ url: URL, options: NSFileCoordinator.WritingOptions = [], _ body: (URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(writingItemAt: url, options: options, error: &coordinationError) { actual in
            result = Result { try body(actual) }
        }
        if let result = result { return try result.get() }
        if let error = coordinationError { throw error }
        throw StorageError("文件协调失败，未执行写入。")
    }
    static func transfer<T>(_ source: URL, folder: URL, moving: Bool,
                            _ body: (URL, URL, NSFileCoordinator) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<T, Error>?
        if moving {
            coordinator.coordinate(writingItemAt: source, options: .forMoving,
                                   writingItemAt: folder, options: [], error: &coordinationError) { a, b in
                result = Result { try body(a, b, coordinator) }
            }
        } else {
            coordinator.coordinate(readingItemAt: source, options: .withoutChanges,
                                   writingItemAt: folder, options: [], error: &coordinationError) { a, b in
                result = Result { try body(a, b, coordinator) }
            }
        }
        if let result = result { return try result.get() }
        if let error = coordinationError { throw error }
        throw StorageError("文件协调失败，未执行传输。")
    }
}

extension StorageIO {
    /// Streaming copy, with no links, special nodes, replacement or directory merging.
    /// A caller must pass an unoccupied path inside its own scratch directory.
    static func copyTree(_ source: URL, to destination: URL, maximumBytes: Int64 = .max) throws {
        var count = 0
        var bytes: Int64 = 0
        func copy(_ src: URL, _ dst: URL, depth: Int) throws {
            count += 1
            guard depth <= 128, count <= 200_000 else { throw StorageError("目录过深或文件数量超过 200,000。") }
            let before = try checked(src)
            if before.isDirectory {
                try makeDirectory(dst)
                let children = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil, options: [])
                for child in children { try copy(child, dst.appendingPathComponent(child.lastPathComponent), depth: depth + 1) }
            } else {
                guard before.size >= 0, before.size <= maximumBytes - bytes else { throw StorageError("文件总大小超过允许上限。") }
                bytes += before.size
                let input = try openRead(src, expected: before)
                defer { close(input) }
                let output = try openNew(dst)
                defer { close(output) }
                var position: Int64 = 0
                while position < before.size {
                    let chunk = try read(input, offset: position, count: Int(min(128 * 1024, before.size - position)))
                    try write(chunk, to: output)
                    position += Int64(chunk.count)
                }
                guard fsync(output) == 0 else { throw failure("同步文件", dst) }
            }
            guard try checked(src).unchanged(from: before) else { throw StorageError("源文件在操作中发生变化，已取消：\(src.path)") }
            try fm.setAttributes([.modificationDate: before.modified], ofItemAtPath: dst.path)
        }
        try copy(source, destination, depth: 0)
    }

    /// Data-only fallback moves cannot preserve xattrs/resource forks, ACLs or BSD flags.
    /// A failed/unsupported metadata query is not evidence that metadata is absent: fail closed.
    static func requireNoExtendedMetadata(_ url: URL) throws {
        _ = try checked(url)
        let size = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { throw failure("检查扩展属性（原件已保留）", url) }
        guard size == 0 else {
            throw StorageError("跨卷移动无法保全扩展属性或资源叉，原件已保留：\(url.path)")
        }
        // COPYFILE_CHECK only inspects; a nil destination is valid and nothing is copied.
        let acl = copyfile(url.path, nil, nil, copyfile_flags_t(COPYFILE_CHECK | COPYFILE_ACL | COPYFILE_NOFOLLOW_SRC))
        guard acl >= 0 else { throw failure("检查访问控制元数据（原件已保留）", url) }
        var attributes = stat()
        guard lstat(url.path, &attributes) == 0 else { throw failure("检查文件标志（原件已保留）", url) }
        guard acl == 0, attributes.st_flags == 0 else {
            throw StorageError("跨卷移动无法保全访问控制或文件标志，原件已保留：\(url.path)")
        }
    }

    static func inspectTree(_ root: URL, rejectingExtendedAttributes: Bool = false) throws {
        var count = 0
        func visit(_ url: URL, _ depth: Int) throws {
            count += 1
            guard depth <= 128, count <= 200_000 else { throw StorageError("目录过深或文件数量超过 200,000。") }
            if rejectingExtendedAttributes { try requireNoExtendedMetadata(url) }
            if try checked(url).isDirectory {
                for child in try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: []) {
                    try visit(child, depth + 1)
                }
            }
        }
        try visit(root, 0)
    }

    /// A cross-volume move must not delete source edits made after an earlier child was copied.
    /// Compare names and streamed bytes again while still inside the coordinated write access.
    static func verifyCopy(_ source: URL, _ destination: URL) throws {
        func compare(_ a: URL, _ b: URL, depth: Int) throws {
            guard depth <= 128 else { throw StorageError("目录层级超过安全上限。") }
            let first = try checked(a), second = try checked(b)
            guard first.isDirectory == second.isDirectory else { throw StorageError("副本类型验证失败。") }
            if first.isDirectory {
                let names = try fm.contentsOfDirectory(atPath: a.path)
                let copiedNames = try fm.contentsOfDirectory(atPath: b.path)
                guard Set(names) == Set(copiedNames) else { throw StorageError("源目录内容已改变，保留源目录。") }
                for name in names { try compare(a.appendingPathComponent(name), b.appendingPathComponent(name), depth: depth + 1) }
            } else {
                guard first.size >= 0, first.size == second.size else { throw StorageError("源文件大小已改变，保留源文件。") }
                let input = try openRead(a, expected: first)
                defer { close(input) }
                let output = try openRead(b, expected: second)
                defer { close(output) }
                var position: Int64 = 0
                while position < first.size {
                    let size = Int(min(128 * 1024, first.size - position))
                    let original = try read(input, offset: position, count: size)
                    let copy = try read(output, offset: position, count: size)
                    guard original == copy else { throw StorageError("源文件内容已改变，保留源文件。") }
                    position += Int64(size)
                }
            }
            guard try checked(a).unchanged(from: first), try checked(b).unchanged(from: second) else {
                throw StorageError("验证时文件发生变化，保留源项目。")
            }
        }
        try compare(source, destination, depth: 0)
    }

    static func transferItem(_ source: URL, into folder: URL, name: String, moving: Bool,
                             coordinator: NSFileCoordinator, io: StorageTransferIO = StorageTransferIO()) throws -> URL {
        let node = try checked(source)
        _ = try checked(folder, directory: true)
        if node.isDirectory && contains(source, folder) { throw StorageError("不能把文件夹放入自身或其子文件夹。") }
        if moving && canonical(source.deletingLastPathComponent()) == canonical(folder) { return source }
        if moving {
            try inspectTree(source)
            // A direct rename is atomic. EXDEV is the only reason to fall back to copy-then-delete.
            for _ in 0..<100 {
                let destination = unique(in: folder, name: name)
                coordinator.item(at: source, willMoveTo: destination)
                if io.rename(source, destination) == 0 {
                    coordinator.item(at: source, didMoveTo: destination)
                    return destination
                }
                let code = errno
                if code == EEXIST { continue }
                if code == EXDEV { break }
                throw failure("移动", destination, code: code)
            }
        }
        if moving { try inspectTree(source, rejectingExtendedAttributes: true) }
        let scratch = try StorageScratch(in: folder)
        return try scratch.run(committedSource: source, sourceState: moving ? .removed : .retained,
                               cleanup: io.cleanupScratch) { stage in
            let payload = stage.appendingPathComponent("payload")
            try copyTree(source, to: payload)
            let destination = try promote(payload, into: folder, name: name)
            if moving {
                var sourceState = StorageSourceState.retained
                do {
                    // Only remove the original after a verified copy; check metadata again because
                    // adding an xattr need not change file size or modification time.
                    try verifyCopy(source, destination)
                    try inspectTree(source, rejectingExtendedAttributes: true)
                    guard try checked(source).unchanged(from: node) else { throw StorageError("源项目已改变，未删除源项目。") }
                    sourceState = .removalIncomplete
                    try io.removeSource(source)
                    coordinator.item(at: source, didMoveTo: destination)
                } catch {
                    throw StorageCommittedWarning(source: source, destination: destination,
                                                  sourceState: sourceState, message: error.localizedDescription)
                }
            }
            return destination
        }
    }
}

final class FileStore {
    static let shared = FileStore()
    let documentsURL: URL
    let trashURL: URL
    private let supportURL: URL
    private let bookmarkFile: URL
    private let operationLock = NSRecursiveLock()
    private let stateLock = NSLock()
    private var clipboard: StorageClipboard?
    private var savedBookmarks: [FolderBookmark] = []
    private var bookmarkLoadError: Error?
    private var bookmarkError: Error?
    private(set) var lastBookmarkError: Error? {
        get { stateLock.lock(); defer { stateLock.unlock() }; return bookmarkError }
        set { stateLock.lock(); bookmarkError = newValue; stateLock.unlock() }
    }

    private init() {
        let fm = FileManager.default
        documentsURL = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        supportURL = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        trashURL = supportURL.appendingPathComponent("Trash", isDirectory: true)
        bookmarkFile = supportURL.appendingPathComponent("NtoniaFolderBookmarks.json")
        if StorageIO.exists(bookmarkFile) {
            do {
                _ = try StorageIO.checked(bookmarkFile, directory: false)
                let attrs = try fm.attributesOfItem(atPath: bookmarkFile.path)
                guard (attrs[.size] as? NSNumber)?.intValue ?? 0 <= 4 * 1024 * 1024 else { throw StorageError("书签文件过大。") }
                savedBookmarks = try JSONDecoder().decode([FolderBookmark].self, from: Data(contentsOf: bookmarkFile))
            } catch { bookmarkLoadError = error; lastBookmarkError = error }
        }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        operationLock.lock(); defer { operationLock.unlock() }
        return try body()
    }
    private func setup() throws {
        let fm = FileManager.default
        // Only app-owned system directories may be created with intermediates.
        for directory in [documentsURL, supportURL, trashURL] {
            if !StorageIO.exists(directory) { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
            _ = try StorageIO.checked(directory, directory: true)
        }
    }
    var clipboardURLs: [URL] { stateLock.lock(); defer { stateLock.unlock() }; return clipboard?.urls ?? [] }
    var clipboardMode: ClipboardMode { stateLock.lock(); defer { stateLock.unlock() }; return clipboard?.mode ?? .copy }
    var hasClipboard: Bool { !clipboardURLs.isEmpty }
    func clearClipboard() { stateLock.lock(); let old = clipboard; clipboard = nil; stateLock.unlock(); withExtendedLifetime(old) {} }

    func list(_ folder: URL, showHidden: Bool = false) throws -> [FileItem] {
        let lease = StorageAccessLease([folder]); defer { withExtendedLifetime(lease) {} }
        return try StorageCoordinator.read(folder) { actual in
            _ = try StorageIO.checked(actual, directory: true)
            let urls = try FileManager.default.contentsOfDirectory(at: actual,
                includingPropertiesForKeys: [.isHiddenKey], options: [])
            var items: [FileItem] = [], failures: [FileOperationFailure] = []
            for url in urls {
                if !showHidden && (url.lastPathComponent.hasPrefix(".") || (try? url.resourceValues(forKeys: [.isHiddenKey]).isHidden) == true) { continue }
                do {
                    // Unsupported nodes are intentionally omitted, not a failure of the whole listing.
                    var attributes = stat()
                    if lstat(url.path, &attributes) == 0 {
                        let kind = attributes.st_mode & mode_t(S_IFMT)
                        if kind != mode_t(S_IFDIR) && kind != mode_t(S_IFREG) { continue }
                    }
                    let node = try StorageIO.checked(url)
                    items.append(FileItem(url: url, name: url.lastPathComponent, isDirectory: node.isDirectory,
                                          size: node.isDirectory ? 0 : node.size, modified: node.modified))
                } catch { failures.append(FileOperationFailure(url: url, message: error.localizedDescription)) }
            }
            if !failures.isEmpty {
                throw FileBatchError(operation: "读取目录（链接和特殊文件不予展示）", completedURLs: items.map(\.url), failures: failures)
            }
            return items.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }

    func uniqueURL(in folder: URL, name: String) -> URL { StorageIO.unique(in: folder, name: name) }

    func createFolder(in folder: URL, name: String) throws {
        let name = try StorageIO.validName(name)
        let lease = StorageAccessLease([folder]); defer { withExtendedLifetime(lease) {} }
        try locked { try StorageCoordinator.write(folder) { actual in
            _ = try StorageIO.checked(actual, directory: true)
            try StorageIO.makeDirectory(actual.appendingPathComponent(name, isDirectory: true))
        } }
    }

    func createText(in folder: URL, name: String) throws -> URL {
        let name = try StorageIO.validName(name)
        let lease = StorageAccessLease([folder]); defer { withExtendedLifetime(lease) {} }
        return try locked { try StorageCoordinator.write(folder) { actual in
            let destination = actual.appendingPathComponent(name)
            let fd = try StorageIO.openNew(destination)
            close(fd)
            return destination
        } }
    }

    func rename(_ url: URL, to name: String) throws {
        let name = try StorageIO.validName(name)
        let lease = StorageAccessLease([url]); defer { withExtendedLifetime(lease) {} }
        try locked { try StorageCoordinator.transfer(url, folder: url.deletingLastPathComponent(), moving: true) { actual, parent, coordinator in
            try protectRoot(actual)
            _ = try StorageIO.checked(actual)
            let destination = parent.appendingPathComponent(name)
            if destination.standardizedFileURL == actual.standardizedFileURL { return }
            coordinator.item(at: actual, willMoveTo: destination)
            try StorageIO.renameExclusive(actual, destination)
            coordinator.item(at: actual, didMoveTo: destination)
        } }
    }

    func setClipboard(_ urls: [URL], mode: ClipboardMode, scope: URL?) {
        let next = StorageClipboard(urls: StorageIO.selection(urls), mode: mode, scope: scope)
        stateLock.lock(); let previous = clipboard; clipboard = next; stateLock.unlock()
        withExtendedLifetime(previous) {}
    }

    func paste(into folder: URL) throws -> [URL] {
        try paste(into: folder, io: StorageTransferIO())
    }

    /// The explicit I/O value is local to this operation; normal callers use paste(into:).
    func paste(into folder: URL, io: StorageTransferIO) throws -> [URL] {
        stateLock.lock(); let snapshot = clipboard; stateLock.unlock()
        guard let snapshot = snapshot else { throw StorageError("剪贴板为空。") }
        defer { withExtendedLifetime(snapshot) {} }
        let destinationLease = StorageAccessLease([folder]); defer { withExtendedLifetime(destinationLease) {} }
        return try locked {
            var completed: [URL] = [], failures: [FileOperationFailure] = [], retry: [URL] = []
            var warnings: [StorageCommittedWarning] = []
            for source in snapshot.urls {
                do {
                    if snapshot.mode == .move { try protectRoot(source) }
                    let output = try StorageCoordinator.transfer(source, folder: folder, moving: snapshot.mode == .move) { a, b, coordinator in
                        try StorageIO.transferItem(a, into: b, name: source.lastPathComponent,
                                                   moving: snapshot.mode == .move, coordinator: coordinator, io: io)
                    }
                    completed.append(output)
                } catch let warning as StorageCommittedWarning {
                    warnings.append(warning)
                    if snapshot.mode == .copy || warning.sourceState == .removed {
                        completed.append(warning.destination)
                    }
                    // A committed copy may accompany an incomplete recursive source deletion.
                    // Never retry that source automatically, even if it still exists.
                } catch { retry.append(source); failures.append(FileOperationFailure(url: source, message: error.localizedDescription)) }
            }
            if snapshot.mode == .move {
                let next = retry.isEmpty ? nil : StorageClipboard(urls: retry, mode: .move, scope: snapshot.scope)
                stateLock.lock()
                if clipboard?.id == snapshot.id { clipboard = next }
                stateLock.unlock()
            }
            if !failures.isEmpty || !warnings.isEmpty {
                throw FileBatchError(operation: "粘贴", completedURLs: completed, failures: failures,
                                     committedWarnings: warnings)
            }
            return completed
        }
    }

    func importFiles(_ urls: [URL], into folder: URL) throws -> [URL] {
        let sources = StorageIO.selection(urls)
        let lease = StorageAccessLease(sources + [folder]); defer { withExtendedLifetime(lease) {} }
        return try locked {
            var completed: [URL] = [], failures: [FileOperationFailure] = []
            var warnings: [StorageCommittedWarning] = []
            for source in sources {
                do {
                    completed.append(try StorageCoordinator.transfer(source, folder: folder, moving: false) { a, b, coordinator in
                        try StorageIO.transferItem(a, into: b, name: source.lastPathComponent, moving: false, coordinator: coordinator)
                    })
                } catch let warning as StorageCommittedWarning {
                    completed.append(warning.destination)
                    warnings.append(warning)
                } catch { failures.append(FileOperationFailure(url: source, message: error.localizedDescription)) }
            }
            if !failures.isEmpty || !warnings.isEmpty {
                throw FileBatchError(operation: "导入", completedURLs: completed, failures: failures,
                                     committedWarnings: warnings)
            }
            return completed
        }
    }

    private func protectRoot(_ url: URL) throws {
        if StorageIO.contains(url, documentsURL) || StorageIO.contains(url, supportURL) || StorageIO.contains(trashURL, url) {
            throw StorageError("不允许移动、重命名或回收应用根目录及内部回收站。")
        }
        for bookmark in savedBookmarks {
            if let root = try? resolveData(bookmark.data).0, StorageIO.canonical(root) == StorageIO.canonical(url) {
                throw StorageError("不能移动已授权位置的根文件夹。")
            }
        }
    }

    private func resolveData(_ data: Data) throws -> (URL, Bool) {
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard url.isFileURL else { throw StorageError("书签不是本地文件位置。") }
        return (url, stale)
    }

    private func scopeInfo(for source: URL) -> (Data?, String?, Bool) {
        if StorageIO.contains(documentsURL, source) { return (nil, nil, false) }
        stateLock.lock(); let current = clipboard; stateLock.unlock()
        var roots: [URL] = []
        if let root = current?.scope, StorageIO.contains(root, source) { roots.append(root) }
        for bookmark in savedBookmarks {
            if let root = try? resolveData(bookmark.data).0, StorageIO.contains(root, source) { roots.append(root) }
        }
        roots.append(source.deletingLastPathComponent())
        for root in roots where StorageIO.contains(root, source) {
            let lease = StorageAccessLease([root]); defer { withExtendedLifetime(lease) {} }
            if let data = try? root.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil) {
                let components = StorageIO.canonical(source).pathComponents.dropFirst(StorageIO.canonical(root).pathComponents.count)
                return (data, components.joined(separator: "/"), true)
            }
        }
        return (nil, nil, true)
    }

    private func writeNewMetadata(_ entry: TrashEntry, box: URL) throws {
        let data = try JSONEncoder().encode(entry)
        let file = box.appendingPathComponent("entry.json")
        let fd = try StorageIO.openNew(file)
        defer { close(fd) }
        try StorageIO.write(data, to: fd)
        guard fsync(fd) == 0 else { throw StorageIO.failure("保存回收站记录", file) }
    }

    private func readEntry(box: URL) throws -> TrashEntry {
        _ = try StorageIO.checked(box, directory: true)
        let metadata = box.appendingPathComponent("entry.json")
        let node = try StorageIO.checked(metadata, directory: false)
        guard node.size <= 256 * 1024 else { throw StorageError("回收站记录异常过大。") }
        let entry = try JSONDecoder().decode(TrashEntry.self, from: Data(contentsOf: metadata))
        guard entry.id == box.lastPathComponent, UUID(uuidString: entry.id) != nil,
              entry.storedName == "payload", entry.originalPath.hasPrefix("/") else {
            throw StorageError("回收站记录不合法，未操作其内容。")
        }
        return entry
    }

    private func verified(_ entry: TrashEntry) throws -> (TrashEntry, URL) {
        guard UUID(uuidString: entry.id) != nil else { throw StorageError("回收站条目标识无效。") }
        let box = trashURL.appendingPathComponent(entry.id, isDirectory: true)
        let disk = try readEntry(box: box)
        guard disk.id == entry.id, disk.originalPath == entry.originalPath,
              disk.storedName == entry.storedName else { throw StorageError("回收站记录已变化，请刷新后重试。") }
        return (disk, box)
    }

    func moveToTrash(_ urls: [URL]) throws {
        let sources = StorageIO.selection(urls)
        let lease = StorageAccessLease(sources); defer { withExtendedLifetime(lease) {} }
        try locked {
            try setup()
            var completed: [URL] = [], failures: [FileOperationFailure] = []
            var warnings: [StorageCommittedWarning] = []
            for source in sources {
                do {
                    try protectRoot(source)
                    _ = try StorageIO.checked(source)
                    let info = scopeInfo(for: source)
                    let entry = TrashEntry(id: UUID().uuidString, originalPath: source.path,
                        originalName: source.lastPathComponent, trashedAt: Date(), storedName: "payload",
                        scopeBookmark: info.0, relativePath: info.1, wasExternal: info.2)
                    let box = trashURL.appendingPathComponent(entry.id, isDirectory: true)
                    try StorageIO.makeDirectory(box)
                    do { try writeNewMetadata(entry, box: box) }
                    catch {
                        let original = error
                        do { try FileManager.default.removeItem(at: box) }
                        catch { throw StorageError("原文件未改动；记录写入失败：\(original.localizedDescription)；空记录清理失败：\(box.path)") }
                        throw original
                    }
                    // Metadata is durable BEFORE any source rename/delete. On failure retain it for recovery.
                    let output = try StorageCoordinator.transfer(source, folder: box, moving: true) { a, b, coordinator in
                        try StorageIO.transferItem(a, into: b, name: "payload", moving: true, coordinator: coordinator)
                    }
                    guard output.lastPathComponent == "payload" else { throw StorageError("回收站目录发生冲突，文件已保留在：\(output.path)") }
                    completed.append(output)
                } catch let warning as StorageCommittedWarning {
                    warnings.append(warning)
                    if warning.sourceState == .removed { completed.append(warning.destination) }
                } catch { failures.append(FileOperationFailure(url: source, message: error.localizedDescription)) }
            }
            if !failures.isEmpty || !warnings.isEmpty {
                throw FileBatchError(operation: "移至回收站", completedURLs: completed, failures: failures,
                                     committedWarnings: warnings)
            }
        }
    }

    func trashEntries() throws -> [TrashEntry] {
        try locked {
            try setup()
            var entries: [TrashEntry] = [], failures: [FileOperationFailure] = []
            for box in try FileManager.default.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil, options: []) {
                do {
                    let entry = try readEntry(box: box)
                    // Pending metadata with no payload is intentionally not treated as a deletable original.
                    if StorageIO.exists(entry.url) { entries.append(entry) }
                } catch { failures.append(FileOperationFailure(url: box, message: error.localizedDescription)) }
            }
            entries.sort { $0.trashedAt > $1.trashedAt }
            if !failures.isEmpty {
                throw FileBatchError(operation: "读取回收站", completedURLs: entries.map(\.url), failures: failures, partialTrashEntries: entries)
            }
            return entries
        }
    }

    func restore(_ entry: TrashEntry) throws -> URL {
        try locked {
            try setup()
            let (disk, box) = try verified(entry)
            _ = try StorageIO.checked(disk.url)
            var target = documentsURL
            var externalLease: StorageAccessLease?
            if let data = disk.scopeBookmark, let relative = disk.relativePath {
                do {
                    let (root, _) = try resolveData(data)
                    externalLease = StorageAccessLease([root])
                    let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
                    guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains("\0") }) else {
                        throw StorageError("原位置的相对路径无效。")
                    }
                    let original = parts.reduce(root) { $0.appendingPathComponent(String($1)) }
                    let parent = original.deletingLastPathComponent()
                    guard StorageIO.contains(root, parent), !StorageIO.contains(trashURL, parent) else { throw StorageError("原位置越界。") }
                    _ = try StorageIO.checked(parent, directory: true)
                    if FileManager.default.isWritableFile(atPath: parent.path) { target = parent }
                } catch { externalLease = nil /* Original provider unavailable: recover into Documents. */ }
            } else if disk.wasExternal != true {
                let parent = URL(fileURLWithPath: disk.originalPath).deletingLastPathComponent()
                if StorageIO.contains(documentsURL, parent), (try? StorageIO.checked(parent, directory: true)) != nil {
                    target = parent
                }
            }
            defer { withExtendedLifetime(externalLease) {} }
            let output = try StorageCoordinator.transfer(disk.url, folder: target, moving: true) { a, b, coordinator in
                try StorageIO.transferItem(a, into: b, name: StorageIO.suggestedName(disk.originalName), moving: true, coordinator: coordinator)
            }
            do { try removeEmptyBox(box) }
            catch {
                throw StorageCommittedWarning(source: disk.url, destination: output, sourceState: .removed,
                                              message: "旧回收站记录清理失败：\(error.localizedDescription)")
            }
            return output
        }
    }

    private func removeEmptyBox(_ box: URL) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: box.path)
        guard names.allSatisfy({ $0 == "entry.json" }) else {
            throw StorageError("回收站目录仍有内容，已保留：\(box.path)")
        }
        let metadata = box.appendingPathComponent("entry.json")
        if StorageIO.exists(metadata) {
            _ = try StorageIO.checked(metadata, directory: false)
            try FileManager.default.removeItem(at: metadata)
        }
        guard rmdir(box.path) == 0 else { throw StorageIO.failure("清理回收站目录", box) }
    }

    func deleteForever(_ entries: [TrashEntry]) throws {
        try locked {
            try setup()
            var done: [URL] = [], failures: [FileOperationFailure] = [], seen = Set<String>()
            for entry in entries where seen.insert(entry.id).inserted {
                do {
                    let (disk, box) = try verified(entry)
                    try StorageCoordinator.write(disk.url, options: .forDeleting) { actual in
                        guard StorageIO.canonical(actual) == StorageIO.canonical(disk.url) else { throw StorageError("协调后的回收站路径发生变化。") }
                        try StorageIO.inspectTree(actual)
                        try FileManager.default.removeItem(at: actual)
                    }
                    try removeEmptyBox(box)
                    done.append(disk.url)
                } catch { failures.append(FileOperationFailure(url: entry.url, message: error.localizedDescription)) }
            }
            if !failures.isEmpty { throw FileBatchError(operation: "永久删除", completedURLs: done, failures: failures) }
        }
    }

    func emptyTrash() throws {
        try locked {
            var entries: [TrashEntry] = [], failures: [FileOperationFailure] = [], done: [URL] = []
            do { entries = try trashEntries() }
            catch let error as FileBatchError { entries = error.partialTrashEntries; failures += error.failures }
            for entry in entries {
                do { try deleteForever([entry]); done.append(entry.url) }
                catch { failures.append(FileOperationFailure(url: entry.url, message: error.localizedDescription)) }
            }
            // A crash before moving the original can leave a durable journal without payload.
            // Removing only such an empty box cannot delete the original user file.
            for box in try FileManager.default.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil, options: []) {
                guard let pending = try? readEntry(box: box), !StorageIO.exists(pending.url) else { continue }
                do { try removeEmptyBox(box) }
                catch { failures.append(FileOperationFailure(url: box, message: error.localizedDescription)) }
            }
            if !failures.isEmpty { throw FileBatchError(operation: "清空回收站", completedURLs: done, failures: failures) }
        }
    }

    func bookmarks() -> [FolderBookmark] {
        stateLock.lock(); defer { stateLock.unlock() }
        return savedBookmarks
    }

    private func saveBookmarks(_ values: [FolderBookmark]) throws {
        try setup()
        if let error = bookmarkLoadError { throw StorageError("现有书签未能读取，拒绝覆盖：\(error.localizedDescription)") }
        if StorageIO.exists(bookmarkFile) { _ = try StorageIO.checked(bookmarkFile, directory: false) }
        let data = try JSONEncoder().encode(values)
        // Atomic replacement is limited to this app's own metadata, never to a user's file.
        try data.write(to: bookmarkFile, options: .atomic)
        stateLock.lock()
        savedBookmarks = values
        stateLock.unlock()
        lastBookmarkError = nil
    }

    func addBookmark(_ url: URL) throws {
        let lease = StorageAccessLease([url]); defer { withExtendedLifetime(lease) {} }
        try locked {
            try StorageCoordinator.read(url) { actual in
                _ = try StorageIO.checked(actual, directory: true)
                let data = try actual.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
                var values = savedBookmarks
                if let index = values.firstIndex(where: { bookmark in
                    guard let existing = try? resolveData(bookmark.data).0 else { return false }
                    return StorageIO.canonical(existing) == StorageIO.canonical(actual)
                }) {
                    values[index].data = data
                    values[index].name = actual.lastPathComponent
                } else {
                    values.append(FolderBookmark(id: UUID().uuidString, name: actual.lastPathComponent, data: data))
                }
                do { try saveBookmarks(values) }
                catch { lastBookmarkError = error; throw error }
            }
        }
    }

    /// The contract's void remover records persistence failures instead of pretending to delete.
    /// Call removeBookmarkChecked when the caller needs to present a throwing error directly.
    func removeBookmark(id: String) {
        do { try removeBookmarkChecked(id: id) }
        catch { locked { lastBookmarkError = error } }
    }
    func removeBookmarkChecked(id: String) throws {
        try locked { try saveBookmarks(savedBookmarks.filter { $0.id != id }) }
    }

    func resolveBookmark(_ bookmark: FolderBookmark) throws -> URL {
        try locked {
            let (url, stale) = try resolveData(bookmark.data)
            let lease = StorageAccessLease([url]); defer { withExtendedLifetime(lease) {} }
            try StorageCoordinator.read(url) { actual in _ = try StorageIO.checked(actual, directory: true) }
            if stale, let index = savedBookmarks.firstIndex(where: { $0.id == bookmark.id }) {
                do {
                    var values = savedBookmarks
                    values[index].data = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
                    try saveBookmarks(values)
                } catch { lastBookmarkError = error /* Access still valid for this session. */ }
            }
            // Caller owns an access lease for its browser lifetime; this method never leaks a scope.
            return url
        }
    }
}
