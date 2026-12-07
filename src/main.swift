//
//  main.swift
//  Safari 数据导出器
//
//  程序入口：GUI 模式 + 命令行导出模式
//

import Foundation
import AppKit

private func runCLI(arguments: [String]) -> Never {
    let home = NSHomeDirectory()

    func value(after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        let value = arguments[index + 1]
        return value.hasPrefix("-") ? nil : value
    }

    let targetPath = value(after: "--export") ?? (home + "/Desktop/Safari导出")
    let folder = URL(fileURLWithPath: (targetPath as NSString).expandingTildeInPath, isDirectory: true)

    print("Safari 数据导出器 · 命令行模式")
    print("历史记录：\(SafariData.historyPath)")
    print("书签：\(SafariData.bookmarksPath)")

    let snapshot = SafariData.loadSnapshot()

    if let error = snapshot.historyError { print("⚠️  历史记录：\(error)") }
    if let error = snapshot.bookmarksError { print("⚠️  书签：\(error)") }

    if snapshot.isEmpty {
        print("❌ 没有读到任何数据。")
        if snapshot.permissionDenied {
            print("   这是权限问题：请在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中为终端（或本 App）授权后重试。")
        }
        exit(2)
    }

    var library = BookmarkLibraryStore.load()
    if library == nil, !snapshot.bookmarks.isEmpty {
        library = BookmarkLibrary.seeded(from: snapshot.bookmarks)
    }

    do {
        let outcome = try Exporter.exportAll(snapshot, library: library, to: folder)
        print("✅ 导出完成：\(outcome.summary)")
        for file in outcome.files {
            print("   \(file.path)")
        }
        exit(0)
    } catch {
        print("❌ \(error.localizedDescription)")
        exit(1)
    }
    exit(1)
}

let arguments = CommandLine.arguments

// 逻辑自测：播种 → 新建文件夹 → 移动 → 新增 → 落盘 → 读回 → 导出格式
if arguments.contains("--selftest") {
    let snapshot = SafariData.loadSnapshot()
    var library = BookmarkLibraryStore.load() ?? BookmarkLibrary.seeded(from: snapshot.bookmarks)
    print("播种结果：文件夹 \(library.folders.count) 个，书签 \(library.entries.count) 个")

    guard let firstEntry = library.entries.first else {
        print("❌ 没有可测试的书签（检查 SAFARI_DATA_BOOKMARKS_PATH）")
        exit(1)
    }

    let folder = library.createFolder(name: "测试文件夹", parent: nil)
    library.move([firstEntry.id], to: folder.id)
    library.addEntry(url: "https://example.org/hello", title: "测试网址", to: folder.id)

    guard let folderInList = library.children(of: nil).first(where: { $0.id == folder.id }) else {
        print("❌ 新建文件夹没有出现在列表里")
        exit(1)
    }

    do {
        try BookmarkLibraryStore.save(library)
    } catch {
        print("❌ 保存失败：\(error.localizedDescription)")
        exit(1)
    }

    guard let reloaded = BookmarkLibraryStore.load() else {
        print("❌ 读回失败")
        exit(1)
    }

    let moved = reloaded.entries(in: folderInList.id)
    print("「\(folderInList.name)」内条目：\(moved.count) 个 → \(moved.map { $0.displayTitle })")

    if moved.count != 2 {
        print("❌ 拖拽移动/新增结果不正确")
        exit(1)
    }

    let netscape = reloaded.netscapeHTML()
    print("Netscape 书签 HTML：\(netscape.split(separator: "\n").count) 行，含文件夹？\(netscape.contains("<H3>测试文件夹</H3>"))")
    print("根目录路径：\(reloaded.folderPath(nil))；子路径：\(reloaded.folderPath(folderInList.id))")
    print("✅ 自测通过")
    exit(0)
}

if arguments.contains("--export") {
    runCLI(arguments: arguments)
}

if arguments.contains("--help") || arguments.contains("-h") {
    print("""
    用法：
      Safari数据导出器.app/Contents/MacOS/SafariDataExporter            # 打开图形界面
      Safari数据导出器.app/Contents/MacOS/SafariDataExporter --export 目录  # 直接导出到指定目录
    """)
    exit(0)
}

ExporterApp.main()
