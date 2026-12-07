#!/usr/bin/env bash
# Safari 数据导出器 · 每日统计入口（供定时任务调用）
# 依赖：python3 + matplotlib；Token 存放在 ~/.config/safari-exporter-stats/token（chmod 600）
set -euo pipefail

OWNER="Like6666666666"
REPO="safari-data-exporter"
REPO_DIR="${HOME}/.safari-exporter-stats/repo"
TOKEN_FILE="${HOME}/.config/safari-exporter-stats/token"

mkdir -p "${HOME}/.safari-exporter-stats"

if [ ! -f "${TOKEN_FILE}" ]; then
  echo "缺少 Token 文件：${TOKEN_FILE}" >&2
  exit 2
fi

if [ ! -d "${REPO_DIR}/.git" ]; then
  TOKEN="$(cat "${TOKEN_FILE}")"
  git clone "https://x-access-token:${TOKEN}@github.com/${OWNER}/${REPO}.git" "${REPO_DIR}"
  git -C "${REPO_DIR}" remote set-url origin "https://github.com/${OWNER}/${REPO}.git"
fi

# 拉取最新代码（公开仓库，无需凭据）；失败不阻断，脚本仍可在本地副本上运行
git -C "${REPO_DIR}" pull --ff-only origin main || true

python3 "${REPO_DIR}/tools/daily_stats.py" \
  --token-file "${TOKEN_FILE}" \
  --repo-dir "${REPO_DIR}"
