#!/bin/bash
# ============================================================
# wimoor 状态检查
# ============================================================
set -u
GREEN='\033[0;32m'; RED='\033[0;31m'; NC='\033[0m'

check() {
  local name="$1" port="$2"
  if netstat -ano 2>/dev/null | grep -q ":$port .*LISTENING"; then
    printf "${GREEN}✔${NC} %-12s %-5s 运行中\n" "$name" "$port"
  else
    printf "${RED}x${NC} %-12s %-5s 未启动\n" "$name" "$port"
  fi
}

echo "=============== 基础设施 ==============="
check mysql 3306
check redis 6379
check nacos 8848

echo "=============== 微服务 ==============="
check gateway 8099
check admin 8100
check erp 8101
check amazon 8102
check amazon-adv 8103
check data 8104
check finance 8106
check gen 8107

echo "=============== 前端 ==============="
check ui 8084

echo "=============== Nacos 注册列表 ==============="
curl -s "http://127.0.0.1:8848/nacos/v1/ns/service/list?pageNo=1&pageSize=20&namespaceId=public" 2>/dev/null
echo
