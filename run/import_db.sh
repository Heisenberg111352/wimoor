#!/bin/bash
MYSQL="/d/work/mysql/mysql-8.0.34-winx64/mysql-8.0.34-winx64/bin/mysql"
U="-uroot -proot --default-character-set=utf8mb4"
BASE="D:/code/project/wimoor/init-config/mysql"

DBS="db_admin db_amazon db_amazon_adv db_erp db_finance db_quartz db_quote db_datamove"

for db in $DBS; do
  $MYSQL $U -e "CREATE DATABASE IF NOT EXISTS \`$db\` DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_bin;" 2>/dev/null
  echo "== $db created"
done

import_dir() {
  local db="$1"; local dir="$2"; local ok=0; local fail=0
  if [ ! -d "$dir" ]; then echo "  [skip] $dir"; return; fi
  for f in "$dir"/*.sql; do
    [ -e "$f" ] || continue
    if $MYSQL $U "$db" < "$f" 2>/tmp/sql_err.txt; then
      ok=$((ok+1))
    else
      fail=$((fail+1))
      echo "  [FAIL] $(basename "$f"): $(head -c 200 /tmp/sql_err.txt | tr '\n' ' ')"
    fi
  done
  echo "  $db: ok=$ok fail=$fail"
}

for db in $DBS; do
  echo "--- 结构 $db ---"
  srcdir="$BASE/数据库结构/$db"
  if [ "$db" = "db_datamove" ]; then srcdir="$BASE/数据库结构/db_datamove/db_datamove"; fi
  import_dir "$db" "$srcdir"
  echo "--- 数据 $db ---"
  import_dir "$db" "$BASE/数据/$db"
done

# admin 额外数据（data/db_admin 下的帮助文档等）
echo "--- 额外 db_admin 数据 ---"
import_dir db_admin "$BASE/data/db_admin"

echo "ALL DONE"
