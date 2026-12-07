import XCTest
import Darwin
@testable import NtoniaFiles

final class FileStoreTests: XCTestCase {
    private let store = FileStore.shared
    private var root: URL!
    override func setUpWithError() throws {
        root = store.documentsURL.appendingPathComponent("Unit-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        store.setClipboard([], mode: .copy, scope: nil)
        let entries = (try? store.trashEntries()) ?? []
        try? store.deleteForever(entries.filter { $0.originalPath.hasPrefix(root.path + "/") })
        try? FileManager.default.removeItem(at: root)
    }
    private func write(_ name: String, text: String = "hello 文件") throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }
    func testCreateRenameAndList() throws {
        try store.createFolder(in: root, name: "新文件夹")
        let file = try store.createText(in: root, name: "笔记.txt")
        try store.rename(file, to: "改名.txt")
        let names = try store.list(root).map(\.name)
        XCTAssertTrue(names.contains("新文件夹"))
        XCTAssertTrue(names.contains("改名.txt"))
        XCTAssertFalse(names.contains("笔记.txt"))
    }
    func testInvalidNameAndCollisionAreNonDestructive() throws {
        XCTAssertThrowsError(try store.createFolder(in: root, name: "../越界"))
        XCTAssertThrowsError(try store.createText(in: root, name: "."))
        let a = try write("a.txt", text: "A")
        let b = try write("b.txt", text: "B")
        XCTAssertThrowsError(try store.rename(a, to: "b.txt"))
        XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), "A")
        XCTAssertEqual(try String(contentsOf: b, encoding: .utf8), "B")
    }
    func testCopyKeepsSourceAndResolvesCollision() throws {
        let a = try write("copy.txt")
        try store.createFolder(in: root, name: "dest")
        let dest = root.appendingPathComponent("dest", isDirectory: true)
        store.setClipboard([a], mode: .copy, scope: nil)
        let first = try store.paste(into: dest)
        store.setClipboard([a], mode: .copy, scope: nil)
        let second = try store.paste(into: dest)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 1)
        XCTAssertNotEqual(first.first, second.first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
        XCTAssertEqual(try store.list(dest).count, 2)
    }
    func testMovePreservesBytesAndClearsClipboard() throws {
        let a = try write("move.txt", text: "moving 文件")
        try store.createFolder(in: root, name: "target")
        let target = root.appendingPathComponent("target", isDirectory: true)
        store.setClipboard([a], mode: .move, scope: nil)
        let moved = try XCTUnwrap(try store.paste(into: target).first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
        XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "moving 文件")
        XCTAssertFalse(store.hasClipboard)
    }
    func testHiddenFilesAreOptIn() throws {
        _ = try write(".hidden.txt")
        _ = try write("visible.txt")
        XCTAssertEqual(try store.list(root).map(\.name), ["visible.txt"])
        XCTAssertEqual(try store.list(root, showHidden: true).count, 2)
    }
    func testCannotMoveFolderIntoItsOwnDescendant() throws {
        try store.createFolder(in: root, name: "parent")
        let parent = root.appendingPathComponent("parent", isDirectory: true)
        let child = parent.appendingPathComponent("child", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        store.setClipboard([parent], mode: .move, scope: nil)
        XCTAssertThrowsError(try store.paste(into: child))
        XCTAssertTrue(FileManager.default.fileExists(atPath: parent.path))
    }
    func testRecycleAndRestoreWithoutOverwriting() throws {
        let file = try write("trash.txt", text: "old")
        try store.moveToTrash([file])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let entry = try XCTUnwrap(try store.trashEntries().first { $0.originalPath == file.path })
        _ = try write("trash.txt", text: "new")
        let restored = try store.restore(entry)
        XCTAssertNotEqual(restored, file)
        XCTAssertEqual(try String(contentsOf: restored, encoding: .utf8), "old")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
    }
    func testZIPRoundTrip() throws {
        let input = root.appendingPathComponent("input", isDirectory: true)
        let nested = input.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("ZIP round trip 文件".utf8).write(to: nested.appendingPathComponent("hello.txt"))
        let archive = try ArchiveService.shared.compress([input], into: root, name: "bundle.zip")
        let unpacked = try ArchiveService.shared.extract(archive, into: root)
        let output = unpacked.appendingPathComponent("input/nested/hello.txt")
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "ZIP round trip 文件")
    }
    private func forcedCopyIO() -> StorageTransferIO {
        var io = StorageTransferIO()
        // Exercise the real copy/verify/delete path without requiring an external volume.
        io.rename = { _, _ in errno = EXDEV; return -1 }
        return io
    }
    private func requireDataOnlyTree(_ url: URL) throws {
        // Check the environmental precondition independently of the production guard under test.
        func visit(_ item: URL) throws {
            let size = listxattr(item.path, nil, 0, XATTR_NOFOLLOW)
            guard size == 0 else { throw XCTSkip("此测试卷存在默认扩展属性或不支持查询，无法模拟 data-only 移动。") }
            let acl = copyfile(item.path, nil, nil, copyfile_flags_t(COPYFILE_CHECK | COPYFILE_ACL | COPYFILE_NOFOLLOW_SRC))
            var attributes = stat()
            guard acl == 0, lstat(item.path, &attributes) == 0, attributes.st_flags == 0 else {
                throw XCTSkip("此测试卷存在默认 ACL/文件标志或不支持元数据查询。")
            }
            if try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                for child in try FileManager.default.contentsOfDirectory(at: item, includingPropertiesForKeys: nil) {
                    try visit(child)
                }
            }
        }
        try visit(url)
    }
    private func setAttribute(_ value: Data, named name: String, at url: URL) throws {
        let result = value.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int32 in
            setxattr(url.path, name, bytes.baseAddress, value.count, 0, XATTR_NOFOLLOW)
        }
        if result != 0 {
            let code = errno
            if code == ENOTSUP || code == EPERM || code == EACCES || code == EINVAL || code == EROFS {
                throw XCTSkip("测试卷不支持写入扩展属性（\(code)）。")
            }
            throw StorageIO.failure("写入测试扩展属性", url, code: code)
        }
    }
    private func attribute(named name: String, at url: URL) throws -> Data {
        let size = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { throw StorageIO.failure("读取测试扩展属性", url) }
        var data = Data(count: size)
        let count = data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Int in
            getxattr(url.path, name, bytes.baseAddress, size, 0, XATTR_NOFOLLOW)
        }
        guard count == size else { throw StorageError("测试扩展属性大小改变。") }
        return data
    }
    func testLongZIPNameKeepsExtensionAndCollisionSuffix() throws {
        let file = try write("long-name-input.txt", text: "long ZIP")
        let name = String(repeating: "a", count: 220) + ".zip"
        let first = try ArchiveService.shared.compress([file], into: root, name: name)
        let second = try ArchiveService.shared.compress([file], into: root, name: name)
        XCTAssertEqual(first.pathExtension, "zip")
        XCTAssertEqual(second.pathExtension, "zip")
        XCTAssertNotEqual(first, second)
        XCTAssertLessThanOrEqual(first.lastPathComponent.utf8.count, 240)
        XCTAssertLessThanOrEqual(second.lastPathComponent.utf8.count, 240)
        let archiveItems = try store.list(root).filter { $0.url == first || $0.url == second }
        XCTAssertEqual(archiveItems.count, 2)
        XCTAssertTrue(archiveItems.allSatisfy(\.isArchive))
        let unpacked = try ArchiveService.shared.extract(first, into: root)
        XCTAssertEqual(try String(contentsOf: unpacked.appendingPathComponent(file.lastPathComponent), encoding: .utf8), "long ZIP")
    }
    func testLongUnicodeNameKeepsExtensionWithinByteBudget() throws {
        let name = String(repeating: "文", count: 73) + ".zip"
        _ = try StorageIO.validName(name)
        let shortened = StorageIO.suggestedName(name)
        XCTAssertTrue(shortened.hasSuffix(".zip"))
        XCTAssertLessThanOrEqual(shortened.utf8.count, 220)
        XCTAssertNoThrow(try StorageIO.validName(shortened))
    }
    func testCrossVolumeMoveRejectsExtendedAttributesAndKeepsOriginal() throws {
        let file = try write("with-xattr.txt", text: "original")
        let name = "com.ntonia.files.test"
        let value = Data("extended data".utf8)
        try setAttribute(value, named: name, at: file)
        try store.createFolder(in: root, name: "xattr-target")
        let target = root.appendingPathComponent("xattr-target", isDirectory: true)
        store.setClipboard([file], mode: .move, scope: nil)
        XCTAssertThrowsError(try store.paste(into: target, io: forcedCopyIO())) { error in
            guard let batch = error as? FileBatchError else { return XCTFail("Unexpected error: \(error)") }
            XCTAssertEqual(batch.failedCount, 1)
            XCTAssertEqual(batch.completedCount, 0)
            XCTAssertTrue(batch.committedWarnings.isEmpty)
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "original")
        XCTAssertEqual(try attribute(named: name, at: file), value)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
        XCTAssertEqual(store.clipboardURLs, [file]) // Pre-commit rejection remains safely retryable.
    }
    func testCrossVolumeMoveRejectsNestedDirectoryMetadata() throws {
        let directory = root.appendingPathComponent("metadata-tree", isDirectory: true)
        let nested = directory.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let name = "com.ntonia.files.test"
        let value = Data("directory metadata".utf8)
        try setAttribute(value, named: name, at: nested)
        try store.createFolder(in: root, name: "tree-target")
        let target = root.appendingPathComponent("tree-target", isDirectory: true)
        store.setClipboard([directory], mode: .move, scope: nil)
        XCTAssertThrowsError(try store.paste(into: target, io: forcedCopyIO()))
        XCTAssertEqual(try attribute(named: name, at: nested), value)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }
    func testSameVolumeMovePreservesExtendedAttributes() throws {
        let file = try write("same-volume-xattr.txt")
        let name = "com.ntonia.files.test"
        let value = Data("must survive rename".utf8)
        try setAttribute(value, named: name, at: file)
        try store.createFolder(in: root, name: "same-volume-target")
        let target = root.appendingPathComponent("same-volume-target", isDirectory: true)
        store.setClipboard([file], mode: .move, scope: nil)
        let moved = try XCTUnwrap(try store.paste(into: target).first)
        XCTAssertFalse(StorageIO.exists(file))
        XCTAssertEqual(try attribute(named: name, at: moved), value)
        XCTAssertFalse(store.hasClipboard)
    }
    func testCommittedMoveCleanupFailureCarriesDestinationAndClearsClipboard() throws {
        let file = try write("cleanup-warning.txt", text: "committed bytes")
        try requireDataOnlyTree(file)
        try store.createFolder(in: root, name: "cleanup-target")
        let target = root.appendingPathComponent("cleanup-target", isDirectory: true)
        var io = forcedCopyIO()
        io.cleanupScratch = { _ in throw StorageError("injected scratch cleanup failure") }
        store.setClipboard([file], mode: .move, scope: nil)
        var caught: FileBatchError?
        XCTAssertThrowsError(try store.paste(into: target, io: io)) { caught = $0 as? FileBatchError }
        let batch = try XCTUnwrap(caught)
        let warning = try XCTUnwrap(batch.committedWarnings.first)
        XCTAssertEqual(batch.committedWarnings.count, 1)
        XCTAssertEqual(batch.completedURLs, [warning.destination])
        XCTAssertEqual(batch.failedCount, 0)
        XCTAssertEqual(warning.source, file)
        XCTAssertEqual(warning.sourceState, .removed)
        XCTAssertFalse(StorageIO.exists(file))
        XCTAssertEqual(try String(contentsOf: warning.destination, encoding: .utf8), "committed bytes")
        XCTAssertTrue(batch.localizedDescription.contains(warning.destination.path))
        XCTAssertFalse(store.hasClipboard)
    }
    func testPartialSourceDeletionAndCleanupFailureAreNotRetried() throws {
        let directory = root.appendingPathComponent("partial-source", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let removedChild = directory.appendingPathComponent("first.txt")
        let keptChild = directory.appendingPathComponent("second.txt")
        try Data("first".utf8).write(to: removedChild)
        try Data("second".utf8).write(to: keptChild)
        try requireDataOnlyTree(directory)
        try store.createFolder(in: root, name: "partial-target")
        let target = root.appendingPathComponent("partial-target", isDirectory: true)
        var io = forcedCopyIO()
        io.removeSource = { source in
            try FileManager.default.removeItem(at: source.appendingPathComponent("first.txt"))
            throw StorageError("injected partial source deletion")
        }
        io.cleanupScratch = { _ in throw StorageError("injected cleanup failure too") }
        store.setClipboard([directory], mode: .move, scope: nil)
        var caught: FileBatchError?
        XCTAssertThrowsError(try store.paste(into: target, io: io)) { caught = $0 as? FileBatchError }
        let batch = try XCTUnwrap(caught)
        let warning = try XCTUnwrap(batch.committedWarnings.first)
        XCTAssertEqual(warning.source, directory)
        XCTAssertEqual(warning.sourceState, .removalIncomplete)
        XCTAssertEqual(batch.completedCount, 0)
        XCTAssertEqual(batch.failedCount, 0)
        XCTAssertTrue(warning.message.contains("partial source deletion"))
        XCTAssertTrue(warning.message.contains("cleanup failure too"))
        XCTAssertFalse(StorageIO.exists(removedChild))
        XCTAssertTrue(StorageIO.exists(keptChild))
        XCTAssertEqual(try String(contentsOf: warning.destination.appendingPathComponent("first.txt"), encoding: .utf8), "first")
        XCTAssertEqual(try String(contentsOf: warning.destination.appendingPathComponent("second.txt"), encoding: .utf8), "second")
        XCTAssertFalse(store.hasClipboard)
    }
    func testMixedBatchRetriesOnlyUncommittedSource() throws {
        let file = try write("mixed-committed.txt", text: "moved")
        let missing = root.appendingPathComponent("missing-source.txt")
        try requireDataOnlyTree(file)
        try store.createFolder(in: root, name: "mixed-target")
        let target = root.appendingPathComponent("mixed-target", isDirectory: true)
        var io = forcedCopyIO()
        io.cleanupScratch = { _ in throw StorageError("injected committed cleanup failure") }
        store.setClipboard([file, missing], mode: .move, scope: nil)
        var caught: FileBatchError?
        XCTAssertThrowsError(try store.paste(into: target, io: io)) { caught = $0 as? FileBatchError }
        let batch = try XCTUnwrap(caught)
        XCTAssertEqual(batch.completedCount, 1)
        XCTAssertEqual(batch.failedCount, 1)
        XCTAssertEqual(batch.committedWarnings.count, 1)
        XCTAssertEqual(store.clipboardURLs, [missing])
        XCTAssertFalse(StorageIO.exists(file))
        let output = try XCTUnwrap(batch.completedURLs.first)
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "moved")
    }
    func testCrossVolumeMoveRejectsResourceForkWhenSupported() throws {
        let file = try write("resource-fork.txt", text: "main stream")
        let name = "com.apple.ResourceFork"
        let value = Data("resource fork data".utf8)
        try setAttribute(value, named: name, at: file)
        try store.createFolder(in: root, name: "resource-fork-target")
        let target = root.appendingPathComponent("resource-fork-target", isDirectory: true)
        store.setClipboard([file], mode: .move, scope: nil)
        XCTAssertThrowsError(try store.paste(into: target, io: forcedCopyIO()))
        XCTAssertEqual(try attribute(named: name, at: file), value)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "main stream")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }
    func testChangedSourceBeforeDeletionReportsRetainedStateWithoutRetry() throws {
        let file = try write("changed-source.txt", text: "old")
        try requireDataOnlyTree(file)
        try store.createFolder(in: root, name: "changed-target")
        let target = root.appendingPathComponent("changed-target", isDirectory: true)
        var io = forcedCopyIO()
        io.rename = { source, _ in
            do { try Data("changed source bytes".utf8).write(to: source) }
            catch { XCTFail("Cannot prepare source change: \(error)"); errno = EIO; return -1 }
            errno = EXDEV
            return -1
        }
        var deletionAttempted = false
        io.removeSource = { _ in deletionAttempted = true; XCTFail("Changed source must not be deleted") }
        store.setClipboard([file], mode: .move, scope: nil)
        var caught: FileBatchError?
        XCTAssertThrowsError(try store.paste(into: target, io: io)) { caught = $0 as? FileBatchError }
        let batch = try XCTUnwrap(caught)
        let warning = try XCTUnwrap(batch.committedWarnings.first)
        XCTAssertEqual(warning.sourceState, .retained)
        XCTAssertEqual(warning.source, file)
        XCTAssertFalse(deletionAttempted)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "changed source bytes")
        XCTAssertEqual(try String(contentsOf: warning.destination, encoding: .utf8), "changed source bytes")
        XCTAssertFalse(store.hasClipboard)
    }
    func testRejectsZIPTraversalAndSymlinks() throws {
        for name in ["zip-slip", "zip-symlink", "zip-absolute"] {
            let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "zip"))
            XCTAssertThrowsError(try ArchiveService.shared.extract(fixture, into: root), name)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.deletingLastPathComponent().appendingPathComponent("escaped.txt").path))
    }
}
