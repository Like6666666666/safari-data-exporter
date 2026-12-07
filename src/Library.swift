//
//  Library.swift
//  Safari 数据导出器
//
//  可编辑的本地书签库：文件夹树、拖拽归类、持久化、Safari 可导入格式导出
//

import Foundation
import AppKit
import UniformTypeIdentifiers

// MARK: - 文件夹

struct BookmarkFolder: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var parentID: UUID?
    var isSystem: Bool
    var sortIndex: Int

    init(id: UUID = UUID(), name: String, parentID: UUID?, isSystem: Bool = false, sortIndex: Int = 0) {
        self.id = id
        self.name = name
        self.parentID = parentID
        self.isSystem = isSystem
        self.sortIndex = sortIndex
    }
}

// MARK: - 条目

struct BookmarkEntry: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var folderID: UUID?
    var title: String
    var url: String
    var added: Date?
    var sortIndex: Int

    init(id: UUID = UUID(), folderID: UUID?, title: String, url: String, added: Date? = nil, sortIndex: Int = 0) {
        self.id = id
        self.folderID = folderID
        self.title = title
        self.url = url
        self.added = added
        self.sortIndex = sortIndex
    }

    var domain: String { URLTools.domain(of: url) }
    var displayTitle: String { title.isEmpty ? url : title }
}

// MARK: - 侧栏节点

struct FolderNode: Identifiable, Hashable {
    let key: String
    let folder: BookmarkFolder?
    let name: String
    let depth: Int
    let count: Int
    let hasChildren: Bool

    var id: String { key }
    var folderID: UUID? { folder?.id }
    var isRoot: Bool { folder == nil }
}

// MARK: - 书签库

struct BookmarkLibrary: Codable, Sendable {

    var folders: [BookmarkFolder] = []
    var entries: [BookmarkEntry] = []
    var seededAt: Date?
    var rootName: String = "所有书签"

    init() {}

    // MARK: 查询

    func children(of parent: UUID?) -> [BookmarkFolder] {
        folders
            .filter { $0.parentID == parent }
            .sorted { lhs, rhs in
                if lhs.sortIndex == rhs.sortIndex { return lhs.name.localizedCompare(rhs.name) == .orderedAscending }
                return lhs.sortIndex < rhs.sortIndex
            }
    }

    func childFoldersWithCount(of parent: UUID?) -> [(folder: BookmarkFolder, count: Int)] {
        children(of: parent).map { folder in
            (folder, entries.filter { $0.folderID == folder.id }.count)
        }
    }

    /// 侧栏完整扁平列表（含深度），由界面根据展开状态过滤
    func outline(expanded: Set<UUID>) -> [FolderNode] {
        var nodes: [FolderNode] = []

        func walk(parent: UUID?, depth: Int) {
            for folder in children(of: parent) {
                let count = entries.filter { $0.folderID == folder.id }.count
                let hasKids = !children(of: folder.id).isEmpty
                nodes.append(FolderNode(
                    key: folder.id.uuidString,
                    folder: folder,
                    name: folder.name,
                    depth: depth,
                    count: count,
                    hasChildren: hasKids
                ))
                if hasKids && expanded.contains(folder.id) {
                    walk(parent: folder.id, depth: depth + 1)
                }
            }
        }

        let rootCount = entries.filter { $0.folderID == nil }.count
        nodes.append(FolderNode(
            key: "root",
            folder: nil,
            name: rootName,
            depth: 0,
            count: rootCount,
            hasChildren: !children(of: nil).isEmpty
        ))
        if true {
            walk(parent: nil, depth: 1)
        }
        return nodes
    }

    func entries(in folder: UUID?, recursive: Bool = false) -> [BookmarkEntry] {
        let target: Set<UUID> = {
            guard recursive, let folder else { return [] }
            return Set([folder] + descendants(of: folder))
        }()

        let matched = entries.filter { entry in
            if let folderID = entry.folderID {
                return recursive ? target.contains(folderID) : folderID == folder
            }
            return folder == nil && !recursive
        }

        return matched.sorted { lhs, rhs in
            if lhs.sortIndex == rhs.sortIndex {
                return lhs.displayTitle.localizedCompare(rhs.displayTitle) == .orderedAscending
            }
            return lhs.sortIndex < rhs.sortIndex
        }
    }

    func descendants(of folder: UUID) -> [UUID] {
        var result: [UUID] = []
        var stack: [UUID] = [folder]
        while let current = stack.popLast() {
            for child in folders where child.parentID == current {
                result.append(child.id)
                stack.append(child.id)
            }
        }
        return result
    }

    func folderPath(_ folderID: UUID?) -> String {
        guard let folderID else { return rootName }
        var parts: [String] = []
        var current: UUID? = folderID
        var guardCount = 0
        while let id = current, guardCount < 64 {
            guard let folder = folders.first(where: { $0.id == id }) else { break }
            parts.insert(folder.name, at: 0)
            current = folder.parentID
            guardCount += 1
        }
        return parts.joined(separator: " / ")
    }

    func folder(named name: String, parent: UUID?) -> BookmarkFolder? {
        children(of: parent).first { $0.name == name }
    }

    func countInAllDescendants(_ folder: UUID) -> Int {
        let ids = Set([folder] + descendants(of: folder))
        return entries.filter { entry in
            guard let folderID = entry.folderID else { return false }
            return ids.contains(folderID)
        }.count
    }

    func isDescendant(_ candidate: UUID, of ancestor: UUID) -> Bool {
        descendants(of: ancestor).contains(candidate)
    }

    // MARK: 修改

    mutating func addEntry(url: String, title: String, to folder: UUID?, added: Date? = Date()) {
        let index = (entries.filter { $0.folderID == folder }.map { $0.sortIndex }.max() ?? -1) + 1
        entries.append(BookmarkEntry(
            folderID: folder,
            title: title.isEmpty ? URLTools.domain(of: url) : title,
            url: url,
            added: added,
            sortIndex: index
        ))
    }

    mutating func move(_ ids: [UUID], to folder: UUID?) {
        let index = (entries.filter { $0.folderID == folder }.map { $0.sortIndex }.max() ?? -1) + 1
        var offset = 0
        for id in ids {
            guard let position = entries.firstIndex(where: { $0.id == id }) else { continue }
            entries[position].folderID = folder
            entries[position].sortIndex = index + offset
            offset += 1
        }
    }

    mutating func remove(_ ids: [UUID]) {
        let removing = Set(ids)
        entries.removeAll { removing.contains($0.id) }
    }

    mutating func rename(entry id: UUID, title: String) {
        guard let position = entries.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        entries[position].title = trimmed.isEmpty ? URLTools.domain(of: entries[position].url) : trimmed
    }

    mutating func updateEntry(_ id: UUID, mutate: (inout BookmarkEntry) -> Void) {
        guard let position = entries.firstIndex(where: { $0.id == id }) else { return }
        mutate(&entries[position])
    }

    @discardableResult
    mutating func createFolder(name: String, parent: UUID?) -> BookmarkFolder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "新建文件夹" : trimmed
        let index = (folders.filter { $0.parentID == parent }.map { $0.sortIndex }.max() ?? -1) + 1
        let folder = BookmarkFolder(name: finalName, parentID: parent, sortIndex: index)
        folders.append(folder)
        return folder
    }

    mutating func rename(folder id: UUID, name: String) {
        guard let position = folders.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        folders[position].name = trimmed
    }

    /// 删除文件夹及其全部子文件夹、条目
    mutating func removeFolder(_ id: UUID) {
        let doomedFolders = Set([id] + descendants(of: id))
        folders.removeAll { doomedFolders.contains($0.id) }
        entries.removeAll { entry in
            guard let folderID = entry.folderID else { return false }
            return doomedFolders.contains(folderID)
        }
    }

    // MARK: 导出

    func allBookmarks() -> [Bookmark] {
        entries
            .map { entry in
                Bookmark(
                    folder: folderPath(entry.folderID),
                    title: entry.title,
                    url: entry.url,
                    added: entry.added
                )
            }
            .sorted { lhs, rhs in
                if lhs.folder == rhs.folder {
                    return lhs.displayTitle.localizedCompare(rhs.displayTitle) == .orderedAscending
                }
                return lhs.folder.localizedCompare(rhs.folder) == .orderedAscending
            }
    }

    /// Safari / 主流浏览器都能导入的 Netscape 书签 HTML
    func netscapeHTML(generatedAt: Date = Date()) -> String {
        var output = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <!-- This is an automatically generated file.
             It will be read and overwritten.
             DO NOT EDIT! -->
        <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
        <TITLE>Bookmarks</TITLE>
        <H1>Bookmarks</H1>
        <DL><p>

        """

        func renderFolders(parent: UUID?, indent: String) -> String {
            var text = ""
            for folder in children(of: parent) {
                text += "\(indent)<DT><H3>\(TextTools.htmlEscape(folder.name))</H3>\n"
                text += "\(indent)<DL><p>\n"
                for entry in entries(in: folder.id) {
                    text += "\(indent)    <DT><A HREF=\"\(TextTools.htmlEscape(entry.url))\""
                    if let added = entry.added {
                        text += " ADD_DATE=\"\(Int(added.timeIntervalSince1970))\""
                    }
                    text += ">\(TextTools.htmlEscape(entry.displayTitle))</A>\n"
                }
                text += renderFolders(parent: folder.id, indent: indent + "    ")
                text += "\(indent)</DL><p>\n"
            }
            return text
        }

        for entry in entries(in: nil) {
            output += "    <DT><A HREF=\"\(TextTools.htmlEscape(entry.url))\""
            if let added = entry.added {
                output += " ADD_DATE=\"\(Int(added.timeIntervalSince1970))\""
            }
            output += ">\(TextTools.htmlEscape(entry.displayTitle))</A>\n"
        }
        output += renderFolders(parent: nil, indent: "    ")
        output += "</DL><p>\n"
        return output
    }

    /// 菜单用的扁平文件夹列表（用缩进表示层级）
    func menuItems() -> [(title: String, folderID: UUID?)] {
        var items: [(String, UUID?)] = [(rootName, nil)]
        func walk(parent: UUID?, depth: Int) {
            for folder in children(of: parent) {
                let prefix = String(repeating: "　", count: depth)
                items.append((prefix + folder.name, folder.id))
                walk(parent: folder.id, depth: depth + 1)
            }
        }
        walk(parent: nil, depth: 0)
        return items
    }

    // MARK: 从 Safari 播种

    static func seeded(from bookmarks: [Bookmark]) -> BookmarkLibrary {
        var library = BookmarkLibrary()
        library.seededAt = Date()

        var folderCache: [String: UUID] = [:]

        for bookmark in bookmarks {
            let components = bookmark.folder
                .split(separator: " / ")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && $0 != "（根目录）" }

            var parent: UUID?
            var key = ""
            for component in components {
                key += (key.isEmpty ? "" : "/") + component
                if let existing = folderCache[key] {
                    parent = existing
                    continue
                }
                let folder = library.createFolder(name: component, parent: parent)
                folderCache[key] = folder.id
                parent = folder.id
            }

            library.entries.append(BookmarkEntry(
                folderID: parent,
                title: bookmark.title,
                url: bookmark.url,
                added: bookmark.added,
                sortIndex: library.entries.count
            ))
        }

        return library
    }
}

// MARK: - 持久化

enum BookmarkLibraryStore {

    static var directoryURL: URL {
        if let custom = ProcessInfo.processInfo.environment["SAFARI_DATA_LIBRARY_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return support.appendingPathComponent("Safari数据导出器", isDirectory: true)
    }

    static var fileURL: URL {
        directoryURL.appendingPathComponent("bookmarks-library.json")
    }

    static func load() -> BookmarkLibrary? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(BookmarkLibrary.self, from: data)
    }

    static func save(_ library: BookmarkLibrary) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(library)
        try data.write(to: fileURL, options: .atomic)
    }

    static func reset() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

// MARK: - 拖拽支持

enum BookmarkDrag {

    static let typeIdentifier = "com.leo.safaridataexporter.bookmark-items"
    static let itemUTI = UTType(exportedAs: typeIdentifier)

    static var acceptedTypes: [UTType] {
        [itemUTI, .url, .text, .plainText]
    }

    /// 内部拖拽：携带条目 id
    static func provider(for ids: [UUID], title: String) -> NSItemProvider {
        let provider = NSItemProvider()
        let payload = (try? JSONEncoder().encode(ids)) ?? Data()

        provider.registerDataRepresentation(forTypeIdentifier: typeIdentifier, visibility: .ownProcess) { completion in
            completion(payload, nil)
            return nil
        }

        // 同时提供文本，拖到外部 App 时不至于变成空内容
        provider.registerObject(title as NSString, visibility: .all)
        return provider
    }

    static func decodeIDs(_ data: Data) -> [UUID] {
        (try? JSONDecoder().decode([UUID].self, from: data)) ?? []
    }

    /// 外部拖入：从任意 App 取出一个或多个网址
    static func loadWebURLs(from provider: NSItemProvider, completion: @escaping @Sendable ([String]) -> Void) {
        let box = ProviderBox(provider: provider)

        if box.provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            box.provider.loadItem(forTypeIdentifier: UTType.url.identifier) { item, _ in
                if let urls = urlsFrom(item: item), !urls.isEmpty {
                    completion(urls)
                    return
                }
                loadText(box: box, completion: completion)
            }
            return
        }

        loadText(box: box, completion: completion)
    }

    private static func loadText(box: ProviderBox, completion: @escaping @Sendable ([String]) -> Void) {
        let textTypes = [UTType.plainText.identifier, UTType.text.identifier]
        for type in textTypes where box.provider.hasItemConformingToTypeIdentifier(type) {
            box.provider.loadItem(forTypeIdentifier: type) { item, _ in
                completion(urlsFrom(item: item) ?? [])
            }
            return
        }
        completion([])
    }

    private static func urlsFrom(item: NSSecureCoding?) -> [String]? {
        var raw: String?
        if let url = item as? URL { raw = url.absoluteString }
        else if let url = item as? NSURL { raw = url.absoluteString }
        else if let data = item as? Data { raw = String(data: data, encoding: .utf8) }
        else if let text = item as? String { raw = text }
        else if let attributed = item as? NSAttributedString { raw = attributed.string }

        guard let raw else { return nil }
        let candidates = raw
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map(String.init)

        let normalized = candidates.compactMap { normalizedURL(from: $0) }
        return normalized.isEmpty ? nil : normalized
    }

    static func normalizedURL(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count < 2048 else { return nil }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return trimmed
        }
        if lower.hasPrefix("file://") {
            return trimmed
        }
        if lower.hasPrefix("www.") || looksLikeDomain(trimmed) {
            return "https://" + trimmed
        }
        return nil
    }

    private static func looksLikeDomain(_ text: String) -> Bool {
        guard !text.contains(" ") else { return false }
        let pattern = #"^[\w\-]+(\.[\w\-]+)+(:\d+)?(/[^\s]*)?$"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }
}

/// 让 NSItemProvider 能在 @Sendable 闭包里安全传递
private final class ProviderBox: @unchecked Sendable {
    let provider: NSItemProvider
    init(provider: NSItemProvider) { self.provider = provider }
}
