import AppKit
import Combine
import NookletCore
import SwiftUI

@MainActor
private enum RunningAppQuit {
    static let excluded = Set(["com.apple.finder", Bundle.main.bundleIdentifier].compactMap { $0 })

    static func canTarget(_ app: NSRunningApplication) -> Bool {
        !app.isTerminated && app.processIdentifier != getpid() && !excluded.contains(app.bundleIdentifier ?? "")
    }

    static func request(_ apps: [NSRunningApplication]) -> (sent: Int, failed: Int) {
        var sent = 0
        var failed = 0
        for app in apps where canTarget(app) {
            if app.terminate() {
                sent += 1
            } else if !app.isTerminated {
                failed += 1
            }
        }
        return (sent, failed)
    }
}

@MainActor
final class RunningAppsPanel: ToolPanel {
    private let quitNooklet: () -> Void

    init(heading: String, detail: String, quitNooklet: @escaping () -> Void) {
        self.quitNooklet = quitNooklet
        super.init(heading: heading, detail: detail)
    }

    required init?(coder: NSCoder) { nil }

    override func makeBody() -> NSView {
        return hostPanel(RunningAppsView(quitNooklet: quitNooklet))
    }
}

@MainActor
private struct RunningAppItem: Identifiable {
    let app: NSRunningApplication
    let bundle: RunningAppBundle
    let id: pid_t
    var identifier: String? { app.bundleIdentifier }
    var name: String { app.localizedName ?? bundle.url.deletingPathExtension().lastPathComponent }
    var isMainApp: Bool {
        guard bundle.isOwner else { return false }
        guard let identifier else { return true }
        return RunningAppBundle.softwareIdentifier(for: identifier) == identifier
    }

    init(app: NSRunningApplication, bundle: RunningAppBundle) {
        self.app = app
        self.bundle = bundle
        id = app.processIdentifier
    }
}

@MainActor
private struct RunningAppGroup: Identifiable {
    let id: RunningAppBundle.GroupID
    let name: String
    let icon: NSImage
    let items: [RunningAppItem]

    func matches(_ query: String) -> Bool {
        if case .bundleIdentifier(let identifier) = id, identifier.localizedStandardContains(query) {
            return true
        }
        return name.localizedStandardContains(query) || items.contains {
            $0.name.localizedStandardContains(query) || $0.identifier?.localizedStandardContains(query) == true
        }
    }
}

private extension RunningAppGroup {
    static func inventory(_ applications: [NSRunningApplication]) -> [RunningAppGroup] {
        let apps: [RunningAppItem] = applications.compactMap { app in
            guard RunningAppQuit.canTarget(app), let url = app.bundleURL,
                  let bundle = RunningAppBundle(url: url) else { return nil }
            let eligible = app.activationPolicy == .regular
                || (app.activationPolicy == .accessory && !bundle.ownerURL.path.hasPrefix("/System/"))
            return eligible ? RunningAppItem(app: app, bundle: bundle) : nil
        }

        // Read the outer bundle once per path, even when multiple helpers share it.
        let byOwner = Dictionary(grouping: apps, by: { $0.bundle.ownerURL })
        var bySoftware: [RunningAppBundle.GroupID: [RunningAppItem]] = [:]
        for (url, items) in byOwner {
            guard let first = items.first else { continue }
            let identifier = items.first(where: { $0.bundle.isOwner })?.identifier ?? Bundle(url: url)?.bundleIdentifier
            guard !RunningAppQuit.excluded.contains(identifier ?? "") else { continue }
            bySoftware[first.bundle.groupID(ownerIdentifier: identifier), default: []].append(contentsOf: items)
        }

        return bySoftware.compactMap { id, items in
            let ordered = items.sorted { lhs, rhs in
                if lhs.isMainApp != rhs.isMainApp { return lhs.isMainApp }
                if lhs.bundle.isOwner != rhs.bundle.isOwner { return lhs.bundle.isOwner }
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
            guard let first = ordered.first else { return nil }
            let alternateOwner: URL?
            if let identifier = first.identifier, case .bundleIdentifier(let softwareID) = id,
               RunningAppBundle.softwareIdentifier(for: identifier) != identifier {
                alternateOwner = NSWorkspace.shared.urlForApplication(withBundleIdentifier: softwareID)
            } else {
                alternateOwner = nil
            }
            let owner = alternateOwner ?? first.bundle.ownerURL
            let bundle = Bundle(url: owner)
            let usesProcessMetadata = first.bundle.isOwner && alternateOwner == nil
            let name = usesProcessMetadata ? first.name : (
                bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
                    ?? owner.deletingPathExtension().lastPathComponent
            )
            let icon = (usesProcessMetadata ? first.app.icon : nil) ?? NSWorkspace.shared.icon(forFile: owner.path)
            return RunningAppGroup(id: id, name: name, icon: icon, items: ordered)
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.items[0].id < $1.items[0].id : order == .orderedAscending
        }
    }
}

@MainActor
private struct RunningAppsView: View {
    let quitNooklet: () -> Void
    @State private var groups: [RunningAppGroup] = []
    @State private var expanded: Set<RunningAppBundle.GroupID> = []
    @State private var query = ""
    @State private var notice = ""
    @State private var failed = false

    private var filtered: [RunningAppGroup] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return needle.isEmpty ? groups : groups.filter { $0.matches(needle) }
    }

    var body: some View {
        let workspace = NSWorkspace.shared
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                WorkspaceField(title: L10n.text("搜索应用或运行项"), symbol: "magnifyingglass", text: $query)
                Button(L10n.text("刷新"), systemImage: "arrow.clockwise") { refresh(workspace.runningApplications) }
            }
            if !notice.isEmpty {
                Label(notice, systemImage: failed ? "exclamationmark.circle" : "info.circle")
                    .font(.callout).foregroundStyle(failed ? Color.red : Color.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if filtered.isEmpty {
                        ContentUnavailableView(query.isEmpty ? L10n.text("暂无可退出的应用") : L10n.text("没有匹配的应用"), systemImage: "macwindow")
                            .frame(maxWidth: .infinity, minHeight: 140)
                    }
                    ForEach(filtered) { group in
                        if group.id != filtered.first?.id { Divider().padding(.leading, 50) }
                        groupRow(group)
                    }
                }
                .padding(1)
            }
            .toolboxCard()
            HStack {
                Text(L10n.text("%@ 个应用", filtered.count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.text("退出 Nooklet"), systemImage: "power", action: quitNooklet)
            }
        }
        .onReceive(workspace.publisher(for: \.runningApplications, options: [.initial, .new])
            .receive(on: DispatchQueue.main)) { refresh($0) }
        .onReceive(workspace.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { _ in
            refresh(workspace.runningApplications)
        }
    }

    private func groupRow(_ group: RunningAppGroup) -> some View {
        let hasDetails = group.items.count > 1
        let isExpanded = hasDetails && expanded.contains(group.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if hasDetails {
                    Button {
                        if isExpanded {
                            expanded.remove(group.id)
                        } else {
                            expanded.insert(group.id)
                        }
                    } label: {
                        groupLabel(group, disclosure: isExpanded ? "chevron.down" : "chevron.right")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("%@ %@，%@ 个运行项", isExpanded ? L10n.text("收起") : L10n.text("展开"), group.name, group.items.count))
                } else {
                    groupLabel(group)
                }
                Button(hasDetails ? L10n.text("退出整组") : L10n.text("退出")) { requestQuit(group.items, name: group.name) }
                    .accessibilityLabel(hasDetails ? L10n.text("退出整组 %@", group.name) : L10n.text("退出 %@", group.name))
                    .fixedSize()
            }
            .padding(10)

            if isExpanded {
                ForEach(group.items) { item in
                    Divider().padding(.horizontal, 12)
                    itemRow(item)
                }
            }
        }
    }

    private func groupLabel(_ group: RunningAppGroup, disclosure: String? = nil) -> some View {
        HStack(spacing: 9) {
            Image(nsImage: group.icon)
                .resizable().frame(width: 28, height: 28).accessibilityHidden(true)
            Text(group.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 4)
            if let disclosure {
                Text(L10n.text("%@ 个运行项", group.items.count))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Image(systemName: disclosure)
                    .font(.caption2.weight(.semibold)).foregroundStyle(.secondary).frame(width: 10)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }

    private func itemRow(_ item: RunningAppItem) -> some View {
        HStack(spacing: 9) {
            if let icon = item.app.icon {
                Image(nsImage: icon).resizable().frame(width: 19, height: 19).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.callout).lineLimit(1)
                Text(item.identifier.map { "\($0) · PID \(item.id)" } ?? "PID \(item.id)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Button(L10n.text("退出")) { requestQuit([item], name: item.name) }
                .accessibilityLabel(L10n.text("退出 %@，PID %@", item.name, item.id))
                .fixedSize()
        }
        .padding(.leading, 46)
        .padding(.trailing, 10)
        .padding(.vertical, 6)
    }

    private func refresh(_ applications: [NSRunningApplication]) {
        groups = RunningAppGroup.inventory(applications)
        expanded.formIntersection(groups.map(\.id))
    }

    private func requestQuit(_ items: [RunningAppItem], name: String) {
        let (sent, errors) = RunningAppQuit.request(items.map(\.app))
        failed = errors > 0
        if errors > 0, sent > 0 {
            notice = L10n.text("「%@」已请求 %@ 项退出，%@ 项无法发送退出请求。", name, sent, errors)
        } else if errors > 0 {
            notice = L10n.text("无法请求「%@」退出。", name)
        } else if sent > 0 {
            notice = L10n.text("已请求「%@」退出。", name)
        } else {
            notice = L10n.text("「%@」已退出。", name)
        }
        refresh(NSWorkspace.shared.runningApplications)
    }
}

@MainActor
struct QuickQuitAppsView: View {
    @State private var groups: [RunningAppGroup] = []
    @State private var selected: Set<RunningAppBundle.GroupID> = []
    @State private var notice: String?

    var body: some View {
        let workspace = NSWorkspace.shared
        VStack(alignment: .leading, spacing: 6) {
            if groups.isEmpty {
                QuickActionNote(text: L10n.text("暂无可退出的应用"))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(groups) { group in
                            Toggle(isOn: Binding(
                                get: { selected.contains(group.id) },
                                set: { checked in
                                    if checked { selected.insert(group.id) } else { selected.remove(group.id) }
                                }
                            )) {
                                HStack(spacing: 7) {
                                    Image(nsImage: group.icon).resizable().frame(width: 18, height: 18)
                                        .accessibilityHidden(true)
                                    Text(group.name).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .toggleStyle(.checkbox)
                            .frame(minHeight: 27)
                        }
                    }
                    .padding(.horizontal, 3)
                }
                .frame(height: min(CGFloat(groups.count) * 27, 162))

                Button(L10n.text("退出所选应用"), action: quitSelected)
                    .disabled(selected.isEmpty)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            QuickActionNote(text: notice)
        }
        .onReceive(workspace.publisher(for: \.runningApplications, options: [.initial, .new])
            .receive(on: DispatchQueue.main)) { refresh($0) }
    }

    private func refresh(_ running: [NSRunningApplication]) {
        groups = RunningAppGroup.inventory(running)
        selected.formIntersection(groups.map(\.id))
    }

    private func quitSelected() {
        let results = groups.filter { selected.contains($0.id) }.map { group in
            RunningAppQuit.request(group.items.map(\.app))
        }
        let sent = results.filter { $0.sent > 0 && $0.failed == 0 }.count
        let failed = results.filter { $0.failed > 0 }.count
        selected.removeAll()
        if failed > 0 {
            notice = L10n.text("已请求 %@ 个应用退出，%@ 个应用无法发送退出请求。", sent, failed)
        } else if sent > 0 {
            notice = L10n.text("已请求 %@ 个应用退出。", sent)
        } else {
            notice = L10n.text("所选应用已退出。")
        }
        refresh(NSWorkspace.shared.runningApplications)
    }
}
