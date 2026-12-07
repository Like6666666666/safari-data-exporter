//
//  SafariData.swift
//  Safari 数据导出器
//
//  读取 Safari 的 History.db（SQLite）与 Bookmarks.plist（二进制 plist）
//

import Foundation
import SQLite3

enum SafariData {

    // MARK: - 路径

    /// 允许通过环境变量覆盖，便于自测与备份分析
    static var historyPath: String {
        if let custom = ProcessInfo.processInfo.environment["SAFARI_DATA_HISTORY_PATH"], !custom.isEmpty {
            return (custom as NSString).expandingTildeInPath
        }
        return historyCandidates[0]
    }

    static var bookmarksPath: String {
        if let custom = ProcessInfo.processInfo.environment["SAFARI_DATA_BOOKMARKS_PATH"], !custom.isEmpty {
            return (custom as NSString).expandingTildeInPath
        }
        return bookmarkCandidates[0]
    }

    /// 不同 macOS 版本可能存放的位置，按优先级排序
    static var historyCandidates: [String] {
        if let custom = ProcessInfo.processInfo.environment["SAFARI_DATA_HISTORY_PATH"], !custom.isEmpty {
            return [(custom as NSString).expandingTildeInPath]
        }
        let home = NSHomeDirectory()
        return [
            home + "/Library/Safari/History.db",
            home + "/Library/Containers/com.apple.Safari/Data/Library/Safari/History.db"
        ]
    }

    static var bookmarkCandidates: [String] {
        if let custom = ProcessInfo.processInfo.environment["SAFARI_DATA_BOOKMARKS_PATH"], !custom.isEmpty {
            return [(custom as NSString).expandingTildeInPath]
        }
        let home = NSHomeDirectory()
        return [
            home + "/Library/Safari/Bookmarks.plist",
            home + "/Library/Safari/Bookmarks.plist.backup",
            home + "/Library/Containers/com.apple.Safari/Data/Library/Safari/Bookmarks.plist"
        ]
    }

    // MARK: - 总入口

    static func loadSnapshot() -> SafariSnapshot {
        var snapshot = SafariSnapshot()
        snapshot.historyPath = historyPath
        snapshot.bookmarksPath = bookmarksPath

        var historyError: Error?
        for candidate in historyCandidates {
            do {
                snapshot.visits = try readHistory(at: candidate)
                snapshot.historyPath = candidate
                historyError = nil
                break
            } catch {
                if historyError == nil { historyError = error }
                // 权限问题优先级最高，直接记录
                if let exportError = error as? ExportError, exportError.needsFullDiskAccess {
                    historyError = error
                    break
                }
            }
        }

        if let error = historyError {
            snapshot.historyError = error.localizedDescription
            if let exportError = error as? ExportError, exportError.needsFullDiskAccess {
                snapshot.historyPermissionDenied = true
            }
        }

        var bookmarkError: Error?
        for candidate in bookmarkCandidates {
            do {
                snapshot.bookmarks = try readBookmarks(at: candidate)
                snapshot.bookmarksPath = candidate
                bookmarkError = nil
                break
            } catch {
                if bookmarkError == nil { bookmarkError = error }
                if let exportError = error as? ExportError, exportError.needsFullDiskAccess {
                    bookmarkError = error
                    break
                }
            }
        }

        if let error = bookmarkError {
            snapshot.bookmarksError = error.localizedDescription
            if let exportError = error as? ExportError, exportError.needsFullDiskAccess {
                snapshot.bookmarkPermissionDenied = true
            }
        }

        return snapshot
    }

    // MARK: - 历史记录

    /// Core Data 时间戳基准：2001-01-01 00:00:00 UTC
    static let appleEpochOffset: TimeInterval = 978_307_200

    static func readHistory(at path: String) throws -> [Visit] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { throw ExportError.notFound(path) }

        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("SafariDataExporter-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        // Safari 运行中会锁库，先复制一份再读，避免影响浏览器
        let copy = tempDir.appendingPathComponent("History.db")
        do {
            try fm.copyItem(atPath: path, toPath: copy.path)
        } catch {
            if isPermissionError(error) { throw ExportError.permissionDenied(path) }
            // 复制失败（例如空间不足）时退回只读直连
            return try queryHistory(at: path)
        }

        for suffix in ["-wal", "-shm"] {
            let source = path + suffix
            if fm.fileExists(atPath: source) {
                try? fm.copyItem(atPath: source, toPath: copy.path + suffix)
            }
        }

        return try queryHistory(at: copy.path)
    }

    private static func queryHistory(at path: String) throws -> [Visit] {
        var db: OpaquePointer?
        let openResult = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)

        guard openResult == SQLITE_OK, let handle = db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开数据库"
            sqlite3_close(db)
            if message.lowercased().contains("unable to open") || message.lowercased().contains("authorization") {
                throw ExportError.permissionDenied(path)
            }
            throw ExportError.database(message)
        }
        defer { sqlite3_close(handle) }

        let sql = """
        SELECT v.visit_time, IFNULL(v.title, ''), i.url
        FROM history_visits v
        JOIN history_items i ON i.id = v.history_item
        WHERE i.url IS NOT NULL AND i.url <> ''
        ORDER BY v.visit_time DESC
        """

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let stmt = statement else {
            throw ExportError.database(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(stmt) }

        var visits: [Visit] = []
        visits.reserveCapacity(4096)

        while sqlite3_step(stmt) == SQLITE_ROW {
            let rawTime = sqlite3_column_double(stmt, 0)
            let title = text(stmt, 1)
            let url = text(stmt, 2)
            guard !url.isEmpty else { continue }
            let date = Date(timeIntervalSince1970: rawTime + appleEpochOffset)
            visits.append(Visit(date: date, title: title, url: url))
        }

        return visits
    }

    private static func text(_ stmt: OpaquePointer, _ column: Int32) -> String {
        guard let raw = sqlite3_column_text(stmt, column) else { return "" }
        return String(cString: UnsafeRawPointer(raw).assumingMemoryBound(to: CChar.self))
    }

    // MARK: - 书签

    static func readBookmarks(at path: String) throws -> [Bookmark] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { throw ExportError.notFound(path) }

        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe])
        } catch {
            if isPermissionError(error) { throw ExportError.permissionDenied(path) }
            throw ExportError.unreadable(path)
        }

        let propertyList: Any
        do {
            propertyList = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw ExportError.invalidBookmarks(error.localizedDescription)
        }

        guard let root = propertyList as? [String: Any] else {
            throw ExportError.invalidBookmarks("顶层结构不是字典")
        }

        var result: [Bookmark] = []
        parseBookmarkNode(root, folderPath: [], into: &result)

        return result.sorted { lhs, rhs in
            if lhs.folder == rhs.folder {
                return lhs.displayTitle.localizedCompare(rhs.displayTitle) == .orderedAscending
            }
            return lhs.folder.localizedCompare(rhs.folder) == .orderedAscending
        }
    }

    private static func parseBookmarkNode(_ node: [String: Any], folderPath: [String], into result: inout [Bookmark]) {
        let type = node["WebBookmarkType"] as? String ?? ""
        let title = (node["Title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        switch type {
        case "WebBookmarkTypeLeaf":
            guard let rawURL = node["URLString"] as? String else { return }
            let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedURL.isEmpty else { return }

            var added: Date?
            if let nonSync = node["ReadingListNonSync"] as? [String: Any], let stamp = nonSync["DateAdded"] as? Double {
                added = Date(timeIntervalSince1970: stamp + appleEpochOffset)
            }

            result.append(Bookmark(
                folder: folderPath.joined(separator: " / "),
                title: title,
                url: trimmedURL,
                added: added
            ))

        case "WebBookmarkTypeList", "WebBookmarkTypeProxy":
            let children = node["Children"] as? [[String: Any]] ?? []
            var nextPath = folderPath
            // proxy 是「历史记录」「阅读列表」这类系统节点，也把可读名字带进路径
            if !title.isEmpty {
                let name = localizeFolderName(title) ?? title
                // 避免出现「个人收藏 / 个人收藏」这类重复层级
                if nextPath.last != name {
                    nextPath.append(name)
                }
            }
            for child in children {
                parseBookmarkNode(child, folderPath: nextPath, into: &result)
            }

        default:
            // 未知类型：如果带 URL 也收下
            if let rawURL = node["URLString"] as? String, !rawURL.isEmpty {
                result.append(Bookmark(
                    folder: folderPath.joined(separator: " / "),
                    title: title,
                    url: rawURL,
                    added: nil
                ))
            }
        }
    }

    private static func localizeFolderName(_ name: String) -> String? {
        switch name {
        case "BookmarksBar": return "个人收藏"
        case "BookmarksMenu": return "书签菜单"
        case "com.apple.ReadingList": return "阅读列表"
        case "History": return "历史记录"
        case "Bookmarks": return "书签"
        case "TabGroup": return "标签页组"
        default: return nil
        }
    }

    // MARK: - 统计

    static func stats(visits: [Visit], bookmarks: [Bookmark]) -> SnapshotStats {
        var stats = SnapshotStats()
        stats.visitCount = visits.count
        stats.bookmarkCount = bookmarks.count

        var urls = Set<String>()
        var domains: [String: Int] = [:]
        for visit in visits {
            urls.insert(visit.url)
            let domain = visit.domain
            if !domain.isEmpty {
                domains[domain, default: 0] += 1
            }
        }

        stats.uniqueURLCount = urls.count
        stats.uniqueDomainCount = domains.count
        stats.earliestVisit = visits.last?.date
        stats.latestVisit = visits.first?.date

        stats.topDomains = domains
            .sorted { lhs, rhs in
                if lhs.value == rhs.value { return lhs.key < rhs.key }
                return lhs.value > rhs.value
            }
            .prefix(12)
            .map { DomainCount(domain: $0.key, count: $0.value) }

        let folders = Set(bookmarks.map { $0.folder })
        stats.folderCount = folders.count

        return stats
    }

    // MARK: - 辅助

    private static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain { return ns.code == NSFileReadNoPermissionError }
        if ns.domain == NSPOSIXErrorDomain { return ns.code == Int(EPERM) || ns.code == Int(EACCES) }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionError(underlying)
        }
        return false
    }
}
