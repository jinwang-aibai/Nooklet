import Foundation
import NookletCore

func checkClipboardArchive() throws {
    var archive = ClipboardArchive()
    let entries = (0...50).map { ClipboardEntry(items: [["public.utf8-plain-text": Data("item \($0)".utf8)]]) }
    for entry in entries { try expect(archive.remember(entry)) }
    try expectEqual(archive.entries.count, 50)
    try expectEqual(archive.entries.last?.id, entries[1].id)
    try expect(archive.remember(ClipboardEntry(items: entries[1].items)))
    try expectEqual(archive.entries.first?.id, entries[1].id)
    try expectFalse(archive.remember(entries[1]))
    let big = Data(repeating: 1, count: ClipboardArchive.itemBytes)
    try expectFalse(archive.remember(ClipboardEntry(items: [["image": big + Data([0])]])))
    try expect(archive.remember(ClipboardEntry(items: [["image": big]])))
    try expect(archive.remember(ClipboardEntry(items: [["other": big]])))
    try expectEqual(archive.entries.count, 2)
    try withTemporaryDirectory { root in
        let file = root.appendingPathComponent("history.plist")
        var small = ClipboardArchive()
        small.enabled = true
        small.remember(entries[2])
        try small.save(to: file)
        let loaded = try ClipboardArchive.load(from: file)
        try expect(loaded.enabled)
        try expectEqual(loaded.entries.first?.items, entries[2].items)
        let large = ClipboardEntry(items: [["image": Data(big.prefix(1024 * 1024)), "text": Data("caption".utf8)]])
        small.remember(large)
        try small.save(to: file)
        let mapped = try ClipboardArchive.load(from: file)
        try expectEqual(mapped.entries.first?.id, large.id)
        var edited = mapped.entries[0].items[0]["image"]!
        edited[0] = 25
        try expectEqual(mapped.entries[0].items[0]["image"]?.first, 1)
        small.clear()
        try small.save(to: file)
        try expect(try ClipboardArchive.load(from: file).entries.isEmpty)
        // A retained selection must survive replacing the history file.
        try expectEqual(mapped.entries.first?.items, large.items)
        let rebased = try mapped.saveWithMappedPayloads(to: file)
        try expectEqual(rebased?.entries.first?.items, large.items)
        try expectEqual(try ClipboardArchive.load(from: file).entries.first?.items, large.items)

        // Distinct data objects can start with identical bytes.
        var other = large.items[0]["image"]!
        other[other.count - 1] = 42
        var mixed = mapped
        mixed.remember(ClipboardEntry(items: [["image": other]]))
        try mixed.save(to: file)
        let reread = try ClipboardArchive.load(from: file)
        try expectEqual(reread.entries.map(\.items), mixed.entries.map(\.items))
        let xml = PropertyListEncoder()
        xml.outputFormat = .xml
        try xml.encode(mixed).write(to: file, options: .atomic)
        try expectEqual(try ClipboardArchive.load(from: file).entries.map(\.items), mixed.entries.map(\.items))
    }
}
