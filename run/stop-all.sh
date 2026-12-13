#!/bin/bash
# ============================================================
# wimoor 停止脚本（Windows + Git Bash）
#   bash run/stop-all.sh              # 停止全部微服务（不含 nacos/mysql/redis）
#   bash run/stop-all.sh erp          # 只停 erp
#   bash run/stop-all.sh all nacos    # 连 nacos 一起停
# ============================================================
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

declare -A PORTS=(
  [admin]=8100 [gateway]=8099 [amazon]=8102 [erp]=8101
  [amazon-adv]=8103 [finance]=8106 [data]=8104 [gen]=8107
)

stop_port() {
  local port="$1" name="$2"
  local pids
  pids=$(netstat -ano 2>/dev/null | grep ":$port .*LISTENING" | awk '{print $NF}' | sort -u)
  if [ -z "$pids" ]; then echo "[SKIP] $name ($port) 未运行"; return; fi
  for pid in $pids; do
    echo "[STOP] $name (pid=$pid, port=$port)"
    powershell -NoProfile -Command "Stop-Process -Id $pid -Force -ErrorAction SilentlyContinue" >/dev/null 2>&1
  done
}

TARGETS=("$@")
[ ${#TARGETS[@]} -eq 0 ] && TARGETS=(all)

for t in "${TARGETS[@]}"; do
  if [ "$t" = "all" ]; then
    for n in admin gateway amazon erp amazon-adv finance data gen; do
      stop_port "${PORTS[$n]}" "$n"
    done
  elif [ "$t" = "nacos" ]; then
    stop_port 8848 "nacos"
  elif [ -n "${PORTS[$t]:-}" ]; then
    stop_port "${PORTS[$t]}" "$t"
  else
    echo "[WARN] 未知服务：$t"
  fi
done
echo "完成。"
