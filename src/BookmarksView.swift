//
//  BookmarksView.swift
//  Safari 数据导出器
//
//  Finder 风格书签管理：侧栏文件夹树 + 内容列表 + 详情面板，支持拖拽归类
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 主工作区

struct BookmarksWorkspace: View {

    @ObservedObject var store: Store

    @State private var selectedFolder: UUID?
    @State private var selectedEntries: Set<UUID> = []
    @State private var expandedFolders: Set<UUID> = []
    @State private var searchText = ""
    @State private var pendingDeleteFolder: UUID?
    @State private var showReseedConfirm = false
    @State private var mainAreaTargeted = false

    private var library: BookmarkLibrary { store.library }

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 190, idealWidth: 214, maxWidth: 300)
            mainPane
                .frame(minWidth: 400, maxWidth: .infinity)
            inspector
                .frame(minWidth: 236, idealWidth: 286, maxWidth: 360)
        }
        .onChange(of: store.library.entries.count) { _ in
            pruneSelection()
        }
        .onChange(of: store.library.folders.count) { _ in
            selectDefaultFolderIfNeeded()
            pruneSelection()
        }
        .task {
            selectDefaultFolderIfNeeded()
        }
    }

    // MARK: 侧栏

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("书签")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    createFolder(parent: nil)
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .help("新建文件夹")
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)

            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(library.outline(expanded: expandedFolders)) { node in
                        FolderRowView(
                            node: node,
                            isSelected: isFolderSelected(node),
                            isExpanded: expandedFolders.contains(node.folderID ?? UUID()),
                            onToggleExpand: {
                                guard let id = node.folderID else { return }
                                if expandedFolders.contains(id) { expandedFolders.remove(id) }
                                else { expandedFolders.insert(id) }
                            },
                            onSelect: {
                                selectedFolder = node.folderID
                                selectedEntries.removeAll()
                            },
                            onDropProviders: { providers in
                                handleDrop(providers, into: node.folderID)
                            }
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }

            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    showReseedConfirm = true
                } label: {
                    Label("从 Safari 重新导入", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11))
                }
                Button {
                    store.exportSingle(.bookmarkHTML)
                } label: {
                    Label("导出 Safari 可导入书签", systemImage: "square.and.arrow.down")
                        .font(.system(size: 11))
                }
                Text("整理结果保存在本机，可随时导出后导入 Safari")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(sidebarBackground)
        .confirmationDialog("重新导入会覆盖当前整理结果", isPresented: $showReseedConfirm) {
            Button("重新导入并覆盖", role: .destructive) {
                store.reseedLibraryFromSafari()
                selectedFolder = nil
                selectedEntries.removeAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将用 Safari 当前的书签重新生成文件夹结构，本 App 内做过的拖拽整理会丢失。")
        }
    }

    private var sidebarBackground: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? NSColor(calibratedWhite: 0.16, alpha: 1) : NSColor(calibratedWhite: 0.952, alpha: 1)
        })
    }

    private func isFolderSelected(_ node: FolderNode) -> Bool {
        node.isRoot ? selectedFolder == nil : selectedFolder == node.folderID
    }

    // MARK: 主区域

    private var currentFolderName: String {
        guard let selectedFolder, let folder = library.folders.first(where: { $0.id == selectedFolder }) else {
            return library.rootName
        }
        return folder.name
    }

    private var currentFolderPath: String {
        library.folderPath(selectedFolder)
    }

    private var subFolders: [BookmarkFolder] {
        guard searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return library.children(of: selectedFolder)
    }

    private var visibleEntries: [BookmarkEntry] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            return library.entries(in: selectedFolder)
        }
        let pool = library.entries
        return pool
            .filter {
                $0.displayTitle.localizedCaseInsensitiveContains(keyword)
                    || $0.url.localizedCaseInsensitiveContains(keyword)
                    || $0.domain.localizedCaseInsensitiveContains(keyword)
            }
            .sorted { $0.sortIndex < $1.sortIndex }
    }

    private var mainPane: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(searchText.isEmpty ? currentFolderName : "搜索结果")
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    Text(searchText.isEmpty ? currentFolderPath : "在全部书签中匹配“\(searchText)”")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Text("\(visibleEntries.count) 项")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Button {
                    createFolder(parent: selectedFolder)
                } label: {
                    Label("新建文件夹", systemImage: "folder.badge.plus")
                        .font(.system(size: 11))
                }
                .controlSize(.small)
                .disabled(!searchText.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    TextField("搜索书签", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.22)))
                .frame(width: 210)

                Text("拖动条目到左侧文件夹即可归类，也可把浏览器里的网址直接拖进来")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)

            Divider()

            contentList
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var contentList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(subFolders) { folder in
                    FolderListRow(
                        folder: folder,
                        count: library.entries(in: folder.id).count,
                        onOpen: {
                            selectedFolder = folder.id
                            selectedEntries.removeAll()
                        },
                        onDropProviders: { providers in
                            handleDrop(providers, into: folder.id)
                        }
                    )
                }

                ForEach(visibleEntries) { entry in
                    EntryRowView(
                        entry: entry,
                        isSelected: selectedEntries.contains(entry.id),
                        dragIDs: dragIDs(for: entry),
                        onSelect: { commandKeyDown in
                            select(entry, commandKeyDown: commandKeyDown)
                        },
                        onOpen: { Permission.openInBrowser(entry.url) },
                        onCopy: {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(entry.url, forType: .string)
                            store.show("已复制链接", isError: false)
                        },
                        onDelete: { store.deleteEntries([entry.id]); selectedEntries.remove(entry.id) }
                    )
                }

                if visibleEntries.isEmpty && subFolders.isEmpty {
                    emptyState
                }
            }
            .padding(.vertical, 6)
        }
        .background(
            ZStack {
                Color(nsColor: .textBackgroundColor)
                if mainAreaTargeted {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
        )
        .onDrop(of: BookmarkDrag.acceptedTypes, isTargeted: $mainAreaTargeted) { providers in
            handleDrop(providers, into: selectedFolder)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "folder")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text(searchText.isEmpty ? "这个文件夹还是空的" : "没有匹配的书签")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text("把网址从 Safari 或任意 App 拖到这里，\n或把其他文件夹里的条目拖进来")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
    }

    // MARK: 详情面板

    @ViewBuilder
    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let entry = singleSelectedEntry {
                    EntryInspector(store: store, entry: entry)
                } else if let folderID = selectedFolder,
                          let folder = library.folders.first(where: { $0.id == folderID }) {
                    FolderInspector(store: store, folder: folder)
                } else if selectedEntries.count > 1 {
                    Text("已选中 \(selectedEntries.count) 项")
                        .font(.system(size: 13, weight: .semibold))
                    Text("可以一起拖到左侧某个文件夹，或在下方删除。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button("删除所选", role: .destructive) {
                        store.deleteEntries(selectedEntries)
                        selectedEntries.removeAll()
                    }
                    .controlSize(.small)
                } else {
                    RootInspector(store: store)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var singleSelectedEntry: BookmarkEntry? {
        guard selectedEntries.count == 1, let id = selectedEntries.first else { return nil }
        return library.entries.first(where: { $0.id == id })
    }

    // MARK: 选择与操作

    private func selectDefaultFolderIfNeeded() {
        guard selectedFolder == nil,
              library.entries(in: nil).isEmpty,
              let first = library.children(of: nil).first else { return }
        selectedFolder = first.id
    }

    private func pruneSelection() {
        let existing = Set(library.entries.map { $0.id })
        selectedEntries.formIntersection(existing)
    }

    private func dragIDs(for entry: BookmarkEntry) -> [UUID] {
        selectedEntries.contains(entry.id) && selectedEntries.count > 1
            ? Array(selectedEntries)
            : [entry.id]
    }

    private func select(_ entry: BookmarkEntry, commandKeyDown: Bool) {
        if commandKeyDown {
            if selectedEntries.contains(entry.id) { selectedEntries.remove(entry.id) }
            else { selectedEntries.insert(entry.id) }
        } else {
            selectedEntries = [entry.id]
        }
    }

    private func createFolder(parent: UUID?) {
        let folder = store.createFolder(name: "新建文件夹", parent: parent)
        selectedFolder = folder.id
        selectedEntries.removeAll()
        expandedFolders.insert(parent ?? folder.id)
        if let parent { expandedFolders.insert(parent) } else { expandedFolders.insert(folder.id) }
    }

    // MARK: 拖放

    private func handleDrop(_ providers: [NSItemProvider], into folder: UUID?) -> Bool {
        guard !providers.isEmpty else { return false }

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(BookmarkDrag.typeIdentifier) {
                provider.loadDataRepresentation(forTypeIdentifier: BookmarkDrag.typeIdentifier) { data, _ in
                    guard let data else { return }
                    let ids = BookmarkDrag.decodeIDs(data)
                    guard !ids.isEmpty else { return }
                    Task { @MainActor in
                        store.moveEntries(ids, to: folder)
                    }
                }
            } else {
                BookmarkDrag.loadWebURLs(from: provider) { urls in
                    guard !urls.isEmpty else {
                        Task { @MainActor in
                            store.show("这个拖拽内容里没有可识别的网址", isError: true)
                        }
                        return
                    }
                    Task { @MainActor in
                        for url in urls {
                            store.addBookmark(url: url, title: "", to: folder)
                        }
                        store.show("已收藏 \(urls.count) 个网址到「\(store.library.folderPath(folder))」", isError: false)
                    }
                }
            }
        }
        return true
    }
}

// MARK: - 侧栏行

struct FolderRowView: View {

    let node: FolderNode
    let isSelected: Bool
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onSelect: () -> Void
    let onDropProviders: ([NSItemProvider]) -> Bool

    @State private var isTargeted = false

    var body: some View {
        HStack(spacing: 5) {
            if node.hasChildren {
                Button(action: onToggleExpand) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary.opacity(0.7))
            } else {
                Spacer().frame(width: 12)
            }

            Image(systemName: node.isRoot ? "book" : "folder.fill")
                .font(.system(size: 11))
                .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                .frame(width: 15)

            Text(node.name)
                .font(.system(size: 12, weight: node.isRoot ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if node.count > 0 {
                Text("\(node.count)")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.white.opacity(0.75) : Color.secondary)
            }
        }
        .padding(.leading, CGFloat(node.depth) * 12 + 6)
        .padding(.trailing, 8)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.accentColor : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 1.4, dash: [4, 3]))
                .opacity(isTargeted ? 1 : 0)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onDrop(of: BookmarkDrag.acceptedTypes, isTargeted: $isTargeted) { providers in
            onDropProviders(providers)
        }
        .animation(.easeOut(duration: 0.12), value: isTargeted)
        .help(node.isRoot ? "根目录" : "把条目拖到这里可移入该文件夹")
    }
}

// MARK: - 列表中的文件夹行

struct FolderListRow: View {

    let folder: BookmarkFolder
    let count: Int
    let onOpen: () -> Void
    let onDropProviders: ([NSItemProvider]) -> Bool

    @State private var isTargeted = false
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.fill")
                .font(.system(size: 14))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.12)))

            Text(folder.name)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)

            Spacer()

            Text("\(count) 项")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Image(systemName: "chevron.right")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovering ? Color.secondary.opacity(0.07) : Color.clear)
                .padding(.horizontal, 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.accentColor.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                .opacity(isTargeted ? 1 : 0)
                .padding(.horizontal, 8)
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2, perform: onOpen)
        .onTapGesture(perform: onOpen)
        .onDrop(of: BookmarkDrag.acceptedTypes, isTargeted: $isTargeted) { providers in
            onDropProviders(providers)
        }
        .help("拖条目到这里可移入「\(folder.name)」")
    }
}

// MARK: - 条目行

struct EntryRowView: View {

    let entry: BookmarkEntry
    let isSelected: Bool
    let dragIDs: [UUID]
    let onSelect: (Bool) -> Void
    let onOpen: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            SiteTile(domain: entry.domain, size: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.displayTitle)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Text(entry.url)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if let added = entry.added {
                Text(DateFmt.shared.day(added))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(backgroundColor)
                .padding(.horizontal, 8)
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture {
            onSelect(NSEvent.modifierFlags.contains(.command))
        }
        .onTapGesture(count: 2, perform: onOpen)
        .contextMenu {
            Button("在浏览器中打开", action: onOpen)
            Button("复制链接", action: onCopy)
            Divider()
            Button("删除", role: .destructive, action: onDelete)
        }
        .onDrag {
            BookmarkDrag.provider(for: dragIDs, title: entry.displayTitle)
        } preview: {
            HStack(spacing: 6) {
                SiteTile(domain: entry.domain, size: 18)
                Text(entry.displayTitle)
                    .font(.system(size: 11))
                    .lineLimit(1)
            }
            .padding(6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var backgroundColor: Color {
        if isSelected { return Color.accentColor.opacity(0.16) }
        if isHovering { return Color.secondary.opacity(0.07) }
        return .clear
    }
}

// MARK: - 站点色块

struct SiteTile: View {

    let domain: String
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [color.opacity(0.95), color.opacity(0.72)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .frame(width: size, height: size)
            .overlay(
                Text(letter)
                    .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            )
    }

    private var letter: String {
        guard let first = domain.first(where: { $0.isLetter }) else { return "?" }
        return String(first).uppercased()
    }

    private var color: Color {
        let palette: [Color] = [
            Color(red: 0.00, green: 0.44, blue: 0.88),
            Color(red: 0.98, green: 0.36, blue: 0.36),
            Color(red: 0.20, green: 0.66, blue: 0.44),
            Color(red: 0.62, green: 0.36, blue: 0.90),
            Color(red: 0.96, green: 0.60, blue: 0.14),
            Color(red: 0.10, green: 0.62, blue: 0.72)
        ]
        let hash = domain.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
    }
}

// MARK: - 详情：条目

struct EntryInspector: View {

    @ObservedObject var store: Store
    let entry: BookmarkEntry

    @State private var titleDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SiteTile(domain: entry.domain, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.domain.isEmpty ? "未知网站" : entry.domain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(store.library.folderPath(entry.folderID))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("标题").font(.system(size: 10)).foregroundStyle(.secondary)
                TextField("标题", text: $titleDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .onSubmit { commitTitle() }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("网址").font(.system(size: 10)).foregroundStyle(.secondary)
                Text(entry.url)
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("所属文件夹").font(.system(size: 10)).foregroundStyle(.secondary)
                Picker("", selection: Binding(
                    get: { entry.folderID },
                    set: { newValue in
                        store.moveEntries([entry.id], to: newValue)
                    }
                )) {
                    ForEach(folderChoices, id: \.key) { choice in
                        Text(choice.title).tag(choice.id as UUID?)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .font(.system(size: 11))
            }

            if let added = entry.added {
                HStack(spacing: 4) {
                    Text("添加于").font(.system(size: 10)).foregroundStyle(.secondary)
                    Text(DateFmt.shared.string(added)).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                }
            }

            Divider()

            HStack(spacing: 8) {
                Button {
                    Permission.openInBrowser(entry.url)
                } label: {
                    Label("打开", systemImage: "arrow.up.right.square")
                        .font(.system(size: 11))
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.url, forType: .string)
                    store.show("已复制链接", isError: false)
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.system(size: 11))
                }
            }
            .controlSize(.small)

            Button(role: .destructive) {
                store.deleteEntries([entry.id])
            } label: {
                Label("删除这个书签", systemImage: "trash")
                    .font(.system(size: 11))
            }
            .controlSize(.small)

            Spacer(minLength: 0)
        }
        .task(id: entry.id) {
            titleDraft = entry.displayTitle
        }
        .onChange(of: entry.title) { newValue in
            if titleDraft.isEmpty { titleDraft = newValue }
        }
    }

    private func commitTitle() {
        store.renameEntry(entry.id, title: titleDraft)
    }

    private var folderChoices: [FolderChoice] {
        store.library.menuItems().map { FolderChoice(id: $0.folderID, title: $0.title) }
    }
}

struct FolderChoice {
    let id: UUID?
    let title: String
    var key: String { id?.uuidString ?? "root" }
}

// MARK: - 详情：文件夹

struct FolderInspector: View {

    @ObservedObject var store: Store
    let folder: BookmarkFolder

    @State private var nameDraft = ""
    @State private var showDeleteConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
                VStack(alignment: .leading, spacing: 2) {
                    Text("文件夹").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Text("\(store.library.entries(in: folder.id).count) 项 · 子文件夹 \(store.library.children(of: folder.id).count) 个")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("名称").font(.system(size: 10)).foregroundStyle(.secondary)
                TextField("文件夹名称", text: $nameDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .onSubmit { store.renameFolder(folder.id, name: nameDraft) }
            }

            Text(store.library.folderPath(folder.id))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)

            Divider()

            Button {
                store.createFolder(name: "新建文件夹", parent: folder.id)
            } label: {
                Label("新建子文件夹", systemImage: "folder.badge.plus")
                    .font(.system(size: 11))
            }
            .controlSize(.small)

            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Label("删除文件夹", systemImage: "trash")
                    .font(.system(size: 11))
            }
            .controlSize(.small)

            Text("删除后，文件夹里的书签也会一并移除。")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)

            Spacer(minLength: 0)
        }
        .task(id: folder.id) {
            nameDraft = folder.name
        }
        .confirmationDialog("删除「\(folder.name)」？", isPresented: $showDeleteConfirm) {
            Button("删除文件夹及其内容", role: .destructive) {
                store.deleteFolder(folder.id)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("该文件夹及其 \(store.library.countInAllDescendants(folder.id)) 个书签会被移除，此操作不可撤销。")
        }
    }
}

// MARK: - 详情：根目录

struct RootInspector: View {

    @ObservedObject var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "book")
                .font(.system(size: 20))
                .foregroundStyle(Color.accentColor)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))

            Text("所有书签")
                .font(.system(size: 13, weight: .semibold))
            Text("\(store.library.entries.count) 个书签 · \(store.library.folders.count) 个文件夹")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)

            Divider()

            Text("从 Safari 导入的书签会按原文件夹结构放在这里。\n新建的文件夹和拖拽整理只保存在本机，不影响 Safari 本身。")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
    }
}
