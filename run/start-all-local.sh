#!/bin/bash
# ============================================================
# wimoor 本机启动脚本（微服务，不含 Nacos 与前端）
#
#   bash run/start-all-local.sh              # 启动全部 8 个服务
#   bash run/start-all-local.sh erp admin    # 只启动指定服务
#   bash run/start-all-local.sh --no-wait    # 只下发指令，不等待就绪
#
# 可用环境变量覆盖默认值：
#   WIMOOR_JAVA_HOME   JDK 17 安装目录（必须 17+，本机环境 JAVA_HOME 指向 JDK8 会导致
#                      UnsupportedClassVersionError: class file 55 vs 52）
#   WIMOOR_NACOS_ADDR  Nacos 地址，默认 127.0.0.1:8848
# ============================================================
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUN="$ROOT/run"
LOG="$RUN/logs"
mkdir -p "$LOG"

# Git Bash 路径（/d/...）转成 Windows 路径，PowerShell 才能识别
WLOG="$(cygpath -w "$LOG")"

# 强制用 JDK17：不能用 ${JAVA_HOME:-...}，本机 JAVA_HOME 指向 JDK8
JAVA_HOME="${WIMOOR_JAVA_HOME:-D:/jdk17_extract/jdk-17.0.21.1+2}"
JAVA="$JAVA_HOME/bin/java.exe"
[ -f "$JAVA" ] || { echo "[ERROR] 找不到 java：$JAVA"; echo "        请设置 WIMOOR_JAVA_HOME 指向 JDK17"; exit 1; }

export NACOS_SERVER_ADDR="${WIMOOR_NACOS_ADDR:-127.0.0.1:8848}"
export NACOS_NAMESPACE=public
export NACOS_IP=127.0.0.1

SERVICES=(
  "admin|wimoor-admin/admin-boot/target/admin-boot.jar|8100|-Xms256m -Xmx512m"
  "gateway|wimoor-gateway/target/wimoor-gateway.jar|8099|-Xms256m -Xmx512m"
  "amazon|wimoor-amazon/amazon-boot/target/amazon-boot.jar|8102|-Xms512m -Xmx1024m"
  "erp|wimoor-erp/erp-boot/target/erp-boot.jar|8101|-Xms512m -Xmx1024m"
  "amazon-adv|wimoor-amazon-adv/amazon-adv-boot/target/amazon-adv-boot.jar|8103|-Xms512m -Xmx1024m"
  "finance|wimoor-finance/target/wimoor-finance.jar|8106|-Xms256m -Xmx512m"
  "data|wimoor-data/target/wimoor-data.jar|8104|-Xms256m -Xmx512m"
  "gen|wimoor-gen/target/wimoor-gen.jar|8107|-Xms256m -Xmx512m"
)

WAIT=1
TARGETS=()
for a in "$@"; do
  [ "$a" = "--no-wait" ] && WAIT=0 || TARGETS+=("$a")
done

port_busy() { netstat -ano 2>/dev/null | grep -qE ":$1 .*LISTENING"; }

has_target() {
  [ ${#TARGETS[@]} -eq 0 ] && return 0
  for t in "${TARGETS[@]}"; do [ "$t" = "$1" ] && return 0; done
  return 1
}

start_service() {
  local name="$1" jar="$2" port="$3" mem="$4"
  if port_busy "$port"; then echo "[SKIP]  $name 已在运行 ($port)"; return; fi
  if [ ! -f "$ROOT/$jar" ]; then echo "[ERROR] $name 缺少 $jar，请先执行 mvn install"; return; fi
  local wjar wdir
  wjar="$(cygpath -w "$ROOT/$jar")"
  wdir="$(cygpath -w "$(dirname "$ROOT/$jar")")"
  echo "[START] $name ($port) ..."
  powershell -NoProfile -Command \
    "\$env:NACOS_SERVER_ADDR='$NACOS_SERVER_ADDR'; \$env:NACOS_NAMESPACE='public'; \$env:NACOS_IP='127.0.0.1'; \
     Start-Process -FilePath '$JAVA' -ArgumentList '$mem','-Dfile.encoding=UTF-8','-jar','$wjar' \
     -WorkingDirectory '$wdir' -WindowStyle Hidden \
     -RedirectStandardOutput '$WLOG\\$name.log' -RedirectStandardError '$WLOG\\$name.err.log'" >/dev/null 2>&1
}

STARTED=()
for s in "${SERVICES[@]}"; do
  IFS='|' read -r n j p m <<< "$s"
  if has_target "$n"; then
    start_service "$n" "$j" "$p" "$m"
    STARTED+=("$n|$p")
  fi
done

if [ "$WAIT" -eq 0 ]; then
  echo; echo "启动指令已下发（--no-wait）。日志目录：$LOG"; exit 0
fi

# ---------- 等待就绪并逐个报告结果 ----------
echo
echo "等待服务监听端口（最多 180 秒）..."
declare -A PENDING=()
for e in "${STARTED[@]}"; do
  IFS='|' read -r n p <<< "$e"
  port_busy "$p" || PENDING["$n"]="$p"
done

for i in $(seq 1 45); do
  [ ${#PENDING[@]} -eq 0 ] && break
  for n in "${!PENDING[@]}"; do
    port_busy "${PENDING[$n]}" && unset "PENDING[$n]"
  done
  [ ${#PENDING[@]} -eq 0 ] && break
  sleep 4
done

echo
echo "===== 启动结果 ====="
FAIL=0
for e in "${STARTED[@]}"; do
  IFS='|' read -r n p <<< "$e"
  if port_busy "$p"; then
    echo "  [OK]   $n  :$p"
  else
    FAIL=1
    echo "  [FAIL] $n  :$p  未监听"
    echo "         日志：$LOG/$n.log"
    [ -s "$LOG/$n.err.log" ] && tail -5 "$LOG/$n.err.log" | sed 's/^/         | /'
  fi
done

echo
if [ "$FAIL" -eq 0 ]; then
  echo "全部服务已就绪。"
else
  echo "存在未就绪服务，请查看上方日志。日志目录：$LOG"
fi
echo "前端需单独启动：cd wimoor-ui && npx vite --port 8084 --host"
