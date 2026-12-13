#!/bin/bash
# ============================================================
# wimoor 前端启动脚本（Windows + Git Bash）
#   bash run/start-ui.sh
# 说明：vite dev server 必须保持这个终端窗口不关，关掉即停止。
# ============================================================
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UI="$ROOT/wimoor-ui"
LOG="$ROOT/run/logs"
mkdir -p "$LOG"

NODE="${NODE_EXE:-D:/work/node/nodejs/node.exe}"
if [ ! -x "$NODE" ]; then
  NODE="$(which node)"
fi

if (echo > /dev/tcp/127.0.0.1/8084) >/dev/null 2>&1; then
  echo "[SKIP] 8084 已在运行，无需重复启动"
  exit 0
fi

if [ ! -f "$UI/node_modules/vite/bin/vite.js" ]; then
  echo "[ERROR] 未找到依赖，请先执行："
  echo "  cd wimoor-ui && pnpm install --registry=https://registry.npmmirror.com"
  exit 1
fi

echo "[START] wimoor-ui (8084) ... 日志：$LOG/ui.log"
echo "[提示] 请保持本窗口不要关闭，Ctrl+C 即停止前端。"
cd "$UI" || exit 1
exec "$NODE" node_modules/vite/bin/vite.js --port 8084 --host 2>&1 | tee "$LOG/ui.log"
