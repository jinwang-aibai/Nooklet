import Foundation
import NookletCore

func checkStatusPreferences() throws {
    let old = Data("""
    {"menu":["memory","thermal"],"island":["cpu"],"islandEnabled":true,"menuIconVisible":false,"enabledQuickActions":[]}
    """.utf8)
    var preferences = try JSONDecoder().decode(DisplayPreferences.self, from: old)
    try expectEqual(preferences.menu, [.memory, .thermal, .gpu, .network, .processes])
    try expectEqual(preferences.islandMetrics[.left], .cpu)
    try expectNil(preferences.islandMetrics[.right])
    try expect(preferences.islandEnabled)
    try expect(preferences.islandShowsAudio)
    try expect(preferences.islandShowsNotifications)
    try expectEqual(preferences.islandDisplayMode, .all)
    try expectFalse(preferences.menuIconVisible)
    try expect(preferences.quickActionsMenuVisible)
    try expectEqual(preferences.enabledQuickActions, [.ejectDisks, .copyIP, .emptyTrash, .quitApps, .clipboardHistory, .screenRecording])
    try expectEqual(preferences.menuBarMetrics, [.network])
    try expectEqual(preferences.options(for: .network).fields, [.upload, .download])

    preferences.menu = []
    preferences.liveMenuEnabled = false
    preferences.islandShowsNotifications = false
    preferences.islandMetrics[.right] = .battery
    preferences.islandDisplayMode = .primary
    preferences.quickActionsMenuVisible = false
    preferences.disabledQuickActions = [QuickAction.emptyTrash.id, "future-tool"]
    preferences.liveMenu = [.disk, .cpu]
    preferences.liveOrder = [.disk, .disk, .processes, .cpu]
    var options = preferences.options(for: .disk)
    options.fields = [.write, .upload]
    options.arrangement = .vertical
    preferences.liveOptions[.disk] = options
    let restored = try JSONDecoder().decode(DisplayPreferences.self, from: JSONEncoder().encode(preferences))
    try expectEqual(restored, preferences)
    try expectEqual(restored.dashboardMetrics, [])
    try expectEqual(restored.menuBarMetrics, [.disk, .cpu])
    try expectEqual(restored.enabledQuickActions, [.ejectDisks, .copyIP, .quitApps, .clipboardHistory, .screenRecording])
    try expect(restored.islandShowsAudio)
    try expectFalse(restored.islandShowsNotifications)
    try expectEqual(restored.islandMetrics[.right], .battery)
    try expectEqual(restored.options(for: .disk).fields, [.write])

    preferences.resetMenuBar()
    try expectEqual(preferences.menuBarMetrics, [.network])
    try expectEqual(preferences.dashboardMetrics, [])
    try expectFalse(preferences.menuIconVisible)
    try expectFalse(preferences.quickActionsMenuVisible)
    try expectEqual(preferences.disabledQuickActions, [QuickAction.emptyTrash.id, "future-tool"])
}

func checkIslandLayout() throws {
    let laptop = IslandLayout(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), notch: 682...830,
                              menuInset: 0, notchHeight: 32, fallbackHeight: 22)
    let external = IslandLayout(screen: CGRect(x: -1920, y: 160, width: 1920, height: 1080), notch: nil,
                                menuInset: 30, notchHeight: 0, fallbackHeight: 22)
    let autoHidden = IslandLayout(screen: external.screen, notch: nil, menuInset: 0, notchHeight: 0, fallbackHeight: 22)
    try expectEqual(laptop.headerHeight, 32)
    try expectEqual(external.headerHeight, 30)
    try expectEqual(autoHidden.headerHeight, 22)
    for layout in [laptop, external] {
        let closed = layout.frame(width: 180, height: 0)
        let open = layout.frame(width: 356, height: layout.headerHeight + 126)
        try expectEqual(closed.maxY, layout.screen.maxY)
        try expectEqual(open.maxY, layout.screen.maxY)
        try expectEqual(open.midX, closed.midX)
        try expectEqual(closed.height, layout.headerHeight)
        try expect(layout.screen.contains(open))
    }
    try expectEqual(laptop.frame(width: 130, height: 37).width, 148)
    try expectEqual(external.frame(width: 180, height: 30).midX, -960)
    let notchWidth = laptop.compactWidth(hasMetrics: true, matching: nil)
    try expectEqual(notchWidth, 218)
    try expectEqual(external.compactWidth(hasMetrics: true, matching: notchWidth), notchWidth)
    try expectEqual(external.compactWidth(hasMetrics: true, matching: nil), 256)
    try expectEqual(external.compactWidth(hasMetrics: false, matching: notchWidth), 122)
    try expectEqual(laptop.compactWidth(hasMetrics: false, matching: nil), notchWidth)
    for layout in [laptop, external] {
        let island = layout.frame(width: 344, height: layout.headerHeight + 126)
        let item = CGRect(x: island.maxX - 24, y: layout.screen.maxY - layout.headerHeight, width: 24, height: layout.headerHeight)
        let limit = layout.availableNoticeWidth(avoiding: [item])
        try expectFalse(layout.overlapsMenuBarItems(width: limit, items: [item]))
        try expect(layout.overlapsMenuBarItems(width: limit + 4, items: [item]))
        let opposite = item.offsetBy(dx: 2 * (island.midX - item.midX), dy: 0)
        try expectEqual(layout.availableNoticeWidth(avoiding: [opposite]), limit)
        try expectEqual(layout.availableNoticeWidth(avoiding: [item.offsetBy(dx: 0, dy: -140)]), layout.availableNoticeWidth(avoiding: []))
        try expectEqual(layout.availableNoticeWidth(avoiding: [island]), 0)
    }
}

func checkIslandMetricsAndAudioMigration() throws {
    let legacy = Data("""
    {"island":["battery","disk","cpu"],"islandShowsAudio":false,"islandMeasuresSound":true}
    """.utf8)
    let migrated = try JSONDecoder().decode(DisplayPreferences.self, from: legacy)
    try expect(migrated.islandShowsAudio)
    try expect(migrated.islandShowsDeviceConnections)
    try expect(migrated.islandShowsPower)
    var quietPower = migrated
    quietPower.islandShowsPower = false
    let savedPower = try JSONDecoder().decode(DisplayPreferences.self, from: JSONEncoder().encode(quietPower))
    try expectFalse(savedPower.islandShowsPower)
    try expect(savedPower.islandShowsDeviceConnections)
    let disabledDevices = try JSONDecoder().decode(DisplayPreferences.self, from: Data(#"{"islandShowsDeviceConnections":false}"#.utf8))
    try expectFalse(disabledDevices.islandShowsDeviceConnections)
    let devices = try JSONDecoder().decode(DisplayPreferences.self, from: Data(#"{"islandShowsDeviceConnections":true,"islandShowsNotifications":false}"#.utf8))
    let savedDevices = try JSONDecoder().decode(DisplayPreferences.self, from: JSONEncoder().encode(devices))
    try expect(savedDevices.islandShowsDeviceConnections)
    try expectFalse(savedDevices.islandShowsNotifications)
    try expectEqual(migrated.islandMetrics.selected, [.cpu, .disk])
    var slots = migrated.islandMetrics
    slots[.left] = .disk
    try expectEqual(slots[.left], .disk)
    try expectEqual(slots[.right], .cpu)
    slots[.right] = nil
    let restored = try JSONDecoder().decode(IslandMetricSlots.self, from: JSONEncoder().encode(slots))
    try expectEqual(restored.selected, [.disk])
}

func checkIslandSoundLevel() throws {
    try expectEqual(IslandSoundLevel.magnitude(energy: 0, samples: 512), 0)
    try expectEqual(IslandSoundLevel.magnitude(energy: 0.0003, samples: 512), 0)
    try expectEqual(IslandSoundLevel.magnitude(energy: .nan, samples: 512), 0)
    try expect(IslandSoundLevel.magnitude(energy: 2, samples: 512) > 0)
}

func checkIslandAirPodsModel() throws {
    try expectEqual(IslandAirPodsModel(modelUID: "2024 4c", name: "Desk Headphones"), .pro2)
    try expectEqual(IslandAirPodsModel(modelUID: "0x201B 0x004C", name: "Headphones"), .airPods4ANC)
    try expectEqual(IslandAirPodsModel(modelUID: "202d 4c", name: "Work Audio"), .max2)
    try expectEqual(IslandAirPodsModel(modelUID: nil, name: "书桌的 AirPods Pro"), .pro)
    try expectNil(IslandAirPodsModel(modelUID: "2024 1234", name: "AirPods Pro"))
    try expectNil(IslandAirPodsModel(modelUID: "2017 4c", name: "Headphones"))
    try expectNil(IslandAirPodsModel(modelUID: nil, name: "Bluetooth Headphones"))
}

func checkStatusTransferRates() throws {
    var sampler = TransferSampler<String>()
    try expectNil(sampler.sample(["en0": TransferCounters(100, 250)], time: 2))
    let first = sampler.sample(["en0": TransferCounters(2_100, 4_250), "en1": TransferCounters(50_000, 100_000)], time: 4)
    try expectEqual(first?.first, 1_000)
    try expectEqual(first?.second, 2_000)
    let reset = sampler.sample(["en1": TransferCounters(600, 102_000)], time: 5)
    try expectEqual(reset?.first, 0)
    try expectEqual(reset?.second, 2_000)
    try expectNil(sampler.sample(["en1": TransferCounters(650, 8_102_000)], time: 35))
    let resumed = sampler.sample(["en1": TransferCounters(750, 8_102_300)], time: 36)
    try expectEqual(resumed?.first, 100)
    try expectEqual(resumed?.second, 300)
}

func checkProcessReadings() throws {
    var sampler = ProcessSampler()
    let memory: (Int32) -> Int64? = { [84: 100, 101: 200, 102: 10, 103: 50][$0] }
    let readings = sampler.readings(from: """
         42 149:25.65  63.1 Tue Nov 17 00:12:05 2026 95000 WindowServer
         84   0:44.50 122.5 Tue Nov 17 00:15:01 2026  4000 Background Worker
        101   0:10.99   0.0 Tue Nov 17 00:13:37 2026     0 Idle Worker
        102   0:01.22   0.1 Tue Nov 17 00:14:01 2026     0 Light Worker
        103   0:03.00    -- Tue Nov 17 00:14:10 2026    -- Unavailable
        104   0:01.00  99.9 Tue Nov 17 00:15:10 2026     0 ps
        105   0:00.00   0.0 Tue Nov 17 00:14:01 2026     0 No Memory
        invalid
        """, time: 10, excluding: 104, memory: memory)
    try expectEqual(readings.byCPU.map(\.id), [84, 42, 102, 101, 105])
    try expectEqual(readings.byCPU.first?.name, "Background Worker")
    try expectEqual(readings.byCPU.first?.cpu, 1.225)
    try expectEqual(readings.byCPU[1].cpu, 0.631)
    try expectEqual(readings.byCPU[0].memory, 100)
    try expectFalse(readings.byCPU[0].memoryIsResident)
    try expectEqual(readings.byCPU[1].memory, 95_000 * 1024)
    try expect(readings.byCPU[1].memoryIsResident)
    try expectNil(readings.byCPU[4].memory)
    try expectEqual(readings.byMemory.map(\.id), [42, 101, 84, 103, 102])
    try expectNil(readings.byMemory[3].cpu)

    let next = sampler.readings(from: """
         42 149:26.70   1.0 Tue Nov 17 00:12:05 2026 95000 WindowServer
         84   0:46.00   0.0 Tue Nov 17 00:15:01 2026  4000 Background Worker
        101   0:10.99   3.2 Tue Nov 17 00:13:37 2026     0 Idle Worker
        102   0:01.40   0.1 Tue Nov 17 00:14:13 2026     0 Reused PID
        """, time: 13, excluding: 104, memory: memory)
    try expectEqual(next.byCPU.map(\.id), [84, 42, 102, 101])
    try expectEqual(next.byCPU[0].cpu, 0.5)
    try expect(abs((next.byCPU[1].cpu ?? 0) - 0.35) < 0.0001)
    try expectEqual(next.byCPU[2].cpu, 0.001)
    try expectEqual(next.byCPU[3].cpu, 0)
}
