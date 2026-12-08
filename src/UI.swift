//
//  UI.swift
//  Safari 数据导出器
//
//  SwiftUI 界面与状态管理
//

import SwiftUI
import AppKit
import Foundation

// MARK: - 状态

enum TabKind: String, CaseIterable, Identifiable {
    case history, bookmarks, stats
    var id: String { rawValue }
    var title: String {
        switch self {
        case .history: return "历史记录"
        case .bookmarks: return "书签"
        case .stats: return "统计"
        }
    }
    var icon: String {
        switch self {
        case .history: return "clock.arrow.circlepath"
        case .bookmarks: return "book"
        case .stats: return "chart.bar"
        }
    }
}

enum HistoryRange: String, CaseIterable, Identifiable {
    case all, today, week, month, quarter, year
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部"
        case .today: return "今天"
        case .week: return "近 7 天"
        case .month: return "近 30 天"
        case .quarter: return "近 90 天"
        case .year: return "近一年"
        }
    }
    var cutoffDate: Date? {
        let calendar = Calendar.current
        let now = Date()
        switch self {
        case .all: return nil
        case .today: return calendar.startOfDay(for: now)
        case .week: return calendar.date(byAdding: .day, value: -7, to: now)
        case .month: return calendar.date(byAdding: .day, value: -30, to: now)
        case .quarter: return calendar.date(byAdding: .day, value: -90, to: now)
        case .year: return calendar.date(byAdding: .year, value: -1, to: now)
        }
    }
}

enum ExportFormat {
    case all, html, csv, json, bookmarkHTML
}

struct Banner: Identifiable {
    let id = UUID()
    var text: String
    var isError: Bool
}

@MainActor
final class Store: ObservableObject {

    @Published var visits: [Visit] = []
    @Published var bookmarks: [Bookmark] = []
    @Published var library = BookmarkLibrary()
    @Published var stats = SnapshotStats()

    private var libraryInitialized = false

    @Published var isLoading = false
    @Published var isExporting = false
    @Published var lastLoaded: Date?

    @Published var permissionDenied = false
    @Published var historyError: String?
    @Published var bookmarksError: String?

    @Published var banner: Banner?

    var isEmpty: Bool { visits.isEmpty && library.entries.isEmpty }

    @Published var historyPath: String = SafariData.historyPath
    @Published var bookmarksPath: String = SafariData.bookmarksPath

    func snapshot() -> SafariSnapshot {
        var s = SafariSnapshot()
        s.visits = visits
        s.bookmarks = libraryInitialized ? library.allBookmarks() : bookmarks
        s.historyPath = historyPath
        s.bookmarksPath = bookmarksPath
        return s
    }

    // MARK: 书签库

    private func ensureLibrary(from snapshot: SafariSnapshot) {
        guard !libraryInitialized else { return }
        // 若上次是在没有权限时启动、存下了一个空库，等拿到真实书签后重新播种一次
        if let saved = BookmarkLibraryStore.load(),
           !(saved.folders.isEmpty && saved.entries.isEmpty && !snapshot.bookmarks.isEmpty) {
            library = saved
        } else {
            library = BookmarkLibrary.seeded(from: snapshot.bookmarks)
            persistLibrary()
        }
        libraryInitialized = true
    }

    func persistLibrary() {
        let snapshotLibrary = library
        Task.detached(priority: .utility) {
            try? BookmarkLibraryStore.save(snapshotLibrary)
        }
    }

    private func refreshStats() {
        var computed = stats
        computed.bookmarkCount = library.entries.count
        computed.folderCount = library.folders.count
        stats = computed
    }

    func moveEntries(_ ids: [UUID], to folder: UUID?) {
        guard !ids.isEmpty else { return }
        library.move(ids, to: folder)
        persistLibrary()
        refreshStats()
    }

    func addBookmark(url: String, title: String, to folder: UUID?) {
        library.addEntry(url: url, title: title, to: folder)
        persistLibrary()
        refreshStats()
    }

    @discardableResult
    func createFolder(name: String, parent: UUID?) -> BookmarkFolder {
        let folder = library.createFolder(name: name, parent: parent)
        persistLibrary()
        refreshStats()
        return folder
    }

    func renameFolder(_ id: UUID, name: String) {
        library.rename(folder: id, name: name)
        persistLibrary()
    }

    func renameEntry(_ id: UUID, title: String) {
        library.rename(entry: id, title: title)
        persistLibrary()
    }

    func deleteEntries(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        library.remove(ids)
        persistLibrary()
        refreshStats()
        show("已删除 \(ids.count) 个书签", isError: false)
    }

    func deleteEntries(_ ids: Set<UUID>) {
        deleteEntries(Array(ids))
    }

    func deleteFolder(_ id: UUID) {
        library.removeFolder(id)
        persistLibrary()
        refreshStats()
        show("已删除文件夹", isError: false)
    }

    func reseedLibraryFromSafari() {
        library = BookmarkLibrary.seeded(from: bookmarks)
        persistLibrary()
        refreshStats()
        if bookmarks.isEmpty {
            show("Safari 里没有读到书签，已重置为空库", isError: true)
        } else {
            show("已从 Safari 重新导入 \(bookmarks.count) 个书签", isError: false)
        }
    }

    // MARK: 读取

    func reload() {
        guard !isLoading else { return }
        isLoading = true
        Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                SafariData.loadSnapshot()
            }.value
            apply(loaded)
            isLoading = false
        }
    }

    private func apply(_ snapshot: SafariSnapshot) {
        visits = snapshot.visits
        bookmarks = snapshot.bookmarks
        ensureLibrary(from: snapshot)
        var computed = SafariData.stats(visits: snapshot.visits, bookmarks: snapshot.bookmarks)
        computed.bookmarkCount = library.entries.count
        computed.folderCount = library.folders.count
        stats = computed
        permissionDenied = snapshot.permissionDenied
        historyError = snapshot.historyError
        bookmarksError = snapshot.bookmarksError
        historyPath = snapshot.historyPath
        bookmarksPath = snapshot.bookmarksPath
        lastLoaded = Date()

        if snapshot.historyError != nil, snapshot.historyPermissionDenied {
            show("无法读取历史记录：需要完全磁盘访问权限", isError: true, sticky: true)
        } else if snapshot.isEmpty && snapshot.historyError == nil && snapshot.bookmarksError == nil {
            show("Safari 里暂时没有可导出的数据", isError: true)
        } else {
            show("已读取 \(TextTools.number(snapshot.visits.count)) 条访问 · \(TextTools.number(snapshot.bookmarks.count)) 个书签", isError: false)
        }
    }

    // MARK: 导出

    func exportAll() {
        guard !isExporting else { return }
        let snapshot = snapshot()
        guard !snapshot.isEmpty else {
            show("没有可导出的数据，请先检查权限", isError: true)
            return
        }

        let folder = Exporter.suggestedFolder()
        let librarySnapshot = library
        isExporting = true
        Task {
            do {
                let outcome = try await Task.detached(priority: .userInitiated) {
                    try Exporter.exportAll(snapshot, library: librarySnapshot, to: folder)
                }.value
                isExporting = false
                show("导出成功：\(outcome.summary)", isError: false)
                NSWorkspace.shared.open(outcome.folder)
            } catch {
                isExporting = false
                show(error.localizedDescription, isError: true, sticky: true)
            }
        }
    }

    func exportSingle(_ format: ExportFormat) {
        let snapshot = snapshot()
        guard !snapshot.isEmpty else {
            show("没有可导出的数据，请先检查权限", isError: true)
            return
        }

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        let stamp = DateFmt.shared.day(Date())

        switch format {
        case .all:
            panel.nameFieldStringValue = "Safari数据_\(stamp).json"
            exportJSON(panel, snapshot: snapshot)
            return
        case .json:
            panel.nameFieldStringValue = "Safari数据_\(stamp).json"
            exportJSON(panel, snapshot: snapshot)
        case .csv:
            panel.nameFieldStringValue = "Safari历史记录_\(stamp).csv"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            isExporting = true
            Task {
                do {
                    try await writeAsync(Exporter.csvHistory(snapshot.visits), to: url)
                    isExporting = false
                    show("已导出 CSV：\(url.lastPathComponent)", isError: false)
                } catch {
                    isExporting = false
                    show(error.localizedDescription, isError: true, sticky: true)
                }
            }
        case .html:
            panel.nameFieldStringValue = "Safari数据报告_\(stamp).html"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            isExporting = true
            Task {
                do {
                    try await writeAsync(Exporter.html(snapshot), to: url)
                    isExporting = false
                    show("已导出 HTML 报告：\(url.lastPathComponent)", isError: false)
                } catch {
                    isExporting = false
                    show(error.localizedDescription, isError: true, sticky: true)
                }
            }
        case .bookmarkHTML:
            panel.nameFieldStringValue = "书签_\(stamp).html"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            isExporting = true
            let html = library.netscapeHTML()
            Task {
                do {
                    try await writeAsync(html, to: url)
                    isExporting = false
                    show("已导出书签文件（可在 Safari 导入）：\(url.lastPathComponent)", isError: false)
                } catch {
                    isExporting = false
                    show(error.localizedDescription, isError: true, sticky: true)
                }
            }
        }
    }

    private func exportJSON(_ panel: NSSavePanel, snapshot: SafariSnapshot) {
        guard panel.runModal() == .OK, let url = panel.url else { return }
        isExporting = true
        Task {
            do {
                let text = try Exporter.json(snapshot)
                try await writeAsync(text, to: url)
                isExporting = false
                show("已导出 JSON：\(url.lastPathComponent)", isError: false)
            } catch {
                isExporting = false
                show(error.localizedDescription, isError: true, sticky: true)
            }
        }
    }

    private func writeAsync(_ text: String, to url: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            try Exporter.write(text, to: url)
        }.value
    }

    // MARK: 提示

    func show(_ text: String, isError: Bool, sticky: Bool = false) {
        let newBanner = Banner(text: text, isError: isError)
        banner = newBanner
        guard !sticky else { return }
        Task {
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            if banner?.id == newBanner.id {
                banner = nil
            }
        }
    }
}

// MARK: - 主界面

struct ContentView: View {

    @StateObject private var store = Store()

    @AppStorage("selectedTab") private var selectedTabRaw: String = TabKind.history.rawValue
    @State private var search = ""
    @State private var range: HistoryRange = .all
    @State private var historySelection: Set<Visit.ID> = []

    private var tab: TabKind {
        TabKind(rawValue: selectedTabRaw) ?? .history
    }

    private var tabBinding: Binding<TabKind> {
        Binding(
            get: { tab },
            set: { selectedTabRaw = $0.rawValue }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if store.permissionDenied {
                permissionCard
            }
            tabBar
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 960, minHeight: 640)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) {
            if let banner = store.banner {
                bannerView(banner)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .padding(.bottom, 64)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: store.banner?.id)
        .task {
            if store.lastLoaded == nil { store.reload() }
        }
    }

    // MARK: 头部

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.0, green: 0.45, blue: 0.9),
                                                  Color(red: 0.24, green: 0.66, blue: 0.98)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 42, height: 42)
                Image(systemName: "safari.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Safari 数据导出器")
                    .font(.system(size: 19, weight: .semibold))
                Text("把浏览历史与书签一键导出为 CSV / JSON / HTML，全部在本机完成")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if store.isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("读取中…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }

            Button {
                store.reload()
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
                    .font(.system(size: 12))
            }
            .disabled(store.isLoading)

            Menu {
                Button("全部格式（CSV + JSON + HTML）") { store.exportAll() }
                Divider()
                Button("仅 HTML 报告") { store.exportSingle(.html) }
                Button("仅历史记录 CSV") { store.exportSingle(.csv) }
                Button("仅 JSON") { store.exportSingle(.json) }
                Button("仅书签（Safari 可导入）") { store.exportSingle(.bookmarkHTML) }
            } label: {
                Label("导出", systemImage: "ellipsis.circle")
                    .font(.system(size: 12))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(store.isEmpty || store.isExporting)

            Button {
                store.exportAll()
            } label: {
                if store.isExporting {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.small)
                        Text("导出中…")
                    }
                } else {
                    Label("一键导出", systemImage: "square.and.arrow.up")
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(store.isExporting)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: 权限提示

    private var permissionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield.fill").foregroundStyle(.orange)
                Text("需要「完全磁盘访问权限」").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("打开系统设置") { Permission.openFullDiskAccessSettings() }
                    .controlSize(.small)
                Button("在 Finder 中显示") { Permission.revealAppInFinder() }
                    .controlSize(.small)
                Button("重新启动") { Permission.relaunch() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
            }

            Text("Safari 的历史记录与书签被 macOS 保护，读取前需要授权。授权一次即可长期生效，之后打开本 App 就能直接导出。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            HStack(alignment: .top, spacing: 18) {
                step("1", "点「打开系统设置」→ 隐私与安全性 → 完全磁盘访问权限")
                step("2", "点「+」，从 Finder 中把本 App 拖进去")
                step("3", "打开右侧开关，再点「重新启动」")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Color.orange.opacity(0.10))
    }

    private func step(_ index: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(index)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 15, height: 15)
                .background(Circle().fill(Color.orange))
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 分段控制

    private var tabBar: some View {
        HStack {
            Picker("", selection: tabBinding) {
                ForEach(TabKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 300)

            Spacer()

            Text(store.stats.visitCount > 0
                 ? "共 \(TextTools.number(store.stats.visitCount)) 条访问 · \(TextTools.number(store.stats.bookmarkCount)) 个书签 · \(TextTools.number(store.stats.uniqueDomainCount)) 个网站"
                 : "暂无数据")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .history: historyTab
        case .bookmarks: bookmarksTab
        case .stats: statsTab
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("搜索标题、网址或网站", text: $search)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
        )
        .frame(width: 280)
    }

    // MARK: 历史记录

    private var historyTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                searchField
                Picker("", selection: $range) {
                    ForEach(HistoryRange.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 320)
                Spacer()
                Text("\(TextTools.number(filteredVisits.count)) 条")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 9)

            Table(displayedVisits, selection: $historySelection) {
                TableColumn("访问时间") { (visit: Visit) in
                    Text(DateFmt.shared.string(visit.date))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .width(min: 132, ideal: 150, max: 170)

                TableColumn("标题") { (visit: Visit) in
                    Text(visit.displayTitle)
                        .lineLimit(1)
                        .help(visit.displayTitle)
                }

                TableColumn("网站") { (visit: Visit) in
                    Text(visit.domain)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .width(min: 100, ideal: 140, max: 200)

                TableColumn("网址") { (visit: Visit) in
                    Text(visit.url)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(visit.url)
                }
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
        }
    }

    private var filteredVisits: [Visit] {
        var result = store.visits
        if let cutoff = range.cutoffDate {
            result = result.filter { $0.date >= cutoff }
        }
        let keyword = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return result }
        return result.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(keyword)
                || $0.url.localizedCaseInsensitiveContains(keyword)
                || $0.domain.localizedCaseInsensitiveContains(keyword)
        }
    }

    private var displayedVisits: [Visit] {
        filteredVisits
    }

    // MARK: 书签

    private var bookmarksTab: some View {
        BookmarksWorkspace(store: store)
    }

    // MARK: 统计

    private var statsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                statCards

                VStack(alignment: .leading, spacing: 10) {
                    Text("访问最多的网站")
                        .font(.system(size: 13, weight: .semibold))
                    if store.stats.topDomains.isEmpty {
                        Text("暂无数据").font(.system(size: 12)).foregroundStyle(.secondary)
                    } else {
                        ForEach(store.stats.topDomains) { item in
                            domainRow(item)
                        }
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))

                sourceCard
            }
            .padding(22)
        }
    }

    private var statCards: some View {
        HStack(spacing: 12) {
            statCard("访问记录", TextTools.number(store.stats.visitCount), "clock")
            statCard("独立网址", TextTools.number(store.stats.uniqueURLCount), "link")
            statCard("独立网站", TextTools.number(store.stats.uniqueDomainCount), "globe")
            statCard("书签", TextTools.number(store.stats.bookmarkCount), "bookmark")
        }
    }

    private func statCard(_ title: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private func domainRow(_ item: DomainCount) -> some View {
        let maxCount = max(store.stats.topDomains.first?.count ?? 1, 1)
        let ratio = CGFloat(item.count) / CGFloat(maxCount)

        return HStack(spacing: 10) {
            Text(item.domain)
                .font(.system(size: 12))
                .lineLimit(1)
                .frame(width: 190, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.secondary.opacity(0.12))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(LinearGradient(colors: [Color(red: 0.0, green: 0.45, blue: 0.9),
                                                      Color(red: 0.35, green: 0.70, blue: 0.98)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(6, proxy.size.width * ratio))
                }
            }
            .frame(height: 8)
            Text(TextTools.number(item.count))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 58, alignment: .trailing)
        }
    }

    private var sourceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("数据来源与说明")
                .font(.system(size: 13, weight: .semibold))

            pathRow("历史记录", store.historyPath, error: store.historyError)
            pathRow("书签", store.bookmarksPath, error: store.bookmarksError)

            Divider().padding(.vertical, 2)

            Text("· 读取的是 Safari 本地数据库，不会修改浏览器数据；读取前会先复制一份快照，Safari 可正常使用。")
            Text("· 全部处理都在本机完成，不上传任何服务器。")
            Text("· CSV 可直接用 Excel / Numbers 打开；HTML 报告双击即可在浏览器里搜索浏览。")
            Text("· 若历史记录为空：请确认已在 Safari「设置 → 高级」勾选显示；企业/学校管理的 Mac 可能限制了历史记录保留。")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private func pathRow(_ title: String, _ path: String, error: String?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 56, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(shortPath(path))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)
                if let error {
                    Text(error)
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
        }
    }

    private func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }

    // MARK: 底部

    private var footer: some View {
        HStack(spacing: 12) {
            if let lastLoaded = store.lastLoaded {
                Text("上次读取：\(DateFmt.shared.string(lastLoaded))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Text("尚未读取")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if store.isExporting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在写文件…").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }

            Spacer()

            if tab == .history {
                Menu {
                    Button("新建文件夹并收藏") {
                        let folder = store.createFolder(name: "新建文件夹", parent: nil)
                        addSelectedHistory(to: folder.id)
                    }
                    Divider()
                    ForEach(Array(store.library.menuItems().enumerated()), id: \.offset) { _, item in
                        Button(item.title) {
                            addSelectedHistory(to: item.folderID)
                        }
                    }
                } label: {
                    Label("收藏到…", systemImage: "bookmark")
                        .font(.system(size: 12))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(historySelection.isEmpty)
            }

            Button {
                openCurrentSelection()
            } label: {
                Label("打开", systemImage: "arrow.up.right.square")
                    .font(.system(size: 12))
            }
            .disabled(selectedURL == nil)

            Button {
                copyCurrentSelection()
            } label: {
                Label("复制链接", systemImage: "doc.on.doc")
                    .font(.system(size: 12))
            }
            .disabled(selectedURL == nil)

            Menu {
                Button("导出全部（CSV + JSON + HTML）") { store.exportAll() }
                Divider()
                Button("HTML 报告") { store.exportSingle(.html) }
                Button("历史记录 CSV") { store.exportSingle(.csv) }
                Button("JSON") { store.exportSingle(.json) }
                Divider()
                Button("书签（Safari 可导入）") { store.exportSingle(.bookmarkHTML) }
            } label: {
                Label("导出格式…", systemImage: "square.and.arrow.down")
                    .font(.system(size: 12))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(store.isEmpty || store.isExporting)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var selectedURL: String? {
        guard tab == .history,
              let id = historySelection.first,
              let visit = filteredVisits.first(where: { $0.id == id }) else { return nil }
        return visit.url
    }

    private func addSelectedHistory(to folder: UUID?) {
        let visits = store.visits.filter { historySelection.contains($0.id) }
        guard !visits.isEmpty else {
            store.show("请先在列表里选中要收藏的网址", isError: true)
            return
        }
        for visit in visits {
            store.addBookmark(url: visit.url, title: visit.title, to: folder)
        }
        store.show("已收藏 \(visits.count) 个网址到「\(store.library.folderPath(folder))」", isError: false)
    }

    private func openCurrentSelection() {
        guard let url = selectedURL else { return }
        Permission.openInBrowser(url)
    }

    private func copyCurrentSelection() {
        guard let url = selectedURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        store.show("已复制链接", isError: false)
    }

    // MARK: 提示条

    private func bannerView(_ banner: Banner) -> some View {
        HStack(spacing: 8) {
            Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(banner.isError ? Color.orange : Color.green)
            Text(banner.text)
                .font(.system(size: 12))
                .lineLimit(2)
            if banner.isError {
                Button {
                    store.banner = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.secondary.opacity(0.2)))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .frame(maxWidth: 620)
    }
}

// MARK: - 应用内更新（下载直链写死，更新可选，数据不丢）

enum UpdateChecker {
    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
    }
    static let repo = "Like6666666666/safari-data-exporter"
    static let latestKnown = "1.1"
    static let page = "https://github.com/Like6666666666/safari-data-exporter/releases/latest"
    static let skipKey = "safariExporter.update.skip"
    static let remindKey = "safariExporter.update.remindAt"

    /// 固定直链：发布包命名规则写死在程序里，用户不可改
    static func downloadURL(_ version: String) -> String {
        let v = version.hasPrefix("v") ? String(version.dropFirst()) : version
        return "https://github.com/\(repo)/releases/download/v\(v)/SafariDataExporter-v\(v).zip"
    }

    static func isNewer(_ a: String, _ b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.split(separator: ".").compactMap { Int($0.filter { $0.isNumber }) }
        }
        var x = parts(a), y = parts(b)
        while x.count < 3 { x.append(0) }
        while y.count < 3 { y.append(0) }
        for i in 0..<3 {
            if x[i] != y[i] { return x[i] > y[i] }
        }
        return false
    }

    static func shouldPrompt(_ version: String) -> Bool {
        let d = UserDefaults.standard
        if let skip = d.string(forKey: skipKey), skip == version { return false }
        let remind = d.double(forKey: remindKey)
        if remind > 0 && Date().timeIntervalSince1970 * 1000 < remind { return false }
        return true
    }

    /// - Parameter interactive: true 为手动点「检查更新」，false 为启动时静默检查
    static func check(interactive: Bool) {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("SafariDataExporter-Updater", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { data, _, _ in
            var version = latestKnown
            var notes = ""
            var pageURL = page
            if let data = data,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let tag = obj["tag_name"] as? String, !tag.isEmpty {
                    version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                }
                notes = (obj["body"] as? String) ?? ""
                if let html = obj["html_url"] as? String, !html.isEmpty { pageURL = html }
            }

            DispatchQueue.main.async {
                if !isNewer(version, currentVersion) {
                    if interactive { infoAlert("已是最新版本 v\(currentVersion)",
                        "下载源：\(repo) Releases（直链已内置）") }
                    return
                }
                if !shouldPrompt(version) { return }
                prompt(version: version, notes: notes, page: pageURL)
            }
        }.resume()
    }

    static func prompt(version: String, notes: String, page pageURL: String) {
        let alert = NSAlert()
        alert.messageText = "发现新版本 v\(version)（当前 v\(currentVersion)）"
        var body = notes.isEmpty ? "" : String(notes.prefix(500)) + "\n\n"
        body += "更新只替换程序本体，导出的文件与书签整理数据都在本机，不会被清空。\n"
        body += "安装包直链：\(downloadURL(version))"
        alert.informativeText = body
        alert.alertStyle = .informational
        alert.addButton(withTitle: "下载更新")
        alert.addButton(withTitle: "以后再说")
        alert.addButton(withTitle: "跳过此版本")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            backUpLibrary()
            if let url = URL(string: downloadURL(version)) {
                NSWorkspace.shared.open(url)
            }
        case .alertThirdButtonReturn:
            UserDefaults.standard.set(version, forKey: skipKey)
        default:
            UserDefaults.standard.set(Date().timeIntervalSince1970 * 1000 + 24 * 3600 * 1000, forKey: remindKey)
        }
    }

    static func infoAlert(_ title: String, _ body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    /// 下载前把书签整理数据复制一份，覆盖安装万一没读到也能找回
    static func backUpLibrary() {
        let fm = FileManager.default
        let src = BookmarkLibraryStore.fileURL
        guard fm.fileExists(atPath: src.path) else { return }
        let dst = BookmarkLibraryStore.directoryURL
            .appendingPathComponent("bookmarks-library.backup.json")
        try? fm.copyItem(at: src, to: dst)
    }
}

// MARK: - App 入口

struct ExporterApp: App {

    init() {
        // 启动 3 秒后静默检查一次；只有发现新版本才会弹窗，可选择稍后/跳过
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            UpdateChecker.check(interactive: false)
        }
    }

    var body: some Scene {
        WindowGroup("Safari 数据导出器") {
            ContentView()
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1080, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    UpdateChecker.check(interactive: true)
                }
            }
            CommandGroup(after: .toolbar) {
                Button("刷新数据") {
                    NotificationCenter.default.post(name: .init("SafariExporterRefresh"), object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}
