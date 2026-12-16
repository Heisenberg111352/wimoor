#!/bin/bash
# ============================================================
# wimoor 数据库导入脚本（本机适配版）
#
#   bash run/import_db_local.sh
#
# 与仓库自带 run/import_db.sh 的差异（均为本机实测踩坑后的修正）：
#  1. MySQL 客户端路径指向本机 D:/soft/mysql-8.0.40-winx64
#  2. 强制 -h127.0.0.1：本机 localhost 走 named pipe，单次连接 2.2s，
#     800+ 个 SQL 文件逐个连接会耗时 50 分钟以上；改 127.0.0.1 后约 0.26s/次
#  3. 逐文件独立 session 导入：合并成单文件会让 FOREIGN_KEY_CHECKS 等
#     会话变量跨文件串联，导致后续文件报外键错误
#  4. db_finance 先导 table-*.sql 再导其余：字母序会让 alter-fin-invoice.sql
#     先于 table-fin_invoice.sql 执行，报「表不存在」
#
# 可用环境变量覆盖：
#   WIMOOR_MYSQL_BIN  mysql 客户端路径
#   WIMOOR_MYSQL_USER / WIMOOR_MYSQL_PWD / WIMOOR_MYSQL_HOST / WIMOOR_MYSQL_PORT
#
# 警告：脚本会 DROP 并重建全部 8 个业务库，数据不可恢复。
#       建好的账号（如 superadmin）需要重新执行 run/create_superadmin.sql。
# ============================================================
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

MYSQL="${WIMOOR_MYSQL_BIN:-/d/soft/mysql-8.0.40-winx64/bin/mysql.exe}"
MHOST="${WIMOOR_MYSQL_HOST:-127.0.0.1}"
MPORT="${WIMOOR_MYSQL_PORT:-3306}"
MUSER="${WIMOOR_MYSQL_USER:-root}"
MPWD="${WIMOOR_MYSQL_PWD:-root}"
U="-h$MHOST -P$MPORT -u$MUSER -p$MPWD --default-character-set=utf8mb4"
BASE="$ROOT/init-config/mysql"
TMP="/d/tmp/wimoor_import"
mkdir -p "$TMP"

[ -f "$MYSQL" ] || { echo "[ERROR] 找不到 mysql 客户端：$MYSQL"; echo "        请设置 WIMOOR_MYSQL_BIN"; exit 1; }

DBS="db_admin db_amazon db_amazon_adv db_erp db_finance db_quartz db_quote db_datamove"

echo "== 重建数据库 =="
for db in $DBS; do
  "$MYSQL" $U -e "DROP DATABASE IF EXISTS \`$db\`; CREATE DATABASE \`$db\` DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_bin;" 2>/dev/null
done
"$MYSQL" $U -e "CREATE DATABASE IF NOT EXISTS \`nacos\` DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_bin;" 2>/dev/null
echo "   完成"

import_dir() {
  local db="$1"; local dir="$2"; local ok=0; local fail=0
  if [ ! -d "$dir" ]; then echo "  [skip] $dir"; return; fi
  ls "$dir"/*.sql >/dev/null 2>&1 || { echo "  [skip] 无 sql: $dir"; return; }
  for f in "$dir"/*.sql; do
    if "$MYSQL" $U "$db" < "$f" 2>"$TMP/err.txt"; then
      ok=$((ok+1))
    else
      fail=$((fail+1))
      echo "  [FAIL] $(basename "$f"): $(grep -v 'Using a password' "$TMP/err.txt" | head -c 220 | tr '\n' ' ')"
    fi
  done
  echo "  $(basename "$dir") -> $db: ok=$ok fail=$fail"
}

for db in $DBS; do
  echo "--- $db ---"
  srcdir="$BASE/数据库结构/$db"
  if [ "$db" = "db_datamove" ]; then srcdir="$BASE/数据库结构/db_datamove/db_datamove"; fi

  if [ "$db" = "db_finance" ]; then
    # 先建表（table-*），再跑 alter-* / refresh* 等增量脚本
    mkdir -p "$TMP/fin_stage";  rm -f "$TMP/fin_stage"/*.sql
    cp "$srcdir"/table-*.sql "$TMP/fin_stage/" 2>/dev/null
    import_dir "$db" "$TMP/fin_stage"
    mkdir -p "$TMP/fin_stage2"; rm -f "$TMP/fin_stage2"/*.sql
    for f in "$srcdir"/*.sql; do
      b=$(basename "$f")
      case "$b" in table-*) ;; *) cp "$f" "$TMP/fin_stage2/" ;; esac
    done
    import_dir "$db" "$TMP/fin_stage2"
  else
    import_dir "$db" "$srcdir"
  fi

  import_dir "$db" "$BASE/数据/$db"
  if [ "$db" = "db_admin" ]; then import_dir "$db" "$BASE/data/db_admin"; fi

  cnt=$("$MYSQL" $U -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$db';" 2>/dev/null)
  echo "  => $db 表数=$cnt"
done

echo "--- nacos 库 ---"
NACOS_SQL="$ROOT/run/nacos/conf/nacos-mysql.sql"
if [ ! -f "$NACOS_SQL" ]; then
  echo "  [skip] 未找到 $NACOS_SQL（需先按文档把 Nacos 复制到 run/nacos）"
else
  if "$MYSQL" $U nacos < "$NACOS_SQL" 2>"$TMP/nacos.err"; then
    cnt=$("$MYSQL" $U -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='nacos';" 2>/dev/null)
    echo "  [OK] nacos 表数=$cnt"
  else
    echo "  [FAIL] nacos: $(grep -v 'Using a password' "$TMP/nacos.err" | head -c 300 | tr '\n' ' ')"
  fi
fi

echo
echo "ALL DONE"
echo "提示：账号需重新创建 -> mysql $U < run/create_superadmin.sql"
