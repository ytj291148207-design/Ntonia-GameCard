import XCTest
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
    func testRejectsZIPTraversalAndSymlinks() throws {
        for name in ["zip-slip", "zip-symlink", "zip-absolute"] {
            let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "zip"))
            XCTAssertThrowsError(try ArchiveService.shared.extract(fixture, into: root), name)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.deletingLastPathComponent().appendingPathComponent("escaped.txt").path))
    }
}
