# Wimoor ERP —— AI 项目说明书

> 本文档面向 AI 助手（以及接手项目的工程师）。目标是让你在**不读完全部 4800+ 个 Java 文件**的情况下，准确判断"某个需求应该改哪个模块、哪张表、哪条链路"。
>
> 生成时间：2026-12-09 | 基于仓库实际代码与数据库实测结果

---

## 1. 项目身份速览

| 项 | 值 |
|---|---|
| 名称 | Wimoor ERP（国内开源跨境电商 ERP，主打亚马逊） |
| 开源协议 | MIT，支持商用 |
| 官网/文档 | https://wimoor.com / https://wiki.wimoor.com |
| 架构模式 | 微服务 + 前后端分离 + 中央登录（CAS，可选） |
| 代码规模 | Java 约 4,500 个文件，Vue 约 800 个 `.vue` |
| 构建 | Maven 多模块，`groupId=com.wimoor`，版本 `2.0.0` |

### 1.1 技术栈实测版本

| 层 | 技术 | 说明 |
|---|---|---|
| 基础框架 | Spring Boot **2.6.13** | 父 POM 统一管理 |
| 微服务 | Spring Cloud **2021.0.5** + Spring Cloud Alibaba **2021.0.5.0** | Nacos 注册/配置中心 |
| 注册配置 | Nacos **2.1.0**（standalone） | 端口 8848 |
| 分布式事务 | Seata 1.5.2 | **默认关闭**（`seata.enabled=false`），仅分库后才需要 |
| ORM | MyBatis-Plus 3.4.3 + 原生 MyBatis XML | `field-strategy=ignored`，`update-strategy=IGNORED` |
| 连接池 | Druid 1.2.19 | |
| 缓存/会话 | Redis（Spring Data Redis + Shiro-Redis） | 登录 session 存 Redis |
| 鉴权 | Apache Shiro + CAS 单点登录（可选） | 网关做统一 token 校验 |
| 定时任务 | Quartz（JDBC 集群模式）+ `db_quartz` 库 | 由 admin 统一调度，HTTP 调用各服务 |
| 前端 | Vue 3 + Vite + Element Plus + ECharts | 端口 8084，代理到网关 8099 |
| 亚马逊 SDK | **内置自研 fork**：`com.amazon.spapi`（`amazon-sp-api` 模块） | 非官方 Maven 依赖，直接读源码 |

> ⚠️ **JDK 关键点**：`pom.xml` 声明 `<java.version>9</java.version>`，代码实际使用了 `InputStream.readAllBytes()`、`Map.of(...)` 等 **JDK 9+ API**。用 JDK 8 编译会直接失败。构建必须 JDK 11 / 17；若用 JDK 17 需把 `lombok.version` 升到 1.18.30+（默认 1.18.18 不兼容 17）。

---

## 2. 仓库地图

```
wimoor/
├── wimoor-common/          # 公共基础库（8 个子模块，被所有服务依赖）
├── wimoor-gateway/         # API 网关（Spring Cloud Gateway，端口 8099）
├── wimoor-admin/           # 管理端：登录/用户/角色/菜单/字典/定时任务调度（8100）
├── wimoor-amazon/          # 亚马逊核心域（8102）★最核心、代码量最大
├── wimoor-amazon-adv/      # 亚马逊广告域（8103）
├── wimoor-erp/             # 采购/库存/仓储/发货/财务（8101）
├── wimoor-finance/         # 财务总账/凭证/结账（8106）
├── wimoor-data/            # 数据查询服务（8104）
├── wimoor-quote/           # 供应商报价（8105，缺第三方 SDK，默认无法构建）
├── wimoor-gen/             # 代码生成器（8107）
├── wimoor-ui/              # Vue3 前端（8084）
├── init-config/            # 初始化脚本：nacos 配置、MySQL 结构与数据、seata
└── run/                    # （本机启动时新增）nacos/seata 可执行体与启动脚本
```

### 2.1 模块职责与端口

| 模块 | 端口 | context-path | 主要数据库 | 职责 |
|---|---|---|---|---|
| `wimoor-gateway` | 8099 | — | 无 | 统一入口、路由、鉴权、限流；把 `jsessionid` 换成 `X-USERINFO` 头 |
| `wimoor-admin` | 8100 | `/admin` | `db_admin` + `db_quartz` | 登录（本地+CAS+微信）、用户/角色/权限/菜单/字典、多店铺、**定时任务调度中枢**、AI 问答 |
| `wimoor-amazon` | 8102 | `/amazon` | `db_amazon` | 店铺授权、商品/Listing、订单、FBA 库存、报表抓取、利润计算、Feed、消息订阅 |
| `wimoor-amazon-adv` | 8103 | `/amazonadv` | `db_amazon_adv` | 广告（SP/SB/SD）报表申请与读取、广告活动管理 |
| `wimoor-erp` | 8101 | `/erp` | `db_erp` | 物料(SKU)、采购、1688、仓库、出入库、FBA 发货、物流、组装 |
| `wimoor-finance` | 8106 | `/finance` | `db_finance` | 会计科目、凭证、总账、结账、期间 |
| `wimoor-data` | 8104 | `/mdata` | 跨库 | 通用数据查询/报表数据源 |
| `wimoor-quote` | 8105 | `/quote` | `db_quote` | 供应商报价、采购单回传给供应商（依赖 `sxjd` 私有 SDK） |
| `wimoor-gen` | 8107 | `/code` | `db_admin` | 代码生成器 |
| `wimoor-ui` | 8084 | — | — | Vue3 单页应用 |

### 2.2 wimoor-common 子模块

| 子模块 | 内容 |
|---|---|
| `common-core` | `Result`、`ResultCode`、`UserInfo`、`BizException`、`GeneralUtil`、`HttpClientUtil` |
| `common-core-ext` | 扩展工具、Excel/POI 封装 |
| `common-entity` | 通用实体基类 |
| `common-mvc` | 全局异常、参数校验、Swagger 封装 |
| `common-mybatis` | **`ReplaceTableInterceptor`（跨库表名替换，见 §4.4）** |
| `common-redis` | Redis 配置、`CacheConstants` |
| `common-storage` | 阿里云 OSS / MinIO / FTP 文件存储抽象 |
| `common-swagger` | Swagger 文档 |

---

## 3. 运行时架构

### 3.1 请求链路

```
浏览器 (Vue3, :8084)
   │  axios，Header: jsessionid = <登录返回的 session uuid>
   ▼
wimoor-gateway (:8099)  ← Spring Cloud Gateway
   │  1) 白名单匹配 security.ignoreUrls → 直接放行
   │  2) 否则校验 redis: CacheConstants.LOGIN_TOKEN_KEY + jsessionid 是否存在
   │  3) 续期 3 小时；JSON 反序列化成 UserInfo
   │  4) checkAuthority()：非 admin/manager 时，按 redis hash
   │     `system:perm_roles_rule:url:` 做 URL-角色匹配
   │  5) 把 UserInfo JSON URL-Encode 后写入请求头 X-USERINFO
   ▼
目标微服务 (:8100~8107, 各自 context-path)
   │  服务内通过 `X-USERINFO` 解析当前用户（common-mvc）
   ▼
MySQL (8 个库) / Redis / Nacos
```

### 3.2 关键常量

| 常量 | 值 | 位置 |
|---|---|---|
| `CacheConstants.LOGIN_TOKEN_KEY` | 登录 token 前缀 | `common-redis` |
| `HEADER_USER_INFO` | `X-USERINFO` | `wimoor-gateway/.../SecurityGlobalFilter.java` |
| 权限规则 hash key | `system:perm_roles_rule:url:` | 同上 |
| session 请求头 | `jsessionid` | 前端 `utils/request` |

### 3.3 网关路由表（Nacos dataId `wimoor-gateway.yaml`）

| Path 前缀 | 目标服务 |
|---|---|
| `/admin/**` | `wimoor-admin` |
| `/erp/**` | `wimoor-erp` |
| `/amazon/**` | `wimoor-amazon` |
| `/amazonadv/**` | `wimoor-amazon-adv` |
| `/quote/**` | `wimoor-quote` |
| `/mdata/**` | `wimoor-data` |
| `/finance/**` | `wimoor-finance` |
| `/code/**` | `wimoor-gen` |

> 另有 `discovery.locator.enabled=true`，即 `/服务名/**` 也可直达（小写服务名）。

---

## 4. 开发者必须遵守的约定

### 4.1 URL 规则
- 所有业务接口形如 `/{服务前缀}/api/v{n}/{域}/{动作}`，例：`/erp/api/v1/material/list`。
- **服务内** Controller 只写 `/api/v1/xxx`，前缀由 `server.servlet.context-path` 提供。
- 同一资源常见两代版本共存：`/api/v1/shipForm`（旧）与 `/api/v2/shipForm`（新）。改需求前确认前端调用的是哪一版。

### 4.2 统一返回体
```java
Result<T> { Integer code; String msg; T data; }
// 成功：Result.success(data) → code=200, msg="一切ok"
// 失败：Result.failed(msg)   → code=400
// 分页：MyBatis-Plus IPage，data.records / data.total
```

### 4.3 当前用户获取
从请求头 `X-USERINFO`（URL-Encoded 的 `UserInfo` JSON）解析，不要自己读 token。
`UserInfo` 关键字段：`id / account / usertype(admin|manager|user) / shopid / groupid / roles / groups / datalimits`。

### 4.4 跨库查询机制（重要，容易踩坑）

**一个服务只配一个主数据源**，但业务需要读别的库。解决办法是 `ReplaceTableInterceptor`（MyBatis 拦截器）+ 每个服务 Nacos 配置里的 `db.otherTables`：

```yaml
db:
  otherTables:
    - db_erp.t_erp_material
    - db_admin.t_userinfo
```

规则：
1. SQL 里**直接写裸表名**（如 `join t_erp_material`），拦截器会把 `t_erp_material ` 替换成 `db_erp.t_erp_material `。
2. 替换用字符串 `table + " "` 匹配，**表名后必须有空格**；写 `t_erp_material,` 或带别名时容易漏。
3. 只有 `Executor.query` 被拦截，**insert/update/delete 不生效**——跨库只能读，不能写。
4. 前提：所有库在同一 MySQL 实例，且账号有跨库权限。

### 4.5 ID 生成
主键多为 `bigint unsigned`，由 `IdWorker`/雪花或数据库序列（`t_erp_serial_num`）生成，**不要用自增假设**，写代码时用 `@TableId(type = IdType.INPUT)` 或 mapper 提供的 `uuid()`。

### 4.6 定时任务写法
- 任务定义在 `db_admin.t_sys_quartz_task`（字段：`name / fgroup / cron / path / parameter / description`）。
- **`path` 是一个完整 HTTP URL**，指向目标服务的接口，如
  `http://wimoor-amazon/amazon/api/v1/report/processReport`。
- 执行器 `QuartzTaskFactory`（在 admin 中）用 `RestTemplate` 直接 GET 该 URL。
- 因此：**新增定时任务 = 在目标服务暴露一个幂等的 GET 接口 + 往 `t_sys_quartz_task` 插一行**。

---

## 5. 数据库地图

8 个业务库 + 2 个基础设施库。**全部在同一 MySQL 实例**（`127.0.0.1:3306`）。

| 库 | 表数量 | 归属服务 | 关键表 |
|---|---|---|---|
| `db_admin` | 90 | admin | `t_user` `t_role` `t_sys_menu` `t_sys_role_menu` `t_sys_permission` `t_sys_dict` `t_sys_quartz_task` `t_shop` `t_user_shop` `t_userinfo` `t_manager_limit` |
| `db_amazon` | 245 | amazon | 见 §6 |
| `db_amazon_adv` | 155 | amazon-adv | `t_amz_adv_auth` `t_amz_adv_profile` `t_amz_advert_report_summary` `t_amz_adv_campaign` `t_amz_adv_adgroup` `t_amz_adv_browsenode` |
| `db_erp` | 191 | erp | `t_erp_material` `t_erp_purchase_form` `t_erp_inventory` `t_erp_ship_*` `t_erp_warehouse*` `t_erp_material_customs` |
| `db_finance` | 76 | finance | `fin_accounting_subjects` `fin_voucher*` `fin_accounting_periods` `fin_ledger*` |
| `db_quartz` | 11 | admin | `qrtz_*`（Quartz 标准 11 张表） |
| `db_quote` | 22 | quote | `t_order` `t_order_supplier` `t_purchase_alibaba_*` |
| `db_datamove` | 4 | — | 数据迁移日志 |
| `nacos` | 11 | 基础设施 | Nacos 自身配置库 |
| `seata` | 4 | 基础设施 | `global_table` `branch_table` `lock_table` `distributed_lock` |

### 5.1 种子数据（已随 `init-config/mysql/数据` 导入）

| 表 | 行数 | 说明 |
|---|---|---|
| `db_admin.t_sys_menu` | 225 | 全部菜单（前端动态路由来源） |
| `db_admin.t_sys_role_menu` | 143 | 角色-菜单授权 |
| `db_admin.t_sys_dict` / `t_sys_dict_item` | 16 / 56 | 数据字典 |
| `db_admin.t_sys_quartz_task` | 64 | **全部亚马逊抓取定时任务** |
| `db_admin.t_role` | 7 | 角色 |
| `db_admin.t_user` | 1 | `admin` / `admin`（超级管理员，usertype=admin） |
| `db_amazon.t_marketplace` | 20+ | 亚马逊站点（已含 endpoint / 币种 / 语言 / aws_region） |
| 业务表（amazon/erp/finance） | 0 | **空库**，需要绑定真实店铺后由抓取任务填充 |

> 推测：`t_amz_region` 用于广告授权（`code/name/client_id/client_secret`），`t_marketplace` 用于 SP-API 站点。

---

## 6. 亚马逊对接（项目最核心部分）

### 6.1 内置的 SP-API SDK（`wimoor-amazon/amazon-sp-api`）

这不是 Maven 依赖，而是把官方 Java SDK **拷进仓库并改造**：

```
com/amazon/spapi/
├── api/                 # 30 个 API 类，每个对应一个 SP-API 业务域
│   ├── OrdersV0Api / ReportsApi / FeedsApi / FinancesApi / FbaInboundApi
│   ├── FbaInventoryApi / ProductPricingApi / CatalogApi / ListingsApi
│   ├── SellersApi / TokensApi / NotificationsApi / SalesApi / FeesApi ...
├── auth/                # OAuth、HttpBasicAuth、ApiKeyAuth
├── client/              # ApiClient（OkHttp + Gson）、ApiException、JSON
├── model/               # 40+ 域的数据模型（orders / reports / fulfillmentinbound ...）
├── documents/           # 报表文档下载（GZIP 解码）
└── SellingPartnerAPIAA/ # ★ LWA 授权核心
    ├── LWAAuthorizationCredentials
    ├── LWAAuthorizationSigner / LWAClient / LWAClientScopes
    ├── LWAAccessTokenCache(Impl)      # access_token 缓存
    ├── RestrictedDataTokenSigner      # PII（收件人姓名/地址）需 RDT
    └── RateLimitConfiguration(OnRequests)
```

### 6.2 授权模型（LWA / OAuth2）

```
卖家在亚马逊点击授权
   ▼  回调 redirecturl（配置项 auth.redirecturl）
拿到 spapi_oauth_code
   ▼  POST https://api.amazon.com/auth/o2/token
       grant_type=authorization_code&code=...&client_id&client_secret&redirect_uri
拿到 refresh_token
   ▼  写入 db_amazon.t_amazon_auth.refresh_token（含 region / groupid / sellerid / shop_id）
后续所有调用：
   LWAClient 用 refresh_token 换 access_token（缓存 1 小时）
   ▼
ApiClient.build() → 按 region 选 endpoint → 发起请求
```

关键配置（Nacos `wimoor-amazon.yaml` → 前缀 `auth`）：

```yaml
auth:
  clientId / clientSecret / appid / accessKeyId / secretKey   # LWA 应用凭证
  sandbox: false          # true = 走 sandbox.sellingpartnerapi-*.amazon.com
  needproxy: false        # 是否走代理（proxy_ip / proxy_port 存在 t_amazon_auth）
  redirecturl: https://<你的域名>/authresult
```

**Region ↔ Endpoint 映射**（`ApiBuildService.getEndPoint()`）：

| AWS Region | 业务区域 | 生产 Endpoint |
|---|---|---|
| `us-east-1` | NA（北美/巴西） | `https://sellingpartnerapi-na.amazon.com` |
| `eu-west-1` | EU（欧洲/中东/印度） | `https://sellingpartnerapi-eu.amazon.com` |
| `us-west-2` | FE（远东/澳洲/新加坡） | `https://sellingpartnerapi-fe.amazon.com` |

### 6.3 ★ 报表驱动（Report Pipeline）—— 整个 ERP 的数据来源

**Wimoor 不实时调用 Orders / Inventory 等 API 拉数据，而是通过"申请报表 → 轮询 → 下载 TSV → 解析入库"这一套异步管道。**

```
① 申请      POST /reports/2021-06-30/reports        (ReportsApi.createReport)
              body: {reportType, dataStartTime, dataEndTime, marketplaceIds}
              → reportId 存入 t_amz_report_request_record
                           │
② 轮询      GET  /reports/2021-06-30/reports?reportTypes=...   (定时任务"更新处理"/"处理报表")
              状态 IN_QUEUED → IN_PROGRESS → DONE
                           │
③ 取文档    GET  /reports/2021-06-30/documents/{reportDocumentId}
              → 返回 {url, compressionAlgorithm=GZIP}
                           │
④ 下载      HttpClient GET url（GZIP 流）
                           │
⑤ 解析入库  IReportService.treatResponse(BufferedReader)
              每个报表类型一个 Impl，按 \t 分列，先 delete 旧数据再 insert
```

**代码位置**：
- 调度入口：`amazon-boot/.../report/controller/ReportController.java`
- 管道编排：`report/service/impl/HandlerReportServiceImpl.java`
- 回调样板：`report/service/impl/ApiCallbackGetReport*.java`
- 47 个报表处理器：`report/service/impl/ReportAmz*ServiceImpl.java`

**报表类型注册表**：`db_amazon.t_amz_report_request_type`（`ename / code / bean / day / disabled`），
例如 `SettlementReport → GET_V2_SETTLEMENT_REPORT_DATA_FLAT_FILE_V2 → bean=reportAmzSettlementListService`。
**新增一种报表 = 新建一个 `ServiceImpl` + 在表里注册一行。**

已支持的报表（37 种，节选）：
订单（按购买日/按更新日）、FBA 库存、预留库存、库存行为明细/汇总、库龄、仓储费、长期仓储费、FBA 预估费用、退货、赔偿、结算（账期）、交易明细、店铺绩效、流量（Sales & Traffic）、全量/在售/可售商品、发票、欧洲分国库存、优惠券、促销、差评、浏览树、品牌分析、EPR、VAT……

### 6.4 Feed（反向写入亚马逊）

`feed` 包：把本地操作提交给亚马逊（改价、改库存、创建 FBA 入库计划等）。

```
本地生成 XML/Excel 模板 → POST /feeds/2021-06-30/documents（上传）
→ POST /feeds/2021-06-30/feeds（createFeed）→ feedId 入 t_amz_submit_feed_queue
→ 定时任务「提交处理」(每 5 分钟) POST /amazon/api/v0/feed/process
→ 轮询 GET /feeds/{feedId}，成功/失败回写 t_amazon_feed_status
```
关键类：`FeedController`、`FeedFileInboundFBAXML`、`FeedFileInboundFBAExcel`、`ApiCallbackCreateFeed`。

### 6.5 通知订阅（Notifications）

`notifications` 包：订阅 `ORDER_CHANGE` / `LISTING_ITEM_CHANGE` 等事件，配合 SQS（配置项 `aws.sqsStandArn` / `aws.sqsFifoArn`）接收推送，减少全量轮询。
相关任务：`消息订阅`、`消息注册`（cron 每年 8/23 执行一次）。

### 6.6 广告域（`wimoor-amazon-adv`）

- 独立授权：`db_amazon_adv.t_amz_adv_auth`、`t_amz_adv_profile`（广告账户 profileId）。
- 独立 API：Amazon Advertising API（`adv_end_point` 在 `t_marketplace`）。
- 同样是**报表管道**：申请 → 读取 → 入库 `t_amz_advert_report_summary(_month)`。
- 另有「快照」链路：`requestSnapshot` / `readSnapshot`（广告活动/关键词当前状态）。
- 相关任务：报表申请/读取（日、夜、2 小时间隔轮次）、快照申请/读取、Portfolios 刷新、提醒。

### 6.7 亚马逊数据表速查（`db_amazon`）

| 领域 | 表 |
|---|---|
| 授权/店铺 | `t_amazon_auth`（refresh_token、sellerid、region、groupid、shop_id、proxy）、`t_amazon_group`、`t_amazon_seller_market`、`t_marketplace`、`t_amz_region`、`t_market_priority` |
| 商品/Listing | `t_product_info`（asin/sku/marketplaceid/amazonAuthId/fnsku/parentAsin）、`t_product_in_opt`（msku 覆盖/利润配置）、`t_amz_product_refresh*`、`t_amz_product_sales_plan`、`t_product_in_presale/aftersale/autoprice`、`t_amz_product_pageviews*` |
| 订单 | `t_amz_order_main`、`t_amz_order_item`、`t_amz_order_buyer_ship_address`、`t_amz_order_main_archive`、`t_amz_returns_report`、`t_amz_fulfillment_order*`（MCF 多渠道） |
| FBA 库存 | `t_amz_rpt_inventory_summary`、`t_amz_rpt_inventory_detail`、`t_amz_rpt_inventory_age`、`t_amz_rpt_inventory_country`、`inventory_reserved_report`、`t_amz_inventory_health`、`t_amz_inventory_planning` |
| FBA 入仓 | `t_erp_ship_v2_inboundshipment*`（v2，新）、`t_erp_ship_inboundshipment*`（v1） |
| 财务/结算 | `t_amz_settlement_report`、`t_amz_settlement_acc_report`、`t_amz_payment_report`、`t_amz_transaction_report`、`t_amz_storage_fee*`、`t_amz_fba_reimbursements*` |
| 报表管道 | `t_amz_report_request_record`、`t_amz_report_request_type`、`t_amazon_feed_status`、`t_amz_submit_feed_queue` |
| 广告(跨库) | `db_amazon_adv.t_amz_adv_*` |

---

## 7. 核心业务链路（代码级）

### 7.1 SKU（本地物料）↔ ASIN（亚马逊刊登）的绑定关系

**这是理解整个系统的钥匙。**

```
db_erp.t_erp_material        db_amazon.t_product_info
  id      (物料ID)             id       (刊登ID)
  sku     (MSKU/本地SKU)  ←→   sku      (Seller SKU)
  shopid  (店铺)          ←→   amazonAuthId / shop_id
  groupid (店铺组)
```

关联条件（见 `ProductInfoMapper.xml`）：
```sql
left join t_erp_material m
  on m.sku = ifnull(op.msku, t.sku)
 and m.shopid = #{shopid}
 and m.isDelete = 0
```
即：**同一个 Seller SKU 在多个站点有多个 `t_product_info` 行（每个 marketplace 一行），但只对应一条本地物料。**
`t_product_in_opt.msku` 可以覆盖 seller SKU，用于"多个亚马逊 SKU 合并成一个本地 SKU"的场景。

**业务含义**：亚马逊侧（ASIN/Listing/订单/FBA 库存）是"外部事实"，本地物料（采购成本、供应商、包装、报关）是"内部主数据"，两者靠 SKU 对齐后，才能算利润、做补货、发货。

### 7.2 主流程（下单→回款）

```
[基础资料]  店铺授权 t_amazon_auth  →  店铺组 t_amazon_group  →  仓库 t_erp_warehouse
                                          │
[商品]      t_product_info(ASIN) ──同步── t_erp_material(SKU)
             ▲ 定时任务「全部商品/上架商品/更新商品对象」
             │
[销售预测]  t_amz_product_sales_plan  →  t_amz_product_sales_plan_ship_item
             ▲ 定时任务「亚马逊销售计划」
             │
[采购]      t_erp_purchase_form → t_erp_purchase_form_entry（明细，含 amount/itemprice/auditstatus/inwhstatus）
             │  审批 → 下单（可对接 1688：t_erp_purchase_alibaba_order_*）
             ▼
[入库]      t_erp_inventory_record（+invqty/fulfillable 前后值）→ t_erp_inventory（当前库存）
             │
[发货 FBA]  t_erp_ship_v2_inboundshipment（计划/装箱/报关）
             │  → Feed 创建亚马逊入库计划（FbaInboundApi）→ 打印箱标 → 物流轨迹
             ▼
[亚马逊销售] t_amz_order_main / t_amz_order_item（报表抓取）
             │  FBA 仓自动扣减 → t_amz_rpt_inventory_summary
             ▼
[结算]      t_amz_settlement_report（账期）→ t_amz_transaction_report（明细）
             ▼
[利润]      profit 包：按 SKU 汇总 收入 - 佣金 - FBA费 - 仓储费 - 广告费 - 采购成本 - 头程
             ▼
[财务]      db_finance：凭证 → 总账 → 结账
```

### 7.3 ERP 域模块（`wimoor-erp`）

| 包 | 职责 | 关键 Controller |
|---|---|---|
| `material` | 物料/SKU、分类、品牌、供应商、组装(BOM)、耗材 | `MaterialController` `/api/v1/material`、`AssemblyFormController` |
| `purchase` | 采购计划、采购单、审批、1688 下单与对账 | `PurchaseFormController` `/api/v1/purchase_form`、`AlibabaController` |
| `warehouse` | 仓库、货架、货位库存 | `WarehouseController`、`WarehouseShelfInventoryController` |
| `stock` | 入库单、出库单、调拨、盘点、海外仓调拨 | `InWarehouseFormController` `/api/v1/inventory/...` |
| `inventory` | 库存查询、流水、日/月汇总、周转 | `InventoryController`、`InventoryRecordController` |
| `ship` | FBA 发货计划、货件、报关、物流渠道 | `ShipFormController` `/api/v2/shipForm`、`ShipPlanController` |
| `order` | 订单计划、预售、发票、海外仓周期 | `OrderController`、`OrderPlanController` |
| `finance` | 费用分摊、记账项目、账期 | `FinJournalAccountController` |
| `customer` | 客户/客户账户 | `CustomerController` |
| `thirdparty` | 第三方海外仓对接（K5/Ops/XL/YC 四家）、渠道管理 | `ThirdPartyAPIController` |

### 7.4 利润计算（`amazon-boot/.../profit`）

费用项全部建表可配置，而不是硬编码：
`FBAFormat`、`FBALabelingFee`、`FBASipp`、`FixedClosingFee`、`IndividualFee`、`InplaceFee(Format)`、`InventoryStorageFee`、`FBAStorageFee`、`AmazonDeclareRate`（报关税率）、`ExchangeRate`（汇率）。
计算入口：`CalculateProfitController` / `CalculateCostController` / `ProfitCfgController`。

---

## 8. 前端结构（`wimoor-ui`）

```
src/
├── api/          # 按域分：amazon / erp / finance / sys / quote / temu
├── router/       # index.js + modules/（静态路由）；业务菜单由 /admin/api/v1/menus/route 动态下发
├── layout/       # 布局（侧边栏/标签页/主题）
├── store/        # Pinia/Vuex
├── utils/request.js  # axios 封装：注入 jsessionid、统一错误处理
├── views/
│   ├── amazon/   # address advertisement inbound inventory listing order payment profit
│   │             # report sales service storeAuth transparency temu
│   ├── erp/      # baseinfo purchase ship shipv2 thirdparty warehouse components
│   ├── finance/  # subjects vouchers ledger periods entries report currency config ...
│   ├── sys/      # 用户/角色/菜单/字典
│   └── dashboard/
└── vite.config.js  # 端口 8084，代理 /api /admin/api /erp/api /amazon/api ... → 8099
```

**前端与后端的对应关系**：菜单表 `t_sys_menu.path` 里存的就是前端路由（如 `/amazon/inventory/fba`），`component` 指向 `views` 下的文件。

---

## 9. 定时任务清单（`t_sys_quartz_task`，节选 30/64）

| 分组 | 任务 | 频率 | 调用地址 |
|---|---|---|---|
| 亚马逊授权 | 站点获取 | 每天 19:43 | `/amazon/api/v1/amazonSellerMarket/refreshMarket` |
| 亚马逊权限 | 授权迁移 | 每 5 分钟 | `/amazon/api/v1/amzauthority/getRefreshToken` |
| 亚马逊商品 | 更新商品对象 | 19-23 点每 10 分钟 | `/amazon/api/v1/report/product/amzProductRefresh/refresh` |
| 亚马逊商品 | 价格 | 每 3 分钟 | `.../amzProductRefresh/refreshPrice` |
| 亚马逊商品 | 更新关系 | 每 30 秒 | `.../amzProductRefresh/refreshCatalog` |
| 亚马逊订单 | 亚马逊订单详情跟踪 | 每 20 秒 | `/amazon/api/v0/orders/refreshOrdersItem` |
| 亚马逊订单 | 亚马逊订单跟踪 | 每 6 分钟 | `/amazon/api/v0/orders/refreshOrder` |
| 亚马逊报表 | 订单购买 / 订单更新 | 每天 5-7 点 / 2-3 点 | `.../report/requestReport/GET_FLAT_FILE_ALL_ORDERS_DATA_BY_ORDER_DATE_GENERAL` |
| 亚马逊报表 | 库存 | 4/6/8/10/13 点 | `.../requestReport/GET_FBA_MYI_UNSUPPRESSED_INVENTORY_DATA` |
| 亚马逊报表 | 账期 | 每天 20:55 | `.../requestReport/GET_V2_SETTLEMENT_REPORT_DATA_FLAT_FILE_V2` |
| 亚马逊报表 | 处理报表 | 每 10 分钟 | `/amazon/api/v1/report/processReport` |
| 亚马逊报表 | 更新处理 | 每 5 分钟（2 分起） | `/amazon/api/v1/report/refreshReport` |
| 亚马逊FBA | 发货跟踪 | 每天 19:55 | `/amazon/api/v1/shipForm/refreshShipment` |
| 亚马逊Feed | 提交处理 | 每 5 分钟 | `/amazon/api/v0/feed/process` |
| 亚马逊广告 | 报表申请/读取 | 多轮（日/夜/2h） | `/amazonadv/api/v1/advschedule/*` |
| 亚马逊财务 | 账期未出账 / 账期详情 | 每 6 小时 / 每 3 小时 | `/amazon/api/v1/amzFinAccount/refreshAmzFin*` |
| 亚马逊汇总 | 订单汇总 | 每 30 分钟 | `/amazon/api/v1/report/summaryOrderReport` |
| 进销存 | 周转报告 | 每周日 15:15 | `/erp/api/v1/inventory/report/monthsummary` |
| 阿里巴巴 | 阿里订单跟踪 | 每天 23:55 | `/erp/api/v1/purchase_form/refreshAlibabaOrder` |

> 完整 64 条：`SELECT name,fgroup,cron,path FROM db_admin.t_sys_quartz_task;`

---

## 10. AI 工作守则（改这个项目时的检查清单）

### 10.1 定位需求的捷径

| 需求关键词 | 先看这里 |
|---|---|
| 登录/权限/菜单/角色 | `wimoor-admin/.../auth/`、`admin/controller/`、`t_sys_*` |
| 亚马逊授权失败 / token | `amazon/auth/service/impl/AmazonAuthorityServiceImpl`、`ApiBuildService`、`t_amazon_auth` |
| 某个亚马逊数据没同步 | `t_sys_quartz_task` 找任务 → `report/service/impl/Report*` → `t_amz_report_request_record` |
| 报表字段解析错误 | 对应的 `ReportXxxServiceImpl.treatResponse()`，按 `\t` 下标取列 |
| 广告数据 | `wimoor-amazon-adv`、`db_amazon_adv`、`t_amz_adv_auth` |
| 采购/库存/发货 | `wimoor-erp` 对应包、`db_erp` |
| 利润算错 | `amazon/profit/`、`t_amz_*fee*`、`t_amz_region` 费率 |
| 前端菜单不显示 | `t_sys_menu` + `t_sys_role_menu` + `/admin/api/v1/menus/route` |
| 报"无权访问" | 网关 `SecurityGlobalFilter` + redis `system:perm_roles_rule:url:` |

### 10.2 常见坑

1. **JDK**：源码要 9+；JDK17 编译需 `-Dlombok.version=1.18.30`。
2. **私有 jar**：`erp-boot` 依赖 `com.biz:biz:1.0` 与 `alibaba.message:0.9.0`，jar 在 `erp-boot/src/main/resources/lib/`，但 `maven-install-plugin` 绑定在 package 阶段晚于依赖解析，**必须先 `mvn install:install-file` 手动装入**。
3. **`wimoor-quote/quote-boot`** 依赖 `sxjd:sxjd:1.3.9`，jar 在仓库中缺失，默认无法构建；不影响核心流程。
4. **Nacos 配置是唯一配置源**：本地只有 `bootstrap-dev.yml`（端口/appname/nacos 地址）。改数据库、密钥都要改 Nacos，不是改代码。
5. **配置 dataId 兼容性问题**：admin/adv 用 `file-extension: Properties`，实际读 `wimoor-admin.Properties`；其他服务读 `wimoor-xxx.yaml`。发布配置时两种都要发。
6. **`password` 加密**：`SimpleHash("md5", pwd, bytes(account + salt), 2)`，与常见 md5(pwd+salt) 不同，别自己估算，直接用 Shiro 算。
7. **跨库只能读**：见 §4.4，写操作必须走本服务自己的库。
8. **`context-path` 已在服务内**：Controller 里不要再写 `/amazon` 前缀，否则 404。
9. **报表处理器是幂等的**：`treatResponse` 里通常先 `delete` 当日数据再插入，改造时保留这个模式，否则会重复。
10. **金额/数量字段是字符串**：亚马逊 TSV 里大量字段为 `varchar`，入库前不做强转，计算时注意 `BigDecimal`。

### 10.3 启动命令速查

```bash
# 1) 构建（JDK17）
export JAVA_HOME=/path/to/jdk17
mvn -B clean install -DskipTests -Dlombok.version=1.18.30 -Djava.version=11

# 2) 基础设施
run/nacos/bin/startup.cmd -m standalone          # 8848
# seata 可选（seata.enabled=false 时不需要）

# 3) 微服务（每个一个进程）
export NACOS_SERVER_ADDR=127.0.0.1:8848 NACOS_NAMESPACE=public NACOS_IP=127.0.0.1
java -jar wimoor-admin/admin-boot/target/admin-boot.jar
java -jar wimoor-gateway/target/wimoor-gateway.jar
java -jar wimoor-amazon/amazon-boot/target/amazon-boot.jar
java -jar wimoor-erp/erp-boot/target/erp-boot.jar
java -jar wimoor-amazon-adv/amazon-adv-boot/target/amazon-adv-boot.jar
java -jar wimoor-finance/target/wimoor-finance.jar
java -jar wimoor-data/target/wimoor-data.jar
java -jar wimoor-gen/target/wimoor-gen.jar

# 4) 前端
cd wimoor-ui && npm install && npm run dev      # http://localhost:8084
```

---

## 11. 术语表

| 术语 | 含义 |
|---|---|
| MSKU / msku | 卖家自定义 SKU，同时关联亚马逊 Seller SKU 与本地物料 |
| ASIN | 亚马逊商品唯一编码（一个 ASIN 对应多个站点 Listing） |
| FNSKU | FBA 标签上的条码，FBA 库存按它归集 |
| FBA / FBM | 亚马逊代发货 / 卖家自发货 |
| Listing | 某个站点上的一条商品记录（`t_product_info`） |
| Marketplace | 站点（US/UK/DE/JP…），`marketplaceId` 是主键 |
| Region | 大区 NA/EU/FE，决定 SP-API 域名 |
| LWA | Login with Amazon，OAuth2 换 token |
| RDT | Restricted Data Token，访问买家 PII 必须 |
| Feed | 向亚马逊提交数据（改价/改库存/建入库计划） |
| Settlement | 账期结算报表，财务对账的源头 |
| Shop / Group | 店铺（一个 seller 一个店铺）/ 店铺组（多店铺归组，用于汇总与权限） |
| 补货规划 | 结合销量预测与库存、在途，算出该采购/该发货多少 |
