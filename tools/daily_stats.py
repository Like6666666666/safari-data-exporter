#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Safari 数据导出器 · 每日仓库数据采集脚本

采集内容：
  1. Star / Fork / Watch（仓库基础数据）
  2. Release 资产累计下载次数（软件安装包下载量）
  3. 近 14 天仓库克隆 / 访问流量（GitHub Traffic API，需要 repo 权限）

产出：
  - stats/history.csv          每日一行，幂等（同一天重复运行会覆盖当天行）
  - stats/star-trend.png       Star 趋势图（含 Release 下载子图）
  - README.md                  在 <!-- STATS_START --> / <!-- STATS_END --> 之间更新数据区
  - 自动 commit & push 到 main

用法：
  python3 tools/daily_stats.py --token-file ~/.config/safari-exporter-stats/token
"""

import argparse
import csv
import datetime as dt
import json
import os
import pathlib
import subprocess
import sys
import urllib.error
import urllib.request

OWNER = "Like6666666666"
REPO = "safari-data-exporter"
API_BASE = f"https://api.github.com/repos/{OWNER}/{REPO}"
MARK_START = "<!-- STATS_START -->"
MARK_END = "<!-- STATS_END -->"

FIELDS = ["date", "stars", "forks", "watchers",
          "release_downloads", "clones_14d", "views_14d"]


def api_get(path: str, token: str):
    req = urllib.request.Request(
        API_BASE + path,
        headers={
            "Authorization": f"token {token}",
            "Accept": "application/vnd.github+json",
            "User-Agent": "safari-exporter-daily-stats",
        },
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.load(resp)


def detect_cjk_font() -> str | None:
    try:
        from matplotlib import font_manager
        candidates = [
            "Noto Sans CJK SC", "Noto Sans CJK JP", "WenQuanYi Zen Hei",
            "WenQuanYi Micro Hei", "Source Han Sans SC", "PingFang SC",
            "Microsoft YaHei", "SimHei", "Arial Unicode MS",
        ]
        installed = {f.name for f in font_manager.fontManager.ttflist}
        for name in candidates:
            if name in installed:
                return name
    except Exception:
        pass
    return None


def render_chart(rows: list[dict], out_path: pathlib.Path) -> None:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.ticker import MaxNLocator

    cjk = detect_cjk_font()
    if cjk:
        plt.rcParams["font.family"] = cjk
    plt.rcParams["axes.unicode_minus"] = False

    dates = [dt.date.fromisoformat(r["date"]) for r in rows]
    stars = [int(r["stars"]) for r in rows]
    downloads = [int(r["release_downloads"]) for r in rows]

    fig, (ax1, ax2) = plt.subplots(2, 1, figsize=(14, 8), dpi=130)

    def style_axis(ax, values, title, ylabel, color):
        ax.set_title(title, fontsize=14 if ax is ax1 else 13,
                     fontweight="bold", loc="left")
        ax.set_ylabel(ylabel)
        ax.yaxis.set_major_locator(MaxNLocator(integer=True))
        ax.grid(True, alpha=0.25, linestyle="--")
        ax.tick_params(axis="x", rotation=0)
        top = max(values) if values else 0
        ax.set_ylim(0, top * 1.25 if top > 0 else 1)
        if dates:
            d0, d1 = min(dates), max(dates)
            pad = dt.timedelta(days=15) if d0 == d1 else (d1 - d0) * 0.08
            ax.set_xlim(d0 - pad, d1 + pad)

    # 上图：Star 趋势
    ax1.plot(dates, stars, marker="o", color="#2563eb", linewidth=2.2,
             markersize=6, markerfacecolor="#2563eb")
    ax1.fill_between(dates, stars, 0, color="#2563eb", alpha=0.10)
    if stars:
        ax1.annotate(f"{stars[-1]}", xy=(dates[-1], stars[-1]),
                     xytext=(8, 6), textcoords="offset points",
                     fontsize=12, fontweight="bold", color="#1d4ed8")
    style_axis(ax1, stars,
               "Star 趋势（每日采集）" if cjk else "GitHub Stars (daily)",
               "Star 数" if cjk else "Stars", "#2563eb")

    # 下图：Release 累计下载
    ax2.plot(dates, downloads, marker="s", color="#16a34a", linewidth=2.2,
             markersize=6, markerfacecolor="#16a34a")
    ax2.fill_between(dates, downloads, 0, color="#16a34a", alpha=0.10)
    if downloads:
        ax2.annotate(f"{downloads[-1]}", xy=(dates[-1], downloads[-1]),
                     xytext=(8, 6), textcoords="offset points",
                     fontsize=12, fontweight="bold", color="#15803d")
    style_axis(ax2, downloads,
               "Release 安装包累计下载" if cjk else "Release asset downloads (cumulative)",
               "下载次数" if cjk else "Downloads", "#16a34a")

    fig.tight_layout()
    out_path.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(out_path, bbox_inches="tight")
    plt.close(fig)


def build_readme_block(today: str, stars: int, forks: int, downloads: int,
                       clones14: int, views14: int) -> str:
    return f"""{MARK_START}
## 📈 项目数据（每日自动更新）

![Star 趋势图](stats/star-trend.png)

| 指标 | 数值 |
| --- | --- |
| ⭐ Star | {stars} |
| 🍴 Fork | {forks} |
| 📦 Release 安装包下载（累计） | {downloads} |
| 🔁 近 14 天仓库克隆 | {clones14} |
| 👀 近 14 天仓库访问 | {views14} |

> 数据由定时任务每日自动采集并提交，最近更新：{today}
{MARK_END}"""


def update_readme(readme_path: pathlib.Path, block: str) -> None:
    text = readme_path.read_text(encoding="utf-8") if readme_path.exists() else "# Safari 数据导出器\n"
    if MARK_START in text and MARK_END in text:
        before = text.split(MARK_START)[0]
        after = text.split(MARK_END, 1)[1]
        new_text = before + block + after
    else:
        marker = "## 界面预览"
        if marker in text:
            new_text = text.replace(marker, block + "\n\n---\n\n" + marker, 1)
        else:
            new_text = text.rstrip() + "\n\n" + block + "\n"
    readme_path.write_text(new_text, encoding="utf-8")


def git(args: list[str], cwd: pathlib.Path, check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(["git", "-C", str(cwd)] + args,
                          capture_output=True, text=True, check=check)


def commit_and_push(repo_dir: pathlib.Path, token: str, today: str) -> bool:
    git(["config", "user.name", "safari-exporter-bot"], repo_dir, check=False)
    git(["config", "user.email", "safari-exporter-bot@users.noreply.github.com"], repo_dir, check=False)
    git(["add", "stats/history.csv", "stats/star-trend.png", "README.md"], repo_dir)
    status = git(["status", "--porcelain"], repo_dir)
    if not status.stdout.strip():
        print("没有变化，跳过提交。")
        return False
    git(["commit", "-m", f"chore(stats): daily stats {today}"], repo_dir)
    push_url = f"https://x-access-token:{token}@github.com/{OWNER}/{REPO}.git"
    proc = subprocess.run(["git", "-C", str(repo_dir), "push", push_url, "HEAD:main"],
                          capture_output=True, text=True)
    if proc.returncode != 0:
        # 不要把带 token 的 URL 打进日志
        print("push 失败：", proc.stderr[-500:])
        raise SystemExit(1)
    git(["remote", "set-url", "origin", f"https://github.com/{OWNER}/{REPO}.git"], repo_dir)
    print("已提交并推送到 main。")
    return True


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--token-file", default=os.path.expanduser("~/.config/safari-exporter-stats/token"))
    ap.add_argument("--repo-dir", default=os.path.expanduser("~/.safari-exporter-stats/repo"))
    args = ap.parse_args()

    token = pathlib.Path(args.token_file).read_text().strip()
    repo_dir = pathlib.Path(args.repo_dir)
    today = dt.date.today().isoformat()

    repo = api_get("", token)
    stars = int(repo.get("stargazers_count", 0))
    forks = int(repo.get("forks_count", 0))
    watchers = int(repo.get("subscribers_count", 0))

    releases = api_get("/releases?per_page=100", token)
    downloads = sum(int(a.get("download_count", 0))
                    for rel in releases for a in rel.get("assets", []))

    clones14 = views14 = 0
    try:
        clones = api_get("/traffic/clones", token)
        clones14 = sum(int(c.get("count", 0)) for c in clones.get("clones", []))
        views = api_get("/traffic/views", token)
        views14 = sum(int(v.get("count", 0)) for v in views.get("views", []))
    except urllib.error.HTTPError as e:
        print(f"警告：流量接口不可用（HTTP {e.code}），克隆/访问记为 0。")

    stats_dir = repo_dir / "stats"
    stats_dir.mkdir(parents=True, exist_ok=True)
    csv_path = stats_dir / "history.csv"

    rows: list[dict] = []
    if csv_path.exists():
        with csv_path.open(newline="", encoding="utf-8") as f:
            rows = list(csv.DictReader(f))
    rows = [r for r in rows if r.get("date") != today]
    rows.append({
        "date": today, "stars": stars, "forks": forks, "watchers": watchers,
        "release_downloads": downloads, "clones_14d": clones14, "views_14d": views14,
    })
    rows.sort(key=lambda r: r["date"])
    with csv_path.open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows)

    render_chart(rows, stats_dir / "star-trend.png")
    update_readme(repo_dir / "README.md",
                  build_readme_block(today, stars, forks, downloads, clones14, views14))

    print(f"[{today}] stars={stars} forks={forks} watchers={watchers} "
          f"release_downloads={downloads} clones14d={clones14} views14d={views14}")

    commit_and_push(repo_dir, token, today)


if __name__ == "__main__":
    main()
