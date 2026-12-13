#!/bin/bash
# ============================================================
# wimoor 一键启动脚本（Windows + Git Bash）
#   bash run/start-all.sh            # 启动 nacos + 全部服务
#   bash run/start-all.sh erp amazon # 只启动指定服务
#   bash run/start-all.sh nacos      # 只启动 nacos
# ============================================================
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUN="$ROOT/run"
LOG="$RUN/logs"
mkdir -p "$LOG"

JAVA_HOME="${JAVA_HOME:-D:\\work\\jdk\\jdk17}"
JAVA="$JAVA_HOME/bin/java.exe"
[ -x "$JAVA" ] || { echo "[ERROR] 找不到 java：$JAVA ；请先设置 JAVA_HOME 指向 JDK11/17"; exit 1; }

export NACOS_SERVER_ADDR=127.0.0.1:8848
export NACOS_NAMESPACE=public
export NACOS_IP=127.0.0.1

# 服务名|jar 相对路径|端口|内存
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

port_busy() { netstat -ano 2>/dev/null | grep -q ":$1 .*LISTENING"; }

start_nacos() {
  if port_busy 8848; then echo "[SKIP] nacos 已在运行 (8848)"; return; fi
  echo "[START] nacos ..."
  ( cd "$RUN/nacos/bin" && cmd //c "startup.cmd -m standalone" >> "$LOG/nacos.log" 2>&1 & )
}

start_service() {
  local name="$1" jar="$2" port="$3" mem="$4"
  if port_busy "$port"; then echo "[SKIP] $name 已在运行 ($port)"; return; fi
  if [ ! -f "$ROOT/$jar" ]; then echo "[ERROR] 缺少 $jar，请先执行 mvn install"; return; fi
  echo "[START] $name ($port) ..."
  powershell -NoProfile -Command \
    "Start-Process -FilePath '$JAVA' -ArgumentList '$mem','-Dfile.encoding=UTF-8','-jar','$ROOT/$jar' \
     -WorkingDirectory '$(dirname "$ROOT/$jar")' -WindowStyle Hidden \
     -RedirectStandardOutput '$LOG/$name.log' -RedirectStandardError '$LOG/$name.err.log'" >/dev/null 2>&1
}

TARGETS=("$@")
has_target() {
  [ ${#TARGETS[@]} -eq 0 ] && return 0
  for t in "${TARGETS[@]}"; do [ "$t" = "$1" ] && return 0; done
  return 1
}

has_target nacos && start_nacos

for s in "${SERVICES[@]}"; do
  IFS='|' read -r n j p m <<< "$s"
  has_target "$n" && start_service "$n" "$j" "$p" "$m"
done

echo
echo "全部启动指令已下发，等待服务注册（约 30-60 秒）..."
echo "查看状态：bash run/status.sh"
echo "日志目录：$LOG"
