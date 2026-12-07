//
//  Exporters.swift
//  Safari 数据导出器
//
//  CSV / JSON / HTML 三种导出格式
//

import Foundation

struct ExportOutcome: Sendable {
    var folder: URL
    var files: [URL]
    var visitCount: Int
    var bookmarkCount: Int

    var summary: String {
        "历史记录 \(TextTools.number(visitCount)) 条 · 书签 \(TextTools.number(bookmarkCount)) 条"
    }
}

enum Exporter {

    static let htmlRowLimit = 50_000

    // MARK: - 一键导出

    @discardableResult
    static func exportAll(_ snapshot: SafariSnapshot, library: BookmarkLibrary? = nil, to folder: URL) throws -> ExportOutcome {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if !fm.fileExists(atPath: folder.path, isDirectory: &isDirectory) {
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                throw ExportError.writeFailed(folder.path)
            }
        }

        var files: [URL] = []

        let historyCSV = csvHistory(snapshot.visits)
        let historyURL = folder.appendingPathComponent("Safari历史记录.csv")
        try write(historyCSV, to: historyURL)
        files.append(historyURL)

        let bookmarkCSV = csvBookmarks(snapshot.bookmarks)
        let bookmarkURL = folder.appendingPathComponent("Safari书签.csv")
        try write(bookmarkCSV, to: bookmarkURL)
        files.append(bookmarkURL)

        let jsonURL = folder.appendingPathComponent("Safari数据.json")
        try write(try json(snapshot), to: jsonURL)
        files.append(jsonURL)

        let htmlURL = folder.appendingPathComponent("Safari数据报告.html")
        try write(html(snapshot), to: htmlURL)
        files.append(htmlURL)

        if let library {
            let bookmarkHTMLURL = folder.appendingPathComponent("书签（Safari可导入）.html")
            try write(library.netscapeHTML(), to: bookmarkHTMLURL)
            files.append(bookmarkHTMLURL)
        }

        return ExportOutcome(
            folder: folder,
            files: files,
            visitCount: snapshot.visits.count,
            bookmarkCount: snapshot.bookmarks.count
        )
    }

    /// 默认导出目录：桌面 / Safari导出_日期_时间
    static func suggestedFolder() -> URL {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        let stamp = DateFmt.shared.string(Date())
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: " ", with: "_")
        return desktop.appendingPathComponent("Safari导出_\(stamp)", isDirectory: true)
    }

    static func write(_ content: String, to url: URL) throws {
        guard let data = content.data(using: .utf8) else {
            throw ExportError.writeFailed(url.path)
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw ExportError.writeFailed(url.path)
        }
    }

    // MARK: - CSV

    static func csvHistory(_ visits: [Visit]) -> String {
        var rows: [String] = ["访问时间,标题,域名,网址"]
        for visit in visits {
            rows.append([
                DateFmt.shared.string(visit.date),
                visit.title,
                visit.domain,
                visit.url
            ].map(TextTools.csvField).joined(separator: ","))
        }
        // BOM 让 Excel 正确识别中文
        return "\u{FEFF}" + rows.joined(separator: "\r\n")
    }

    static func csvBookmarks(_ bookmarks: [Bookmark]) -> String {
        var rows: [String] = ["文件夹,标题,域名,网址,添加时间"]
        for bookmark in bookmarks {
            rows.append([
                bookmark.folder.isEmpty ? "（根目录）" : bookmark.folder,
                bookmark.title,
                bookmark.domain,
                bookmark.url,
                bookmark.added.map { DateFmt.shared.string($0) } ?? ""
            ].map(TextTools.csvField).joined(separator: ","))
        }
        return "\u{FEFF}" + rows.joined(separator: "\r\n")
    }

    // MARK: - JSON

    static func json(_ snapshot: SafariSnapshot) throws -> String {
        let stats = SafariData.stats(visits: snapshot.visits, bookmarks: snapshot.bookmarks)

        var payload: [String: Any] = [:]
        payload["exportedAt"] = DateFmt.shared.isoNow()
        payload["generator"] = "Safari 数据导出器 1.0"
        payload["source"] = [
            "history": snapshot.historyPath,
            "bookmarks": snapshot.bookmarksPath
        ]
        payload["stats"] = [
            "visitCount": stats.visitCount,
            "uniqueURLCount": stats.uniqueURLCount,
            "uniqueDomainCount": stats.uniqueDomainCount,
            "bookmarkCount": stats.bookmarkCount,
            "earliestVisit": stats.earliestVisit.map { DateFmt.shared.iso($0) } ?? "",
            "latestVisit": stats.latestVisit.map { DateFmt.shared.iso($0) } ?? ""
        ]

        payload["history"] = snapshot.visits.map { visit in
            [
                "time": DateFmt.shared.iso(visit.date),
                "title": visit.title,
                "url": visit.url,
                "domain": visit.domain
            ]
        }

        payload["bookmarks"] = snapshot.bookmarks.map { bookmark in
            [
                "folder": bookmark.folder,
                "title": bookmark.title,
                "url": bookmark.url,
                "domain": bookmark.domain,
                "addedAt": bookmark.added.map { DateFmt.shared.iso($0) } ?? ""
            ]
        }

        let data = try JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        guard let string = String(data: data, encoding: .utf8) else {
            throw ExportError.writeFailed("JSON")
        }
        return string
    }

    // MARK: - HTML 报告

    static func html(_ snapshot: SafariSnapshot) -> String {
        let stats = SafariData.stats(visits: snapshot.visits, bookmarks: snapshot.bookmarks)
        let generatedAt = DateFmt.shared.string(Date())

        let limitedVisits = Array(snapshot.visits.prefix(htmlRowLimit))
        let truncated = snapshot.visits.count > htmlRowLimit

        var historyRows = ""
        historyRows.reserveCapacity(limitedVisits.count * 120)
        for visit in limitedVisits {
            let time = TextTools.htmlEscape(DateFmt.shared.string(visit.date))
            let title = TextTools.htmlEscape(visit.displayTitle)
            let urlText = TextTools.htmlEscape(visit.url)
            let link = URLTools.isWebURL(visit.url)
                ? "<a href=\"\(urlText)\" target=\"_blank\" rel=\"noreferrer\">\(urlText)</a>"
                : urlText
            historyRows += "<tr><td class=\"t\">\(time)</td><td class=\"ti\">\(title)</td><td class=\"u\">\(link)</td></tr>\n"
        }

        var bookmarkRows = ""
        for bookmark in snapshot.bookmarks {
            let folder = TextTools.htmlEscape(bookmark.folderDisplay)
            let title = TextTools.htmlEscape(bookmark.displayTitle)
            let urlText = TextTools.htmlEscape(bookmark.url)
            let link = URLTools.isWebURL(bookmark.url)
                ? "<a href=\"\(urlText)\" target=\"_blank\" rel=\"noreferrer\">\(urlText)</a>"
                : urlText
            bookmarkRows += "<tr><td class=\"f\">\(folder)</td><td class=\"ti\">\(title)</td><td class=\"u\">\(link)</td></tr>\n"
        }

        var domainRows = ""
        for item in stats.topDomains {
            let ratio = stats.topDomains.first.map { Double(item.count) / Double(max($0.count, 1)) } ?? 0
            let width = max(6, Int(ratio * 100))
            domainRows += """
            <div class="rank"><span class="rk-name">\(TextTools.htmlEscape(item.domain))</span>\
            <span class="rk-bar"><i style="width:\(width)%"></i></span>\
            <span class="rk-num">\(TextTools.number(item.count))</span></div>

            """
        }

        let rangeText: String
        if let earliest = stats.earliestVisit, let latest = stats.latestVisit {
            rangeText = "\(DateFmt.shared.day(earliest)) — \(DateFmt.shared.day(latest))"
        } else {
            rangeText = "无数据"
        }

        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Safari 数据报告 · \(generatedAt)</title>
        <style>
        :root { color-scheme: light dark; }
        * { box-sizing: border-box; }
        body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", sans-serif;
               background: #f5f6f8; color: #1c1d21; }
        @media (prefers-color-scheme: dark) { body { background: #14151a; color: #e8e9ee; } }
        .wrap { max-width: 1180px; margin: 0 auto; padding: 32px 24px 64px; }
        header { display: flex; align-items: flex-end; justify-content: space-between; gap: 16px; flex-wrap: wrap; }
        h1 { margin: 0; font-size: 24px; letter-spacing: -0.02em; }
        .sub { color: #8a8f99; font-size: 13px; margin-top: 6px; }
        .cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(160px, 1fr)); gap: 12px; margin: 24px 0; }
        .card { background: #fff; border-radius: 14px; padding: 16px 18px; box-shadow: 0 1px 2px rgba(0,0,0,.06); }
        @media (prefers-color-scheme: dark) { .card { background: #1d1f26; } }
        .card .k { font-size: 12px; color: #8a8f99; }
        .card .v { font-size: 22px; font-weight: 600; margin-top: 6px; font-variant-numeric: tabular-nums; }
        .panel { background: #fff; border-radius: 16px; box-shadow: 0 1px 2px rgba(0,0,0,.06); overflow: hidden; }
        @media (prefers-color-scheme: dark) { .panel { background: #1d1f26; } }
        .bar { display: flex; align-items: center; gap: 12px; padding: 12px 16px; border-bottom: 1px solid rgba(128,128,128,.18); }
        .tabs { display: flex; gap: 6px; background: rgba(128,128,128,.12); padding: 3px; border-radius: 10px; }
        .tabs button { border: 0; background: transparent; color: inherit; font-size: 13px; padding: 6px 14px; border-radius: 8px; cursor: pointer; }
        .tabs button.on { background: #0071e3; color: #fff; }
        input[type=search] { flex: 1; min-width: 160px; border: 1px solid rgba(128,128,128,.28); background: transparent;
               color: inherit; border-radius: 9px; padding: 8px 12px; font-size: 13px; outline: none; }
        input[type=search]:focus { border-color: #0071e3; }
        .hint { font-size: 12px; color: #8a8f99; }
        table { width: 100%; border-collapse: collapse; font-size: 13px; }
        thead th { position: sticky; top: 0; background: #fafafb; text-align: left; font-weight: 600; font-size: 12px;
                   color: #6b7078; padding: 10px 14px; border-bottom: 1px solid rgba(128,128,128,.18); }
        @media (prefers-color-scheme: dark) { thead th { background: #23252e; } }
        tbody td { padding: 8px 14px; border-bottom: 1px solid rgba(128,128,128,.1); vertical-align: top; }
        tbody tr:hover { background: rgba(0,113,227,.05); }
        td.t { white-space: nowrap; color: #6b7078; font-variant-numeric: tabular-nums; width: 150px; }
        td.f { color: #6b7078; width: 200px; }
        td.ti { max-width: 340px; }
        td.u a { color: #0071e3; text-decoration: none; word-break: break-all; }
        td.u a:hover { text-decoration: underline; }
        .scroll { max-height: 62vh; overflow: auto; }
        .rank { display: flex; align-items: center; gap: 10px; padding: 5px 0; font-size: 13px; }
        .rk-name { width: 190px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; color: #4a4f58; }
        .rk-bar { flex: 1; height: 8px; background: rgba(128,128,128,.14); border-radius: 5px; overflow: hidden; }
        .rk-bar i { display: block; height: 100%; background: linear-gradient(90deg, #0071e3, #59a7f5); border-radius: 5px; }
        .rk-num { width: 68px; text-align: right; color: #8a8f99; font-variant-numeric: tabular-nums; }
        .section-title { font-size: 13px; font-weight: 600; color: #6b7078; margin: 28px 0 12px 2px; }
        footer { margin-top: 28px; font-size: 12px; color: #8a8f99; line-height: 1.7; }
        </style>
        </head>
        <body>
        <div class="wrap">
          <header>
            <div>
              <h1>Safari 数据报告</h1>
              <div class="sub">生成于 \(TextTools.htmlEscape(generatedAt)) · 数据来自本机 Safari</div>
            </div>
            <div class="hint">\(TextTools.htmlEscape(rangeText))</div>
          </header>

          <div class="cards">
            <div class="card"><div class="k">访问记录</div><div class="v">\(TextTools.number(stats.visitCount))</div></div>
            <div class="card"><div class="k">独立网址</div><div class="v">\(TextTools.number(stats.uniqueURLCount))</div></div>
            <div class="card"><div class="k">独立网站</div><div class="v">\(TextTools.number(stats.uniqueDomainCount))</div></div>
            <div class="card"><div class="k">书签 / 文件夹</div><div class="v">\(TextTools.number(stats.bookmarkCount)) <span style="font-size:13px;color:#8a8f99">/ \(TextTools.number(stats.folderCount))</span></div></div>
          </div>

          <div class="section-title">访问最多的网站</div>
          <div class="panel" style="padding:14px 18px">
            \(domainRows)
          </div>

          <div class="section-title">明细清单</div>
          <div class="panel">
            <div class="bar">
              <div class="tabs">
                <button class="on" data-panel="history">历史记录 \(TextTools.number(stats.visitCount))</button>
                <button data-panel="bookmarks">书签 \(TextTools.number(stats.bookmarkCount))</button>
              </div>
              <input type="search" id="q" placeholder="搜索标题、网址或域名…">
              <span class="hint" id="count"></span>
            </div>
            <div class="scroll" id="history">
              <table>
                <thead><tr><th>访问时间</th><th>标题</th><th>网址</th></tr></thead>
                <tbody>
        \(historyRows)
                </tbody>
              </table>
            </div>
            <div class="scroll" id="bookmarks" style="display:none">
              <table>
                <thead><tr><th>文件夹</th><th>标题</th><th>网址</th></tr></thead>
                <tbody>
        \(bookmarkRows)
                </tbody>
              </table>
            </div>
          </div>

          <footer>
            共 \(TextTools.number(stats.visitCount)) 条访问记录、\(TextTools.number(stats.bookmarkCount)) 个书签。\(truncated ? "HTML 报告仅展示最近 \(TextTools.number(htmlRowLimit)) 条访问，完整数据见 CSV / JSON。" : "")
            <br>本报告由「Safari 数据导出器」生成，全部数据仅保存在本机，未上传任何服务器。
          </footer>
        </div>
        <script>
        (function () {
          var buttons = document.querySelectorAll('.tabs button');
          var q = document.getElementById('q');
          var count = document.getElementById('count');
          var activePanel = 'history';

          function rows() {
            return document.querySelectorAll('#' + activePanel + ' tbody tr');
          }

          function applyFilter() {
            var keyword = (q.value || '').trim().toLowerCase();
            var visible = 0;
            rows().forEach(function (tr) {
              var hit = keyword === '' || tr.textContent.toLowerCase().indexOf(keyword) !== -1;
              tr.style.display = hit ? '' : 'none';
              if (hit) visible++;
            });
            count.textContent = keyword === '' ? '' : ('匹配 ' + visible + ' 条');
          }

          buttons.forEach(function (b) {
            b.addEventListener('click', function () {
              buttons.forEach(function (x) { x.classList.remove('on'); });
              b.classList.add('on');
              activePanel = b.getAttribute('data-panel');
              document.getElementById('history').style.display = activePanel === 'history' ? '' : 'none';
              document.getElementById('bookmarks').style.display = activePanel === 'bookmarks' ? '' : 'none';
              applyFilter();
            });
          });

          q.addEventListener('input', applyFilter);
        })();
        </script>
        </body>
        </html>
        """
    }
}
