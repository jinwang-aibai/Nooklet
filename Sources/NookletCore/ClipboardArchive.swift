import Darwin
import Foundation

public struct ClipboardEntry: Codable, Identifiable, Sendable {
    public let id: UUID
    public let items: [[String: Data]]
    public var byteCount: Int { items.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } } }

    public init(items: [[String: Data]]) {
        self.id = UUID()
        self.items = items
    }

    fileprivate init(id: UUID, items: [[String: Data]]) {
        self.id = id
        self.items = items
    }
}

public struct ClipboardArchive: Codable, Sendable {
    public static let entryLimit = 50
    public static let itemBytes = 12 * 1024 * 1024
    private static let totalBytes = 24 * 1024 * 1024
    public var enabled = false
    public private(set) var entries: [ClipboardEntry] = []

    public init() {}

    @discardableResult public mutating func remember(_ entry: ClipboardEntry) -> Bool {
        guard !entry.items.isEmpty, entry.byteCount > 0, entry.byteCount <= Self.itemBytes,
              entries.first?.items != entry.items else { return false }
        let existing = entries.firstIndex { $0.items == entry.items }
        let newest = existing.map { entries.remove(at: $0) } ?? entry
        entries.insert(newest, at: 0)
        var bytes = 0
        entries = Array(entries.prefix(Self.entryLimit).prefix { item in
            bytes += item.byteCount
            return bytes <= Self.totalBytes
        })
        return true
    }

    public mutating func clear() { entries.removeAll() }

    public static func load(from url: URL) throws -> Self {
        guard try LocalFile.existsWithoutSymlink(url) else { return Self() }
        let file = try ClipboardArchiveFile(url, limit: Self.totalBytes + 4 * 1024 * 1024)
        let archive = try PropertyListDecoder().decode(Self.self, from: file.bytes)
        return archive.backed(by: file)
    }

    private func backed(by file: ClipboardArchiveFile) -> Self {
        guard file.bytes.starts(with: "bplist00".utf8) else { return self }
        var result = self
        result.entries = entries.map { entry in
            ClipboardEntry(id: entry.id, items: entry.items.map { $0.mapValues(file.payload) })
        }
        return result
    }

    public func save(to url: URL) throws {
        try LocalFile.ensureDirectory(url.deletingLastPathComponent())
        _ = try LocalFile.existsWithoutSymlink(url)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    package func saveWithMappedPayloads(to url: URL) throws -> Self? {
        try save(to: url)
        guard entries.contains(where: { entry in
            entry.items.contains { $0.values.contains { $0.count >= ClipboardArchiveFile.mappingThreshold } }
        }), let file = try? ClipboardArchiveFile(url, limit: Self.totalBytes + 4 * 1024 * 1024) else { return nil }
        return backed(by: file)
    }
}

/// Keep large immutable pasteboard representations in the existing binary plist. Each mapping pins
/// the open file generation across atomic replacements. Small values stay in the decoded archive.
private final class ClipboardArchiveFile {
    static let mappingThreshold = 256 * 1024
    let bytes: Data
    private let handle: FileHandle
    private var cursor = 0
    private var searchBudget: Int

    init(_ url: URL, limit: Int) throws {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw LocalStorageError.invalidPath(url)
        }
        guard info.st_size >= 0, info.st_size <= limit else {
            throw LocalStorageError.oversizedFile(url, maximumBytes: limit)
        }
        self.handle = handle
        let count = Int(info.st_size)
        searchBudget = count * 3
        if count >= Self.mappingThreshold, let base = mmap(nil, count, PROT_READ, MAP_PRIVATE, fd, 0),
           base != MAP_FAILED {
            bytes = Data(bytesNoCopy: base, count: count, deallocator: .unmap)
        } else {
            bytes = try handle.read(upToCount: limit + 1) ?? Data()
            guard bytes.count <= limit else { throw LocalStorageError.oversizedFile(url, maximumBytes: limit) }
        }
    }

    func payload(_ decoded: Data) -> Data {
        guard decoded.count >= Self.mappingThreshold, searchBudget >= decoded.count else { return decoded }
        // Binary plist data objects contain the original bytes. Verify an exact match before
        // sharing them. Cap all searches together even if a plist has unusual object ordering.
        let previous = cursor
        guard let range = find(decoded, in: previous..<bytes.count) ?? find(decoded, in: 0..<previous) else {
            return decoded
        }
        cursor = range.upperBound
        let pageOffset = range.lowerBound % Int(getpagesize())
        let length = pageOffset + decoded.count
        guard let base = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_PRIVATE, handle.fileDescriptor,
                              off_t(range.lowerBound - pageOffset)), base != MAP_FAILED else { return decoded }
        // A private writable view also preserves Data's normal zero-based indexing and mutation semantics.
        return Data(bytesNoCopy: base.advanced(by: pageOffset), count: decoded.count, deallocator: .custom { start, _ in
            munmap(start.advanced(by: -pageOffset), length)
        })
    }

    private func find(_ data: Data, in range: Range<Int>) -> Range<Int>? {
        let prefix = data.prefix(32)
        var start = range.lowerBound
        while range.upperBound - start >= data.count, searchBudget >= data.count {
            let lastStart = min(range.upperBound - data.count, start + searchBudget - data.count)
            let search = start..<(lastStart + prefix.count)
            guard let anchor = bytes.range(of: prefix, in: search) else {
                searchBudget -= search.count
                return nil
            }
            let candidate = anchor.lowerBound..<(anchor.lowerBound + data.count)
            searchBudget -= anchor.lowerBound - start + data.count
            if bytes[candidate] == data { return candidate }
            start = anchor.lowerBound + 1
        }
        return nil
    }
}
