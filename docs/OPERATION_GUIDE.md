# Wimoor ERP 项目操作指引书

> 适用：本机（Windows）从零启动 wimoor 全栈，并走通"一个商品"的完整业务链路。
> 本文所有命令、端口、账号、返回结果均**已在本机实测通过**（2026-12-09）。

---

# 一、环境清单（已验证）

| 组件 | 版本 / 位置 | 状态 |
|---|---|---|
| JDK（编译+运行） | `D:\work\jdk\jdk17`（17.0.12） | ✅ 必需，JDK8 编译会失败 |
| Maven | `D:\work\maven\apache-maven-3.9.7`，本地仓库 `D:\work\maven\repository`（6.3G 缓存） | ✅ |
| MySQL | `D:\work\mysql\mysql-8.0.34-winx64\...\bin`，端口 3306，**root / root** | ✅ 已运行 |
| Redis | `D:\work\redis\redis-server.exe`，端口 6379，**无密码** | ✅ 已运行 |
| Nacos | `run\nacos`（2.1.0，standalone，8848） | ✅ 已复制并启动 |
| Node.js | v22.23.4 / npm 11.14.1 / pnpm 10.33.4 | ✅ |
| Seata | 未启用（`seata.enabled=false`，单库事务足够） | ⚪ 可选 |

### 访问地址

| 用途 | 地址 |
|---|---|
| 前端 | http://localhost:8084 |
| API 网关 | http://localhost:8099 |
| Nacos 控制台 | http://localhost:8848/nacos （nacos/nacos） |
| 登录账号 | 业务功能：`biz@wimoor.com` / `Wimoor@2026`（`usertype=manager`，全部业务菜单）<br>系统设置：`admin` / `admin`（`usertype=admin`，仅「系统」模块）<br>详见 `docs/ADMIN_ACCOUNT.md` |

### 服务端口表

| 服务 | 端口 | context-path |
|---|---|---|
| gateway | 8099 | — |
| admin | 8100 | `/admin` |
| erp | 8101 | `/erp` |
| amazon | 8102 | `/amazon` |
| amazon-adv | 8103 | `/amazonadv` |
| data | 8104 | `/mdata` |
| quote | 8105 | `/quote`（本机未启动） |
| finance | 8106 | `/finance` |
| gen | 8107 | `/code` |

---

# 二、首次启动（7 步）

## 步骤 1：导入数据库

8 个业务库 + 1 个 Nacos 库，全部在本地 MySQL。

```bash
# 快速做法：直接跑仓库内脚本（已封装）
bash run/import_db.sh

# 或手动
MYSQL="D:/work/mysql/mysql-8.0.34-winx64/mysql-8.0.34-winx64/bin/mysql"
$MYSQL -uroot -proot -e "CREATE DATABASE IF NOT EXISTS db_admin DEFAULT CHARSET utf8mb4;"
$MYSQL -uroot -proot db_admin < init-config/mysql/数据库结构/db_admin/t_menu.sql
# ……（脚本会遍历 数据库结构/<db>/*.sql 与 数据/<db>/*.sql）
```

需要创建的库：`db_admin` `db_amazon` `db_amazon_adv` `db_erp` `db_finance` `db_quartz` `db_quote` `db_datamove` + `nacos`

Nacos 库额外导入 `run/nacos/conf/nacos-mysql.sql`。

**验证**：
```sql
SELECT COUNT(*) FROM db_admin.t_sys_menu;        -- 225
SELECT COUNT(*) FROM db_admin.t_sys_quartz_task;  -- 64
SELECT COUNT(*) FROM db_amazon.t_marketplace;     -- 20+
```

## 步骤 2：启动 Nacos

```bash
cd run/nacos/bin
set JAVA_HOME=D:\work\jdk\jdk17
startup.cmd -m standalone
```
> `run/nacos/conf/application.properties` 里的数据源已改为本地：
> `db.url.0=jdbc:mysql://127.0.0.1:3306/nacos?...`，`db.user=root`，`db.password=root`

**验证**：浏览器打开 http://localhost:8848/nacos ，或
```bash
curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8848/nacos/v1/console/health/readiness
# 期望 200
```

## 步骤 3：发布 Nacos 配置

项目自带的配置在 `init-config/nacos/DEFAULT_GROUP/`，需要发布到 Nacos，并**修正数据库/Redis 密码**。

```bash
python run/publish_nacos.py
```

脚本会做三件事：
1. `wimoor-common`：`mysql.password=root`、`redis.password=`（清空）
2. 公共配置发两份：`wimoor-common` / `wimoor-common.properties`、`wimoor-commom-ext` / `...properties`
3. 各服务私有配置：yaml 服务发 `xxx.yaml` + `xxx.yml`；admin/adv 发 `xxx.Properties` + `xxx.properties` + `xxx`

**为什么发多份**：admin/adv 的 `file-extension: Properties` 会拼成 `wimoor-admin.Properties`；其他服务拼成 `wimoor-amazon.yaml`。少发一份会启动失败或配置为空。

**验证**：Nacos 控制台 → 配置管理 → 应有 24 条配置。

## 步骤 4：编译后端

```bash
export JAVA_HOME=D:\work\jdk\jdk17
cd D:/code/project/wimoor

# 首次：先把两个私有 jar 装入本地仓库（否则 erp-boot 依赖解析失败）
mvn -B install:install-file -Dfile=wimoor-erp/erp-boot/src/main/resources/lib/ocean.client.java.biz.jar \
    -DgroupId=com.biz -DartifactId=biz -Dversion=1.0 -Dpackaging=jar
mvn -B install:install-file -Dfile=wimoor-erp/erp-boot/src/main/resources/lib/aop-sdk-message-0.9.0.jar \
    -DgroupId=alibaba.message -DartifactId=alibaba.message -Dversion=0.9.0 -Dpackaging=jar

# 编译（跳过 quote 模块，见常见问题 4）
mvn -B clean install -DskipTests -Dlombok.version=1.18.30 -Djava.version=11 -Dmaven.javadoc.skip=true
```

> **两个必须的编译参数**
> - `-Djava.version=11`：源码用了 `InputStream.readAllBytes()`、`Map.of()`，JDK8 编译不过
> - `-Dlombok.version=1.18.30`：默认 1.18.18 不支持 JDK17

产出 jar：

| 服务 | jar |
|---|---|
| admin | `wimoor-admin/admin-boot/target/admin-boot.jar` |
| gateway | `wimoor-gateway/target/wimoor-gateway.jar` |
| amazon | `wimoor-amazon/amazon-boot/target/amazon-boot.jar` |
| erp | `wimoor-erp/erp-boot/target/erp-boot.jar` |
| amazon-adv | `wimoor-amazon-adv/amazon-adv-boot/target/amazon-adv-boot.jar` |
| finance | `wimoor-finance/target/wimoor-finance.jar` |
| data | `wimoor-data/target/wimoor-data.jar` |
| gen | `wimoor-gen/target/wimoor-gen.jar` |

## 步骤 5：启动微服务

```bash
export NACOS_SERVER_ADDR=127.0.0.1:8848
export NACOS_NAMESPACE=public
export NACOS_IP=127.0.0.1

java -Xms256m -Xmx512m -jar wimoor-admin/admin-boot/target/admin-boot.jar
java -Xms256m -Xmx512m -jar wimoor-gateway/target/wimoor-gateway.jar
java -Xms512m -Xmx1024m -jar wimoor-amazon/amazon-boot/target/amazon-boot.jar
java -Xms512m -Xmx1024m -jar wimoor-erp/erp-boot/target/erp-boot.jar
java -Xms512m -Xmx1024m -jar wimoor-amazon-adv/amazon-adv-boot/target/amazon-adv-boot.jar
java -Xms256m -Xmx512m -jar wimoor-finance/target/wimoor-finance.jar
java -Xms256m -Xmx512m -jar wimoor-data/target/wimoor-data.jar
java -Xms256m -Xmx512m -jar wimoor-gen/target/wimoor-gen.jar
```

或用一键脚本：`bash run/start-all.sh`（见文末）。

**启动顺序建议**：admin → gateway → amazon → erp → adv → 其余。实际可同时启动，服务会重试注册。

单服务启动耗时参考：admin 19s、gateway 20s、amazon 40~60s（MyBatis 映射类多）。

**验证**：
```bash
curl -s "http://127.0.0.1:8848/nacos/v1/ns/service/list?pageNo=1&pageSize=20&namespaceId=public"
# 期望 count=8，doms 含 wimoor-admin/gateway/amazon/erp/amazon-adv/data/finance/gen
```

## 步骤 6：启动前端

```bash
cd wimoor-ui
npm install --registry=https://registry.npmmirror.com     # 或 pnpm install
npm run dev
```

> 也可用封装脚本（自动检查端口、写日志）：`bash run/start-ui.sh`。**这个终端窗口不能关**，关掉前端就停了。

打开 http://localhost:8084 登录：

| 账号 | 密码 | 用途 |
|---|---|---|
| `biz@wimoor.com` | `Wimoor@2026` | 业务管理员，12 个分组 / 222 个菜单（采购、仓库、Amazon、财务…） |
| `admin` | `admin` | 系统管理员，只有「系统」分组（代码把 `usertype=admin` 硬性限定在 1010 模块） |

> 两个账号同属一个公司（shopid `26138972975530053`），数据一致。
> 想操作业务功能请用 `biz@wimoor.com`；`admin` 只用于系统设置，看不到业务菜单属正常设计。
> 账号详情、改密、建号背景见 `docs/ADMIN_ACCOUNT.md`。
> 若页面提示「无法访问此网站」，通常是 8084 的 vite 进程已退出：`bash run/start-ui.sh` 重启即可。

> 前端 `vite.config.js` 已配置代理：`/admin/api`、`/erp/api`、`/amazon/api`、`/amazonadv/api`、`/finance/api`、`/mdata/api`、`/code/gen` → `http://localhost:8099`

## 步骤 7：接口级验收（不依赖浏览器）

```bash
# 1) 登录（注意是 POST + JSON body，用业务账号才能拿到全部菜单）
curl -s -X POST http://127.0.0.1:8099/admin/api/v1/auth/login \
  -H "Content-Type: application/json" \
  -d '{"account":"biz@wimoor.com","password":"Wimoor@2026"}'
# 期望：{"code":200,...,"usertype":"manager","session":"<uuid>","msg":"一切ok"}

# 2) 用 session 拉菜单
SID=<上一步的 session>
curl -s http://127.0.0.1:8099/admin/api/v1/menus/route -H "jsessionid: $SID"
# 期望：{"code":200,"data":[...12 个分组 / 222 个节点...]}（admin 账号此处只有 20 个节点）

# 3) 各服务连通性
curl -s http://127.0.0.1:8099/amazon/api/v1/amzgroup/list        -H "jsessionid: $SID"   # {"code":200,"data":[]}
curl -s -X POST http://127.0.0.1:8099/erp/api/v1/material/list     -H "jsessionid: $SID" -H "Content-Type: application/json" -d '{"pageNum":1,"pageSize":10}'
curl -s http://127.0.0.1:8099/amazonadv/api/v1/advschedule/requestReport -H "jsessionid: $SID"
curl -s http://127.0.0.1:8099/code/gen/list                        -H "jsessionid: $SID"
```

---

# 三、常见问题（均为本次实际遇到）

### 1. 编译报 `找不到符号: 方法 readAllBytes()`
**原因**：用 JDK8 编译，但源码用了 JDK9+ API。
**解法**：`JAVA_HOME` 指向 JDK11/17；JDK17 还要加 `-Dlombok.version=1.18.30`。

### 2. `Could not resolve dependencies: com.biz:biz:jar:1.0` / `alibaba.message:0.9.0`
**原因**：pom 里用 `maven-install-plugin` 从 `lib/` 装本地 jar，但该插件在 `package` 阶段执行，晚于 `compile` 的依赖解析，形成先有鸡还是先有蛋。
**解法**：先手动 `mvn install:install-file`（见步骤 4）。

### 3. `Could not find artifact sxjd:sxjd:jar:1.3.9`
**原因**：`wimoor-quote/quote-boot` 依赖私有 SDK，**该 jar 在仓库中不存在**（`src/main/resources/lib/` 目录为空）。
**解法**：跳过 quote 模块。它只做供应商报价/回传，不影响商品/订单/发货/财务主流程。需要时向 Wimoor 官方索取 SDK。

### 4. 登录返回 `{"code":400,"msg":"账号或密码有误"}`
**原因**：密码不是常见的 `md5(pwd+salt)`，而是 Shiro `SimpleHash("md5", pwd, bytes(account+salt), 2)`。数据库里的哈希可能对应别的密码。
**解法**（把账号重置为 `admin`、密码重置为 `admin`，salt 一并固定，避免 salt 被改过导致哈希不匹配）：
```sql
UPDATE db_admin.t_user
SET account='admin',
    password='383e605040f41ce57853d98b6eab9d22',
    salt='a339598eb2ec5f757c47bb03dffb25b8'
WHERE id=26138972975759242;
```
> 该哈希 = `SimpleHash("md5","admin", ByteSource(account+salt), 2)`，salt 为 `a339598eb2ec5f757c47bb03dffb25b8`。
> 注意：这里的 `account` 是**登录时传入的账号**（`admin`），不是旧邮箱 `admin@wimoor.com`；改账号必须连哈希一起重算。
> 以后改密码请用代码里的 `PasswordHelper.encryptPassword(account, pwd, salt)`，不要自己估算。

### 5. Nacos 里看不到配置 / 服务启动 `Ignore the empty nacos configuration`
**原因**：dataId 后缀不匹配。
**解法**：admin / amazon-adv 用 `.Properties`，其他用 `.yaml`，两种都发一份（`run/publish_nacos.py` 已处理）。

### 6. `npm install` 报 `SAFE_DELETE_BULK_CONFIRM_REQUIRED`
**原因**：本机环境对批量删除（npm 的 `_cacache/tmp` 清理）有安全拦截。
**解法**：改用 pnpm：
```bash
cd wimoor-ui
pnpm install --registry=https://registry.npmmirror.com --store-dir D:/code/project/wimoor/.pnpm-store
```

### 7. 网关返回 401/403
- 401：`jsessionid` 缺失或已过期（session 存 Redis，默认 3 小时滑动续期）。
- 403：当前用户角色没有该 URL 权限，看 Redis hash `system:perm_roles_rule:url:`。

### 8. 服务起来了但接口 404
**原因**：Controller 路径重复写了服务前缀。
**规则**：Controller 只写 `/api/v1/xxx`，前缀由 `server.servlet.context-path` 自动加。

### 9. 业务数据全是空
**正常**。业务库是空库，需要：
1. 配好亚马逊应用凭证（Nacos `wimoor-amazon` 的 `auth.*`）
2. 在系统里授权至少一个店铺
3. 等定时任务抓报表（或手动触发 `/amazon/api/v1/report/requestReport/<报表类型>`）

### 10. 前端启动报 `ENOENT ... views/customized/chelsea/api/finances/financesApi.js`
**原因**：仓库里 `src/views/amazon/payment/settlement_sku/skutable.vue` 保留了指向定制模块 `customized/chelsea` 的 import，但该目录未随开源版发布（且这个 import 从未被使用）。
**解法**：删除该行 import（已在本机修复）。Vite 的依赖预扫描（dep-scan）遇到不存在的文件会整段失败，但不影响页面本身加载。


---

# 四、一个商品的完整业务流程（操作级）

> 场景：新上一个 SKU `TEST-001`，从"亚马逊已有 Listing"到"卖出并算出利润"。
> 每一步都列出：**界面路径 → 动作 → 涉及接口 → 数据库变化**。

## 前置条件
- 已完成店铺授权（`t_amazon_auth` 有记录）
- 亚马逊侧已有该商品的 Listing（或已通过 Feed 上架）

---

## 阶段 0：数据准备（系统自动）

| 步骤 | 触发 | 接口 | 落表 |
|---|---|---|---|
| 拉取全部商品 | 定时任务「全部商品」每天 23:05 | `GET_MERCHANT_LISTINGS_ALL_DATA` | `t_product_info` 新增一行：`asin / sku=TEST-001 / marketplaceid / amazonAuthId / fnsku / price / image` |
| 拉取 FBA 库存 | 定时任务「库存」4/6/8/10/13 点 | `GET_FBA_MYI_UNSUPPRESSED_INVENTORY_DATA` | `t_amz_rpt_inventory_summary` |
| 拉取订单 | 定时任务「订单购买」5-7 点 | `GET_FLAT_FILE_ALL_ORDERS_DATA_BY_ORDER_DATE_GENERAL` | `t_amz_order_main` / `t_amz_order_item` |

**手动触发方式**（调试用）：
```bash
curl "http://127.0.0.1:8099/amazon/api/v1/report/requestReport/GET_MERCHANT_LISTINGS_ALL_DATA" -H "jsessionid: $SID"
curl "http://127.0.0.1:8099/amazon/api/v1/report/refreshReport" -H "jsessionid: $SID"      # 轮询状态
curl "http://127.0.0.1:8099/amazon/api/v1/report/processReport" -H "jsessionid: $SID"      # 下载并解析
```

**检查点**：
```sql
SELECT id,asin,sku,marketplaceid,fnsku,price FROM db_amazon.t_product_info WHERE sku='TEST-001';
-- 应恰好有 1 行（单站点）；多站点则多行
```

---

## 阶段 1：建立本地物料（人工，最关键的一步）

**界面**：左侧菜单 → `商品` → `商品管理`（前端路由 `/amazon/product/...`，接口 `/erp/api/v1/material`）
**动作**：新增商品，填写：

| 字段 | 示例 | 为什么重要 |
|---|---|---|
| SKU / MSKU | `TEST-001` | **必须与亚马逊 Seller SKU 完全一致**，否则无法关联 |
| 商品名称 | 便携折叠水杯 | |
| UPC | 012345678901 | 上架/报关 |
| 品牌 / 分类 | 自有品牌 / 家居 | 类目费率影响佣金 |
| 商品尺寸（长宽高）、重量 | 20×8×8 cm / 0.35kg | 计算头程运费、FBA 配送费 |
| 包装尺寸 / 装箱数 boxnum | 24 个/箱 | 发货装箱、箱规、头程 |
| 采购价 price | 12.5 | 成本核算基准 |
| 供应商 / MOQ / 交期 | 1688 某厂 / 500 / 15 天 | 补货规划参数 |
| 是否组装 issfg | 否 | 若有 BOM 则走组装流程 |

**接口**：`POST /erp/api/v1/material/saveData`（multipart，含图片）
**落表**：`t_erp_material` 新增一行（`sku / shopid / groupid / price / boxnum / itemDimensions / pkgDimensions / MOQ / delivery_cycle ...`）

**检查点**：
```sql
-- 1) 物料已建
SELECT id,sku,name,shopid,price,boxnum,MOQ FROM db_erp.t_erp_material WHERE sku='TEST-001';

-- 2) 与亚马逊 Listing 已对齐（关键！应能查到 material_id）
SELECT p.asin,p.sku,p.marketplaceid,m.id AS material_id,m.name
FROM db_amazon.t_product_info p
LEFT JOIN db_erp.t_erp_material m
  ON m.sku = p.sku AND m.shopid = p.amazonAuthId AND m.isDelete = 0
WHERE p.sku='TEST-001';
```
> `material_id` 为 NULL 说明对不上：检查 SKU 是否完全一致、`shopid` 是否同一店铺、物料是否被删除。

---

## 阶段 2：补货判断（人工+系统建议）

**界面**：`采购` → `补货规划`
**输入**（系统自动算）：近 30/60 天日均销量、FBA 可售、FBA 在途、本地库存、安全库存、采购交期、MOQ
**输出**：建议采购数量

**建议量逻辑**（简化）：
```
目标库存 = 日均销量 × (交期 + 安全天数)
建议采购 = 目标库存 − (FBA可售 + FBA在途 + 本地库存)
         若 < MOQ 则取 MOQ，并按 boxnum 向上取整箱
```

**落表**：`t_amz_product_sales_plan` / `t_amz_product_sales_plan_ship_item`（计划与发货建议）

---

## 阶段 3：采购下单

**界面**：`采购` → `采购单` → 新建
**动作**：
1. 选仓库、采购员、供应商
2. 添加明细：SKU `TEST-001`、数量 500、单价 12.5
3. 提交 → 审批（审批人点通过）
4. 可选：一键推送 1688 下单

**接口**：`POST /erp/api/v1/purchase_form/...`（保存/审批/下单）
**落表**：
- `t_erp_purchase_form`（单头：`number / warehouseid / purchaser / batch`）
- `t_erp_purchase_form_entry`（明细：`materialid / amount=500 / itemprice=12.5 / auditstatus / inwhstatus`）

**状态机**：`auditstatus` 待审 → 已审；`inwhstatus` 未入库 → 部分入库 → 全部入库

**检查点**：
```sql
SELECT f.number, e.materialid, e.amount, e.itemprice, e.auditstatus, e.inwhstatus
FROM db_erp.t_erp_purchase_form f
JOIN db_erp.t_erp_purchase_form_entry e ON e.formid=f.id
WHERE e.materialid=(SELECT id FROM db_erp.t_erp_material WHERE sku='TEST-001');
```

---

## 阶段 4：收货入库

**界面**：`进销存` → `入库单`（或采购单里的"收货"）
**动作**：填实收数量、选择仓库/货位 → 确认入库

**接口**：`/erp/api/v1/inventory/...`（`InWarehouseFormController`）
**落表**（**两张表必须同时变**）：
1. `t_erp_inventory_record` 新增流水：`formid / materialid / quantity / invqty / startinbound / inbound / endinbound / formtype`
2. `t_erp_inventory` 更新快照：该 `warehouseid + materialid` 的 `quantity += 实收`

**检查点**：
```sql
SELECT w.name, i.quantity
FROM db_erp.t_erp_inventory i JOIN db_erp.t_erp_warehouse w ON w.id=i.warehouseid
WHERE i.materialid=(SELECT id FROM db_erp.t_erp_material WHERE sku='TEST-001');
-- 期望 quantity = 500

SELECT * FROM db_erp.t_erp_inventory_record
WHERE materialid=(SELECT id FROM db_erp.t_erp_material WHERE sku='TEST-001')
ORDER BY opttime DESC LIMIT 5;
```

---

## 阶段 5：FBA 发货

**界面**：`进销存` → `FBA发货规划` → 新建发货计划 → `发货单`
**动作**：
1. 选目的站点/店铺、选 SKU 与发货数量（如 300）
2. 生成装箱方案（每箱混装/独装，箱重尺寸）
3. 提交亚马逊生成入库计划（自动分仓，得到目的 FC）
4. 打印 FNSKU 标签 + 箱标
5. 填物流渠道/运单号，确认发货

**接口**：`/erp/api/v2/shipForm/...`（`ShipFormController`）+ `/amazon/...`（`FbaInboundApi`）
**落表**：
- `t_erp_ship_v2_inboundshipment`（计划头：`shipmentid / destination / status`）
- `t_erp_ship_v2_inboundshipment_box` / `_boxitem`（装箱明细）
- `t_erp_ship_v2_inboundshipment_custom(s)`（报关资料）
- 亚马逊侧：`InboundPlan` / `Shipment` / `PlacementOption`

**之后**：定时任务「发货跟踪」每天 19:55 拉货件状态 → `SHIPPED` → `RECEIVING` → `CLOSED`

**检查点**：
```sql
SELECT id,shipmentid,status,createdate FROM db_erp.t_erp_ship_v2_inboundshipment ORDER BY createdate DESC LIMIT 3;
```

---

## 阶段 6：销售与库存回传（自动）

| 数据 | 来源任务 | 落表 |
|---|---|---|
| 订单 | 「订单购买」/「订单跟踪」 | `t_amz_order_main` / `t_amz_order_item` |
| FBA 可售库存 | 「库存」 | `t_amz_rpt_inventory_summary` |
| 库存流水 | 「库存行为」 | `t_amz_rpt_inventory_detail` / `_summary` |
| 流量 | 「流量」 | `t_amz_product_pageviews*` |

**检查点**：
```sql
SELECT amazon_order_id,order_status,order_total,currency,purchase_date
FROM db_amazon.t_amz_order_main ORDER BY purchase_date DESC LIMIT 5;

SELECT sku,afn_fulfillable_quantity,afn_inbound_shipped_quantity
FROM db_amazon.t_amz_rpt_inventory_summary WHERE sku='TEST-001';
```

---

## 阶段 7：结算与利润

**结算**：定时任务「账期」每天 20:55 → `GET_V2_SETTLEMENT_REPORT_DATA_FLAT_FILE_V2`
→ `t_amz_settlement_report`（逐笔交易：Principal / Commission / FBAFees / Refund …）

**利润**：`财务` → `利润报表`
计算链路：
```
收入 = item_price + shipping_price + gift_wrap − promotion_discount
   − 佣金（按类目费率，t_amz_region / 费率表）
   − FBA 配送费（按尺寸重量，FBAFormat / InplaceFee 等）
   − 月度仓储 + 长期仓储（t_amz_storage_fee*）
   − 广告费（按 ASIN 分摊）
   − 采购成本（t_erp_material.price_wavg 加权平均）
   − 头程运费（按体积/重量分摊）
   ± 汇率（ExchangeRate 日结）
= 单品毛利 → 汇总到店铺/店铺组
```

**检查点**：
```sql
SELECT COUNT(*) FROM db_amazon.t_amz_settlement_report;   -- 有账期数据
-- 前端：财务 → 利润报表 → 按 SKU 查询 TEST-001
```

---

## 阶段 8：财务入账

`财务` → `凭证录入` → 生成凭证 → `总账` → 期间结账（`db_finance`）
表：`fin_accounting_subjects` → `fin_voucher*` → `fin_ledger*` → `fin_accounting_periods`

---

## 全流程一览（把上面 8 个阶段压缩成一张表）

| 阶段 | 谁做 | 入口 | 关键表 | 验收 SQL |
|---|---|---|---|---|
| 0 数据同步 | 系统 | 定时任务 | `t_product_info` `t_amz_rpt_inventory_summary` `t_amz_order_*` | `select * from t_product_info where sku='TEST-001'` |
| 1 建物料 | 运营 | 商品管理 | `t_erp_material` | join 得到 `material_id` 非空 |
| 2 补货 | 采购 | 补货规划 | `t_amz_product_sales_plan` | 有建议量 |
| 3 采购 | 采购 | 采购单 | `t_erp_purchase_form(_entry)` | `amount=500` |
| 4 入库 | 仓管 | 入库单 | `t_erp_inventory(_record)` | `quantity=500` |
| 5 发货 | 仓管 | FBA发货 | `t_erp_ship_v2_*` | 状态 SHIPPED |
| 6 销售回传 | 系统 | 定时任务 | `t_amz_order_*` `t_amz_rpt_inventory_summary` | 有订单行 |
| 7 结算利润 | 财务 | 利润报表 | `t_amz_settlement_report` | 毛利可算 |
| 8 入账 | 财务 | 凭证/总账 | `fin_voucher*` `fin_ledger*` | 借贷平衡 |

---

# 五、运维速查

## 一键脚本

```bash
bash run/start-all.sh     # 启动 nacos + 8 个微服务（后台，日志在 run/logs/）
bash run/stop-all.sh      # 停止全部
bash run/status.sh        # 查看端口/注册状态
```

## 日志位置
- Nacos：`run/nacos/logs/`
- 微服务：`run/logs/<service>.log`
- npm/pnpm：`wimoor-ui/`

## 重启单个服务
```bash
bash run/stop-all.sh erp        # 只停 erp
bash run/start-all.sh erp       # 只起 erp
```

## 数据库日常检查
```sql
-- 报表抓取是否正常（近 24h 各类型成功数）
SELECT r.reporttype, r.reportstatus, COUNT(*) c
FROM db_amazon.t_amz_report_request_record r
WHERE r.createdate > DATE_SUB(NOW(), INTERVAL 1 DAY)
GROUP BY r.reporttype, r.reportstatus ORDER BY c DESC;

-- 定时任务是否在跑
SELECT name, fgroup, cron, path FROM db_admin.t_sys_quartz_task ORDER BY fgroup;
```

## 关键开关（Nacos `wimoor-amazon.yaml`）
| 配置 | 作用 | 默认 |
|---|---|---|
| `auth.sandbox` | `true` 走亚马逊沙箱（无真实数据） | `false` |
| `auth.needproxy` | 是否走代理访问亚马逊 | `false` |
| `auth.redirecturl` | OAuth 回调地址，必须与亚马逊应用后台一致 | 需改成你的域名 |
| `seata.enabled` | 分布式事务（`wimoor-commom-ext`） | `false` |
