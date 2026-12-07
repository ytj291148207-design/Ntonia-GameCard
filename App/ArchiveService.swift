import Foundation
import CoreFoundation
import ZIPFoundation
import Darwin

/// ZIPFoundation 0.9.19, streamed through provider/consumer APIs. All work is synchronous:
/// callers dispatch blocking I/O off the main thread, as required by the app contract.
final class ArchiveService {
    static let shared = ArchiveService()
    static let maximumEntries = 10_000
    static let maximumUncompressedBytes: UInt64 = 2 * 1024 * 1024 * 1024
    static let maximumFileBytes: UInt64 = 512 * 1024 * 1024
    static let maximumArchiveBytes: Int64 = 512 * 1024 * 1024
    private let lock = NSLock()
    private init() {}

    private struct ManifestEntry {
        let path: String
        let directory: Bool
        let size: UInt64
        let checksum: UInt32
    }

    /// Reject rather than sanitize archive paths: changing an attacker's path can create aliases.
    private static func safeComponents(_ path: String, directory: Bool) throws -> [String] {
        guard !path.isEmpty, path.utf8.count <= 1024, !path.hasPrefix("/"),
              !path.contains("\\"), !path.contains(":"), !path.contains("\0"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw StorageError("ZIP 包含不安全路径：\(path.prefix(120))")
        }
        var text = path
        if directory && text.hasSuffix("/") { text.removeLast() }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.count <= 64 else { throw StorageError("ZIP 路径层级超过 64。") }
        for part in parts {
            guard part == (try StorageIO.validName(part)) else { throw StorageError("ZIP 名称并非规范 Unicode：\(part)") }
        }
        return parts
    }

    private static func key(_ parts: [String]) -> String {
        parts.joined(separator: "/").precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Also reserves implicit parent directories, catching file/dir conflicts regardless of entry order.
    private static func reserve(_ parts: [String], directory: Bool, nodes: inout [String: Bool], explicit: inout Set<String>) throws {
        let leaf = key(parts)
        guard explicit.insert(leaf).inserted else { throw StorageError("ZIP 含有重名或大小写冲突：\(parts.joined(separator: "/"))") }
        for length in 1...parts.count {
            let name = key(Array(parts.prefix(length)))
            let isDir = length < parts.count || directory
            if let old = nodes[name], old != isDir { throw StorageError("ZIP 中文件与文件夹路径冲突：\(name)") }
            nodes[name] = isDir
            guard nodes.count <= maximumEntries else { throw StorageError("ZIP 包含超过 10,000 个文件或隐式目录。") }
        }
    }

    func compress(_ urls: [URL], into folder: URL, name: String) throws -> URL {
        lock.lock(); defer { lock.unlock() }
        var outputName = try StorageIO.validName(name)
        if (outputName as NSString).pathExtension.lowercased() != "zip" { outputName += ".zip" }
        outputName = try StorageIO.validName(outputName)
        let sources = StorageIO.selection(urls)
        guard !sources.isEmpty else { throw StorageError("请选择要压缩的项目。") }
        let lease = StorageAccessLease(sources + [folder]); defer { withExtendedLifetime(lease) {} }
        _ = try StorageIO.checked(folder, directory: true)
        for source in sources {
            if try StorageIO.checked(source).isDirectory, StorageIO.contains(source, folder) {
                throw StorageError("不能将 ZIP 写入待压缩文件夹自身或其子文件夹。")
            }
        }
        let scratch = try StorageScratch(in: FileManager.default.temporaryDirectory)
        return try scratch.run { stage in
            let zip = stage.appendingPathComponent("archive.zip")
            try buildArchive(sources, at: zip)
            return try StorageCoordinator.write(folder) { actual in
                let output = try StorageScratch(in: actual)
                return try output.run { outputStage in
                    let payload = outputStage.appendingPathComponent("payload.zip")
                    try StorageIO.copyTree(zip, to: payload, maximumBytes: Self.maximumArchiveBytes)
                    return try StorageIO.promote(payload, into: actual, name: outputName)
                }
            }
        }
    }

    private func buildArchive(_ sources: [URL], at zip: URL) throws {
        let archive = try Archive(url: zip, accessMode: .create)
        var count = 0, pathBytes = 0
        var total: UInt64 = 0
        var nodes: [String: Bool] = [:], explicit = Set<String>()
        var topNames = Set<String>()
        func append(_ url: URL, path: String) throws {
            let node = try StorageIO.checked(url)
            let parts = try Self.safeComponents(path, directory: node.isDirectory)
            try Self.reserve(parts, directory: node.isDirectory, nodes: &nodes, explicit: &explicit)
            count += 1; pathBytes += path.utf8.count
            guard count <= Self.maximumEntries, pathBytes <= 2 * 1024 * 1024 else { throw StorageError("ZIP 超过 10,000 个条目或名称总长度上限。") }
            if node.isDirectory {
                try archive.addEntry(with: path + "/", type: .directory, uncompressedSize: Int64(0),
                                     modificationDate: node.modified, permissions: 0o755, provider: { _, _ in Data() })
                for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: []) {
                    try append(child, path: path + "/" + child.lastPathComponent)
                }
            } else {
                guard node.size >= 0 else { throw StorageError("源文件大小无效。") }
                let size = UInt64(node.size)
                guard size <= Self.maximumFileBytes, size <= Self.maximumUncompressedBytes - total else {
                    throw StorageError("ZIP 限额：单文件 512 MiB，总原始大小 2 GiB。")
                }
                total += size
                let fd = try StorageIO.openRead(url, expected: node)
                defer { close(fd) }
                var delivered: Int64 = 0
                try archive.addEntry(with: path, type: .file, uncompressedSize: node.size,
                                     modificationDate: node.modified, permissions: 0o644,
                                     compressionMethod: .deflate, bufferSize: 64 * 1024) { position, requested in
                    guard position >= 0, position <= node.size else { throw StorageError("ZIP 请求了无效数据范围。") }
                    let amount = Int(min(Int64(requested), node.size - position))
                    let chunk = try StorageIO.read(fd, offset: position, count: amount)
                    delivered += Int64(chunk.count)
                    return chunk
                }
                guard delivered == node.size else { throw StorageError("压缩读取字节数与源文件大小不符。") }
            }
            guard try StorageIO.checked(url).unchanged(from: node) else { throw StorageError("源文件在压缩中改变，已取消：\(url.path)") }
        }
        for source in sources {
            var top = try StorageIO.validName(source.lastPathComponent)
            let original = top
            var index = 2
            while !topNames.insert(Self.key([top])).inserted {
                let ext = (original as NSString).pathExtension
                let stem = ext.isEmpty ? original : (original as NSString).deletingPathExtension
                top = stem + " (\(index))" + (ext.isEmpty ? "" : "." + ext)
                index += 1
            }
            try StorageCoordinator.read(source) { actual in try append(actual, path: top) }
        }
    }

    func extract(_ archive: URL, into folder: URL) throws -> URL {
        lock.lock(); defer { lock.unlock() }
        let lease = StorageAccessLease([archive, folder]); defer { withExtendedLifetime(lease) {} }
        _ = try StorageIO.checked(folder, directory: true)
        // Snapshot outside the destination first: never nest a source read coordination inside
        // a destination write coordination (the archive often resides in that destination).
        let snapshot = try StorageScratch(in: FileManager.default.temporaryDirectory)
        return try snapshot.run { temporary in
            let zip = temporary.appendingPathComponent("input.zip")
            try StorageCoordinator.read(archive) { actual in
                _ = try StorageIO.checked(actual, directory: false)
                try StorageIO.copyTree(actual, to: zip, maximumBytes: Self.maximumArchiveBytes)
            }
            let manifest = try inspectZIP(zip)
            let base = StorageIO.suggestedName(archive.deletingPathExtension().lastPathComponent)
            return try StorageCoordinator.write(folder) { actual in
                let scratch = try StorageScratch(in: actual)
                return try scratch.run { stage in
                    let output = stage.appendingPathComponent("contents", isDirectory: true)
                    try StorageIO.makeDirectory(output)
                    try unpack(zip, manifest: manifest, into: output)
                    return try StorageIO.promote(output, into: actual, name: base)
                }
            }
        }
    }

    private static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }
    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(u16(data, offset)) | UInt32(u16(data, offset + 2)) << 16
    }

    private static func inspectExtra(_ fd: Int32, offset: Int64, count: Int) throws {
        let bytes = try StorageIO.read(fd, offset: offset, count: count)
        var index = 0
        while index < bytes.count {
            guard index + 4 <= bytes.count else { throw StorageError("ZIP 扩展字段被截断。") }
            let identifier = u16(bytes, index), size = Int(u16(bytes, index + 2))
            guard identifier != 1, index + 4 + size <= bytes.count else {
                throw StorageError("ZIP64 扩展不受支持，或扩展字段无效。")
            }
            index += 4 + size
        }
    }

    /// ZIPFoundation's Sequence can silently end at an unreadable/encrypted central entry.
    /// Check the entire bounded central directory independently, then require an exact match
    /// during iteration. v1 deliberately rejects ZIP64, split, encrypted and trailing-data ZIPs.
    private func inspectZIP(_ url: URL) throws -> [ManifestEntry] {
        let node = try StorageIO.checked(url, directory: false)
        guard node.size >= 22, node.size <= Self.maximumArchiveBytes else { throw StorageError("ZIP 文件为空、截断或超过 512 MiB。") }
        let fd = try StorageIO.openRead(url, expected: node)
        defer { close(fd) }
        let tailCount = Int(min(node.size, 65_557))
        let tailStart = node.size - Int64(tailCount)
        let tail = try StorageIO.read(fd, offset: tailStart, count: tailCount)
        var endIndex: Int?
        for index in stride(from: tail.count - 22, through: 0, by: -1) {
            if Self.u32(tail, index) == 0x06054b50,
               index + 22 + Int(Self.u16(tail, index + 20)) == tail.count { endIndex = index; break }
        }
        guard let end = endIndex else { throw StorageError("ZIP 缺少有效的中央目录结束记录。") }
        let count = Int(Self.u16(tail, end + 10))
        let centralSize = Int64(Self.u32(tail, end + 12))
        let centralOffset = Int64(Self.u32(tail, end + 16))
        let endOffset = tailStart + Int64(end)
        guard Self.u16(tail, end + 4) == 0, Self.u16(tail, end + 6) == 0,
              Int(Self.u16(tail, end + 8)) == count, count <= Self.maximumEntries,
              count != 65_535, centralSize != Int64(UInt32.max), centralOffset != Int64(UInt32.max),
              centralSize <= 16 * 1024 * 1024, centralOffset + centralSize == endOffset else {
            throw StorageError("ZIP 中央目录无效或超过限额；不支持 ZIP64、分卷或超过 10,000 项的归档。")
        }
        if endOffset >= 20 {
            let locator = try StorageIO.read(fd, offset: endOffset - 20, count: 4)
            guard Self.u32(locator, 0) != 0x07064b50 else { throw StorageError("此版本不支持 ZIP64。") }
        }
        var position = centralOffset
        var total: UInt64 = 0
        var manifest: [ManifestEntry] = []
        var nodes: [String: Bool] = [:], explicit = Set<String>()
        var pathBytes = 0
        for _ in 0..<count {
            guard position + 46 <= endOffset else { throw StorageError("ZIP 中央目录被截断。") }
            let header = try StorageIO.read(fd, offset: position, count: 46)
            guard Self.u32(header, 0) == 0x02014b50 else { throw StorageError("ZIP 中央目录签名无效。") }
            let flags = Self.u16(header, 8), method = Self.u16(header, 10)
            let compressed = UInt64(Self.u32(header, 20)), size = UInt64(Self.u32(header, 24))
            let nameLength = Int(Self.u16(header, 28)), extraLength = Int(Self.u16(header, 30))
            let commentLength = Int(Self.u16(header, 32))
            let localOffset = Int64(Self.u32(header, 42))
            guard flags & ~UInt16(0x080e) == 0, method == 0 || method == 8,
                  Self.u16(header, 6) <= 20,
                  Self.u16(header, 34) == 0, nameLength > 0, nameLength <= 1024,
                  compressed != UInt64(UInt32.max), size <= Self.maximumFileBytes,
                  localOffset != Int64(UInt32.max), position + 46 + Int64(nameLength + extraLength + commentLength) <= endOffset,
                  localOffset + 30 <= centralOffset else {
                throw StorageError("ZIP 条目加密、格式不支持、大小超限或偏移无效。")
            }
            try Self.inspectExtra(fd, offset: position + 46 + Int64(nameLength), count: extraLength)
            let nameData = try StorageIO.read(fd, offset: position + 46, count: nameLength)
            let encoding = flags & 0x0800 != 0 ? String.Encoding.utf8 : Self.cp437
            guard let path = String(data: nameData, encoding: encoding) else { throw StorageError("ZIP 名称编码无效。") }
            let mode = (Self.u32(header, 38) >> 16) & UInt32(S_IFMT)
            guard mode == 0 || mode == UInt32(S_IFREG) || mode == UInt32(S_IFDIR) else {
                throw StorageError("ZIP 含符号链接或特殊文件：\(path)")
            }
            let os = Self.u16(header, 4) >> 8
            let directory = mode == UInt32(S_IFDIR) || path.hasSuffix("/") || (os == 0 && (Self.u32(header, 38) & 0x10) != 0)
            guard !directory || (size == 0 && compressed == 0) else { throw StorageError("ZIP 文件夹条目含有数据。") }
            let parts = try Self.safeComponents(path, directory: directory)
            try Self.reserve(parts, directory: directory, nodes: &nodes, explicit: &explicit)
            pathBytes += nameLength
            guard pathBytes <= 2 * 1024 * 1024, size <= Self.maximumUncompressedBytes - total else {
                throw StorageError("ZIP 总解压大小超过 2 GiB 或路径总长度超限。")
            }
            total += size
            let local = try StorageIO.read(fd, offset: localOffset, count: 30)
            guard Self.u32(local, 0) == 0x04034b50, Self.u16(local, 6) == flags,
                  Self.u16(local, 4) == Self.u16(header, 6),
                  Self.u16(local, 8) == method, Int(Self.u16(local, 26)) == nameLength else {
                throw StorageError("ZIP 本地头与中央目录不一致。")
            }
            let localName = try StorageIO.read(fd, offset: localOffset + 30, count: nameLength)
            let dataOffset = localOffset + 30 + Int64(nameLength) + Int64(Self.u16(local, 28))
            guard localName == nameData, dataOffset + Int64(compressed) <= centralOffset else {
                throw StorageError("ZIP 条目名称不一致或数据越界。")
            }
            try Self.inspectExtra(fd, offset: localOffset + 30 + Int64(nameLength), count: Int(Self.u16(local, 28)))
            if flags & 8 == 0 {
                guard Self.u32(local, 14) == Self.u32(header, 16), Self.u32(local, 18) == UInt32(compressed),
                      Self.u32(local, 22) == UInt32(size) else { throw StorageError("ZIP 声明大小或校验值不一致。") }
            }
            manifest.append(ManifestEntry(path: path, directory: directory, size: size, checksum: Self.u32(header, 16)))
            position += 46 + Int64(nameLength + extraLength + commentLength)
        }
        guard position == endOffset else { throw StorageError("ZIP 中央目录含有未识别的数据。") }
        return manifest
    }

    private static let cp437 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(0x400))

    private func unpack(_ zip: URL, manifest: [ManifestEntry], into root: URL) throws {
        let archive = try Archive(url: zip, accessMode: .read)
        var index = 0
        var total: UInt64 = 0
        var directoryDates: [(URL, Date)] = []
        for entry in archive {
            guard index < manifest.count else { throw StorageError("ZIP 实际条目数超过中央目录声明。") }
            let expected = manifest[index]
            index += 1
            guard entry.path == expected.path, entry.type != .symlink,
                  (entry.type == .directory) == expected.directory,
                  entry.uncompressedSize == expected.size, entry.checksum == expected.checksum else {
                throw StorageError("ZIP 条目损坏、类型不一致或含符号链接。")
            }
            let parts = try Self.safeComponents(entry.path, directory: expected.directory)
            var parent = root
            for component in parts.dropLast() {
                parent.appendPathComponent(component, isDirectory: true)
                if StorageIO.exists(parent) { _ = try StorageIO.checked(parent, directory: true) }
                else { try StorageIO.makeDirectory(parent) }
            }
            let target = parent.appendingPathComponent(parts.last!, isDirectory: expected.directory)
            guard StorageIO.contains(root, target, includingSelf: false) else { throw StorageError("ZIP 条目超出解压目录。") }
            let date = entry.fileAttributes[.modificationDate] as? Date
            if expected.directory {
                guard expected.checksum == 0 else { throw StorageError("ZIP 文件夹校验值无效。") }
                if StorageIO.exists(target) { _ = try StorageIO.checked(target, directory: true) }
                else { try StorageIO.makeDirectory(target) }
                if let date = date { directoryDates.append((target, date)) }
            } else {
                let output = try StorageIO.openNew(target)
                do {
                    defer { close(output) }
                    var written: UInt64 = 0
                    let checksum = try archive.extract(entry, bufferSize: 64 * 1024, skipCRC32: false) { data in
                        let size = UInt64(data.count)
                        guard size <= expected.size - written,
                              size <= Self.maximumUncompressedBytes - total else {
                            throw StorageError("ZIP 实际解压字节数超过声明或安全限额。")
                        }
                        try StorageIO.write(data, to: output)
                        written += size; total += size
                    }
                    guard written == expected.size, checksum == expected.checksum else {
                        throw StorageError("ZIP 大小或 CRC32 校验失败：\(entry.path)")
                    }
                    guard fsync(output) == 0 else { throw StorageIO.failure("同步解压文件", target) }
                }
                if let date = date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: target.path) }
            }
        }
        guard index == manifest.count else { throw StorageError("ZIP 条目被截断、加密或无法读取；未保留部分解压结果。") }
        for (directory, date) in directoryDates.reversed() {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: directory.path)
        }
    }
}
