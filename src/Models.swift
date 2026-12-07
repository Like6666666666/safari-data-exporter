//
//  Models.swift
//  Safari 数据导出器
//
//  数据模型、错误类型、格式化工具、权限引导
//

import Foundation
import AppKit

// MARK: - 域名解析

enum URLTools {

    /// 从 URL 中提取主域名（去掉 www. 前缀，统一小写）
    static func domain(of string: String) -> String {
        guard !string.isEmpty else { return "" }
        if let host = URL(string: string)?.host, !host.isEmpty {
            return normalize(host)
        }
        // 兜底：手工解析非常规 URL
        var s = string
        if let range = s.range(of: "://") { s = String(s[range.upperBound...]) }
        if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
        if let at = s.lastIndex(of: "@") { s = String(s[s.index(after: at)...]) }
        if let colon = s.firstIndex(of: ":") { s = String(s[..<colon]) }
        return normalize(s)
    }

    private static func normalize(_ host: String) -> String {
        var h = host.lowercased()
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    static func isWebURL(_ string: String) -> Bool {
        let lower = string.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }
}

// MARK: - 数据模型

struct Visit: Identifiable, Hashable, Sendable {
    let id: UUID
    let date: Date
    let title: String
    let url: String

    init(date: Date, title: String, url: String) {
        self.id = UUID()
        self.date = date
        self.title = title
        self.url = url
    }

    var displayTitle: String { title.isEmpty ? url : title }
    var domain: String { URLTools.domain(of: url) }
}

struct Bookmark: Identifiable, Hashable, Sendable {
    let id: UUID
    let folder: String
    let title: String
    let url: String
    let added: Date?

    init(folder: String, title: String, url: String, added: Date?) {
        self.id = UUID()
        self.folder = folder
        self.title = title
        self.url = url
        self.added = added
    }

    var displayTitle: String { title.isEmpty ? url : title }
    var domain: String { URLTools.domain(of: url) }
    var folderDisplay: String { folder.isEmpty ? "（根目录）" : folder }
}

struct DomainCount: Identifiable, Sendable {
    let id: UUID
    let domain: String
    let count: Int

    init(domain: String, count: Int) {
        self.id = UUID()
        self.domain = domain
        self.count = count
    }
}

struct SnapshotStats: Sendable {
    var visitCount: Int = 0
    var uniqueURLCount: Int = 0
    var uniqueDomainCount: Int = 0
    var earliestVisit: Date?
    var latestVisit: Date?
    var topDomains: [DomainCount] = []
    var bookmarkCount: Int = 0
    var folderCount: Int = 0
}

struct SafariSnapshot: Sendable {
    var visits: [Visit] = []
    var bookmarks: [Bookmark] = []
    var historyPath: String = ""
    var bookmarksPath: String = ""
    var historyError: String?
    var bookmarksError: String?
    var historyPermissionDenied: Bool = false
    var bookmarkPermissionDenied: Bool = false

    var isEmpty: Bool { visits.isEmpty && bookmarks.isEmpty }
    var permissionDenied: Bool { historyPermissionDenied || bookmarkPermissionDenied }
}

// MARK: - 错误

enum ExportError: LocalizedError {
    case notFound(String)
    case permissionDenied(String)
    case unreadable(String)
    case database(String)
    case invalidBookmarks(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .notFound(let path):
            return "没有找到文件：\(shortPath(path))"
        case .permissionDenied(let path):
            return "系统拒绝了访问权限：\(shortPath(path))"
        case .unreadable(let path):
            return "文件无法读取（可能已损坏）：\(shortPath(path))"
        case .database(let message):
            return "读取历史数据库失败：\(message)"
        case .invalidBookmarks(let message):
            return "解析书签文件失败：\(message)"
        case .writeFailed(let path):
            return "写入文件失败：\(shortPath(path))"
        }
    }

    var needsFullDiskAccess: Bool {
        if case .permissionDenied = self { return true }
        return false
    }

    private func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }
}

// MARK: - 格式化

final class DateFmt: @unchecked Sendable {

    static let shared = DateFmt()

    private let lock = NSLock()
    private let absolute: DateFormatter
    private let dayOnly: DateFormatter
    private let isoFormatter: ISO8601DateFormatter

    private init() {
        let cal = Calendar.current

        absolute = DateFormatter()
        absolute.locale = cal.locale ?? Locale(identifier: "zh_CN")
        absolute.timeZone = cal.timeZone
        absolute.dateFormat = "yyyy-MM-dd HH:mm:ss"

        dayOnly = DateFormatter()
        dayOnly.locale = absolute.locale
        dayOnly.timeZone = cal.timeZone
        dayOnly.dateFormat = "yyyy-MM-dd"

        isoFormatter = ISO8601DateFormatter()
        isoFormatter.timeZone = cal.timeZone
        isoFormatter.formatOptions = [.withInternetDateTime]
    }

    func string(_ date: Date) -> String {
        lock.lock(); defer { lock.unlock() }
        return absolute.string(from: date)
    }

    func day(_ date: Date) -> String {
        lock.lock(); defer { lock.unlock() }
        return dayOnly.string(from: date)
    }

    func iso(_ date: Date) -> String {
        lock.lock(); defer { lock.unlock() }
        return isoFormatter.string(from: date)
    }

    func isoNow() -> String { iso(Date()) }

    /// 友好的相对时间描述，用于界面
    func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

enum TextTools {

    static func number(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func htmlEscape(_ text: String) -> String {
        var result = text
        result = result.replacingOccurrences(of: "&", with: "&amp;")
        result = result.replacingOccurrences(of: "<", with: "&lt;")
        result = result.replacingOccurrences(of: ">", with: "&gt;")
        result = result.replacingOccurrences(of: "\"", with: "&quot;")
        result = result.replacingOccurrences(of: "'", with: "&#39;")
        return result
    }

    static func csvField(_ text: String) -> String {
        let needsQuote = text.contains(",") || text.contains("\"") || text.contains("\n") || text.contains("\r")
        let escaped = text.replacingOccurrences(of: "\"", with: "\"\"")
        return needsQuote ? "\"\(escaped)\"" : escaped
    }

    static func shortNumber(_ value: Int) -> String {
        if value >= 1_0000_0000 { return String(format: "%.1f亿", Double(value) / 1_0000_0000) }
        if value >= 1_0000 { return String(format: "%.1f万", Double(value) / 1_0000) }
        return number(value)
    }
}

// MARK: - 权限与系统交互

enum Permission {

    /// 打开「隐私与安全性 → 完全磁盘访问权限」
    static func openFullDiskAccessSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        ]
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// 授权后需要重启 App 才会生效
    static func relaunch() {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else {
            NSApp.terminate(nil)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }

    static func openInBrowser(_ urlString: String) {
        guard let url = URL(string: urlString), URLTools.isWebURL(urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}

enum AppInfo {
    static var bundleID: String {
        Bundle.main.bundleIdentifier ?? "com.leo.safaridataexporter"
    }
    static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "Safari 数据导出器"
    }
}
