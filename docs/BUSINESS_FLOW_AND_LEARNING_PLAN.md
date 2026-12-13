# Wimoor ERP 业务流程全景 & 学习计划

> 面向"要从零吃透这套系统"的开发者。
> 重点：**跨境电商业务本身** + **亚马逊 SP-API 对接**。
> 配套文档：`AI_PROJECT_GUIDE.md`（架构与代码地图）

---

# 第一部分：整体业务流程

## 1. 一句话理解 Wimoor

> 把亚马逊后台"散落在几十个报表里的真相"，变成一套**可预测、可采购、可发货、可核算**的内部 ERP。

跨境电商卖家的真实痛点不是"看不到数据"，而是：

| 痛点 | Wimoor 的解法 |
|---|---|
| 卖得好不好？明天该补多少货？ | 销量预测 + 库存/在途/安全库存 → **补货规划** |
| 采购了多少、到货没、花了多少钱？ | 采购单 → 审批 → 入库 → 应付 |
| FBA 仓里到底有多少、账实相符吗？ | 库存报表 + 库存流水 + 库龄 |
| 这个 SKU 到底赚不赚钱？ | 收入 − 佣金 − FBA费 − 仓储 − 广告 − 采购 − 头程 = **单品利润** |
| 广告花了钱有没有效果？ | 广告报表 + 广告活动管理 |

## 2. 角色与职责

| 角色 | 在系统里做什么 | 对应 usertype / 权限 |
|---|---|---|
| 老板 / 运营总监 | 看板、利润、店铺绩效 | `admin` |
| 店铺运营 | 授权店铺、看 Listing、定价、广告 | `manager` |
| 采购 | 补货规划 → 采购单 → 跟单 → 入库 | `user` + `erp:purchase:*` |
| 仓管 | 收货、上架、盘点、调拨、发货 | `user` + `erp:wh:*` `erp:inventory:*` |
| 财务 | 账期对账、费用分摊、凭证、结账 | `user` + `finance:*` |

权限模型：`用户 → 角色 → 菜单/按钮权限（t_sys_permission）`，且受 `t_manager_limit`（数据权限：能看哪些店铺/店铺组）约束。

## 3. 业务全景图（单据流）

```
        ┌──────────────── 外部事实（亚马逊） ────────────────┐
        │  Listing / 订单 / FBA库存 / 广告 / 结算报表          │
        └───────────────┬──────────────────────────────────┘
                        │ 报表管道（定时抓取）
                        ▼
  ┌──────────┐    ┌──────────────┐    ┌───────────────┐
  │ 店铺授权  │ →  │ 商品(ASIN)   │ →  │ 销量/流量分析  │
  │t_amazon_auth│  │t_product_info│    │页面浏览/销售额 │
  └──────────┘    └──────┬───────┘    └───────┬───────┘
                         │ SKU 对齐            │
                         ▼                     ▼
                  ┌──────────────┐     ┌──────────────┐
                  │ 本地物料(SKU) │ ←── │ 补货/销售计划  │
                  │t_erp_material │     │sales_plan    │
                  └──────┬───────┘     └──────┬───────┘
                         │                    │ 决定买多少
                         │                    ▼
                         │             ┌──────────────┐
                         │             │   采购单      │
                         │             │purchase_form │
                         │             └──────┬───────┘
                         │                    │ 审批/下单(1688)/到货
                         │                    ▼
                         │             ┌──────────────┐
                         └────────────→│ 入库单→库存   │
                                       │inventory     │
                                       └──────┬───────┘
                                              │ 决定发多少
                                              ▼
                                       ┌──────────────┐
                                       │ FBA 发货计划  │
                                       │ ship_v2      │
                                       └──────┬───────┘
                                              │ Feed 建入库计划/打箱标/物流
                                              ▼
                                    亚马逊 FBA 仓（外部）
                                              │ 销售出库
                                              ▼
                                       ┌──────────────┐
                                       │ 订单 + 结算   │
                                       │order/settle  │
                                       └──────┬───────┘
                                              ▼
                                       ┌──────────────┐
                                       │ 利润 → 财务   │
                                       │profit/finance│
                                       └──────────────┘
```

---

## 4. 五条主业务流（逐条拆解）

### 流程 A：店铺接入（一切的起点）

```
1. 在亚马逊卖家中心创建 SP-API 应用（拿到 clientId / clientSecret / appId）
2. 在 Wimoor「店铺管理」点击授权
3. 跳转亚马逊授权页 → 用户同意 → 回调 /authresult?spapi_oauth_code=xxx&state=xxx
4. 后端 POST https://api.amazon.com/auth/o2/token 换 refresh_token
5. 落库 t_amazon_auth（sellerid / region / groupid / shop_id / refresh_token / aws_region）
6. 同步该 seller 的可售站点 → t_amazon_seller_market
7. 建店铺组 t_amazon_group（用于多店铺汇总 & 权限）
```

**验收标准**：`t_amazon_auth` 有记录、`status` 正常；定时任务「站点获取」能刷新站点；后续报表任务开始产出数据。

**坑**：`region` 决定 endpoint；欧洲站要按 marketplace 分（EU 大区共用 `eu-west-1`）；`needproxy` 为 true 时走 `proxy_ip:proxy_port`。

---

### 流程 B：商品建档与 Listing 对齐

```
亚马逊侧（自动）                          本地侧（人工+半自动）
─────────────────────────────────────────────────────────────
「全部商品报表」抓取
  GET_MERCHANT_LISTINGS_ALL_DATA
        │
        ▼
 t_product_info（asin, sku, marketplaceid, fnsku, price, image, parentAsin）
        │
        │  ← SKU 匹配（sku = ifnull(op.msku, t.sku) and shopid 相同）
        ▼
                                  「商品管理」新建物料
                                   t_erp_material：
                                     sku / name / upc / 品牌 / 分类
                                     尺寸重量（头程与FBA费的基础）
                                     采购价 price / 供应商 / MOQ / 交期
                                     箱规 boxnum / 报关信息
                                     是否组装 issfg / BOM
```

**为什么必须对齐**：亚马逊只给你"卖了多少"，不给你"成本多少"。只有 SKU 对上，才能：
- 算单品毛利
- 做补货（本地库存 + FBA 库存 + 在途）
- 算头程运费分摊

**对齐失败的典型症状**：利润报表里该 SKU 成本为 0；补货规划里"本地库存"为 0。
排查 SQL：
```sql
SELECT p.asin, p.sku, p.marketplaceid, m.id AS material_id
FROM db_amazon.t_product_info p
LEFT JOIN db_erp.t_erp_material m
  ON m.sku = p.sku AND m.shopid = p.amazonAuthId AND m.isDelete = 0
WHERE p.amazonAuthId = ? AND m.id IS NULL;
```

---

### 流程 C：补货 → 采购 → 入库

```
① 补货规划
   输入：近 N 天销量、FBA 可售、FBA 在途、本地库存、安全库存、交期、MOQ
   输出：建议采购量 = 目标库存 - (现有 + 在途)
   表：t_amz_product_sales_plan / t_amz_product_sales_plan_ship_item

② 采购单
   t_erp_purchase_form（单头：number/warehouseid/purchaser/batch）
   t_erp_purchase_form_entry（明细：materialid/amount/itemprice/auditstatus/inwhstatus）
   状态机：草稿 → 待审批 → 已审批 → 部分入库 → 已入库 → 已结清
   可对接 1688 下单：t_erp_purchase_alibaba_order_*（订单、收货人、商品行、结算）

③ 收货入库
   入库单 → t_erp_inventory_record（记录 invqty/fulfillable 的前后值）
          → t_erp_inventory（仓库×物料 的当前数量）
          → 更新 purchase_form_entry.inwhstatus / totalin
```

**设计要点**：`t_erp_inventory_record` 是**流水表**（append-only），`t_erp_inventory` 是**快照表**。任何库存变动都必须先写流水，再更新快照，这样才能对账。

---

### 流程 D：FBA 发货（最容易出错的环节）

```
① 发货计划：选仓库、选 SKU、填数量、选物流渠道
   t_erp_ship_v2_inboundshipment（计划头）
   t_erp_ship_v2_inboundshipment_box / _boxitem（装箱：每箱装什么、多少）
   t_erp_ship_v2_inboundshipment_custom(s)（报关资料/Xml）

② 提交亚马逊：FbaInboundApi
   createInboundPlan → 亚马逊返回可发仓库(FC)与分仓方案
   → 确认装箱/箱规 → 生成 FNSKU 标签 + 箱标 → 打印

③ 物流：填运单号、渠道、预计到港
   定时任务「发货跟踪」每天拉取货件状态（SHIPPED / RECEIVING / CLOSED）

④ 到仓：亚马逊收货 → 「库存报表」更新 FBA 可售
   差异：发货数量 vs 实际接收 → 需要"货件差异"核对（t_erp_ship_inboundshipment_record）
```

**坑**：
- 亚马逊入库计划有**有效期**，超时未发货会失效；
- 分仓（placement）会改变箱数与目的仓；
- 报关资料（customs）缺失会导致货件被拒；
- v1（`t_erp_ship_inboundshipment`，旧 MWS 时代）与 v2（`t_erp_ship_v2_*`，SP-API 时代）并存，**新功能只改 v2**。

---

### 流程 E：订单 → 结算 → 利润 → 财务

```
① 订单抓取（两路）
   A. 报表：GET_FLAT_FILE_ALL_ORDERS_DATA_BY_ORDER_DATE_GENERAL（按购买日，每天 5-7 点）
            GET_FLAT_FILE_ALL_ORDERS_DATA_BY_LAST_UPDATE_GENERAL（按更新日，每天 2-3 点）
   B. API：OrdersV0Api（定时任务每 6 分钟 refreshOrder / 每 20 秒 refreshOrdersItem）
        → t_amz_order_main（单头）、t_amz_order_item（明细）、t_amz_order_buyer_ship_address（收件人，需 RDT）

② 库存扣减
   FBA 订单：不扣本地库存，靠 FBA 库存报表反映
   FBM 订单：需要本地出库

③ 结算（钱怎么进来的）
   GET_V2_SETTLEMENT_REPORT_DATA_FLAT_FILE_V2 → t_amz_settlement_report
   GET_DATE_RANGE_FINANCIAL_TRANSACTION_DATA → t_amz_transaction_report
   逐笔交易类型：Principal / Commission / FBAFees / ShippingHB / Refund / Adjustment ...
   账期未出账：t_amz_settlement_acc_report（实时预估）

④ 利润（单品级）
   收入        = item_price + shipping_price + gift_wrap − promotion_discount
   平台费      = Commission（佣金，按类目费率）
   FBA 费      = 配送费 + 拣货 + 包装 + 入库配置费 + 低库存费
   仓储费      = 月度仓储 + 长期仓储
   广告费      = 广告花费按 ASIN 分摊
   采购成本    = 采购价（可加权平均 price_wavg）
   头程        = 运费按体积/重量分摊
   其他        = 汇率损失、VAT、EPR、销毁费

⑤ 财务
   db_finance：会计科目 → 凭证（voucher）→ 总账（ledger）→ 期间结账（periods）
```

---

## 5. 亚马逊对接的 6 条链路（核心技术地图）

| # | 链路 | 方向 | API | 触发方式 | 落表 |
|---|---|---|---|---|---|
| 1 | **LWA 授权** | 出 | `POST /auth/o2/token` | 用户授权 / token 过期 | `t_amazon_auth` |
| 2 | **报表抓取** | 入 | Reports API（申请→轮询→取文档→下载） | 定时任务（37 种） | `t_amz_report_request_record` → 各业务表 |
| 3 | **订单实时** | 入 | OrdersV0 / Finances | 定时任务（分钟级） | `t_amz_order_*` |
| 4 | **Feed 写入** | 出 | Feeds API（上传文档→createFeed→轮询结果） | 用户操作 / 定时「提交处理」 | `t_amz_submit_feed_queue` |
| 5 | **FBA 入仓** | 双向 | FbaInbound(2024-03-20) / FbaInboundV0 | 用户建计划 | `t_erp_ship_v2_*` |
| 6 | **通知订阅** | 入 | Notifications + SQS | 订阅后推送 | `t_amz_notifications*` |

### 5.1 报表管道的工程细节（最值得学的一段）

```
HandlerReportServiceImpl
  ├─ requestReport(type)            申请：按 auth × marketplace 循环，EU 只申请一次
  │    先查 lastUpdateRequestByType，5 小时内不重复申请（防限流）
  ├─ listReportList(...)            轮询状态（分页 nextToken）
  ├─ getReportDocument(...)         换 documentId → url
  ├─ downloadReport(...)            下载 GZIP → BufferedReader
  └─ treatReportFile(type, br)      分发到 reportXxxService.treatResponse()

ReportServiceImpl（抽象基类，47 个实现）
  ├─ myReportType()                 返回该报表的类型码
  ├─ requestReport()                构造 CreateReportSpecification
  └─ treatResponse()                ★ 逐行 split("\t")，按列下标取值
```

**每个报表实现的固定套路**（读 `ReportAmzReservedInventoryServiceImpl` 就懂全部）：
1. 第一行是表头，从第二行开始（或第 2 行）处理；
2. 处理前先 `delete` 该 auth+marketplace 的旧数据（幂等）；
3. 按 `\t` split，用 `int i` 游标依次取列（**列顺序不能错，亚马逊偶尔加列**）；
4. 组装实体 → `insert`。

> ⚠️ 亚马逊报表字段会随平台升级变化。若某报表解析错位，**第一件事是对比"当前 TSV 表头"和代码里的取值顺序**。

### 5.2 限流与稳定性设计

| 机制 | 实现 |
|---|---|
| 报表申请频率控制 | `lastUpdateRequestByType()` 5 小时窗口 |
| API 限流 | `AmzAuthApiTimelimit` / `t_amz_auth_api_timelimit` 记录每个 auth×api 的配额 |
| token 缓存 | `LWAAccessTokenCacheImpl`（内存缓存 access_token） |
| 分批/分页 | `nextToken`、按 marketplace 拆请求 |
| 幂等 | 先删后插、按自然主键 upsert |
| 失败重试 | 报表记录状态机 + 定时「更新处理」重扫 |

---

## 6. 数据一致性设计（架构视角）

```
单实例多库 + 跨库只读 + 报表幂等 + 流水与快照分离
        │
        ├─ 为什么不分库？——作者明确说明：老系统还在跑，暂未切分（readme）
        ├─ 怎么跨库？——MyBatis 拦截器把裸表名替换成 db_x.t_y（只读）
        ├─ 事务？——Seata 默认关闭（seata.enabled=false），当前单库事务即可
        └─ 数据迟到？——亚马逊报表有 24-72h 延迟，结算报表更晚，UI 需要容忍"未出账"
```

**理解这一点，就能理解为什么"订单已经卖了，库存还没减"是正常现象**：两条链路（Orders API 实时 vs 库存报表半日）节奏不同，系统靠"报表时间戳"而非实时一致性工作。

---

# 第二部分：学习计划

## 学习原则

1. **先跑通，再读代码**：能启动 + 能登录 + 能看菜单，比读 100 个类更有用。
2. **按"一条数据的一生"学，而不是按模块学**：跟着一个 SKU 走完全流程。
3. **亚马逊部分只学两类**：入（Report）和出（Feed）。其余都是变体。
4. **每学一个概念，必须能在数据库里找到对应的表和行**。

## 阶段总览（4 周 / 约 60 小时）

| 阶段 | 主题 | 时长 | 产出 |
|---|---|---|---|
| 第 1 周 | 跑起来 + 骨架认知 | 12h | 能独立启动、登录、看懂菜单与日志 |
| 第 2 周 | 业务主干（商品→采购→库存→发货） | 16h | 手工造出一个 SKU 走完全流程 |
| 第 3 周 | **亚马逊对接（重点）** | 20h | 能说清 6 条链路、能新增一种报表 |
| 第 4 周 | 订单/结算/利润/财务 + 改造实战 | 12h | 能定位并修复一个真实数据问题 |

---

## 第 1 周：跑起来 + 骨架（12h）

| Day | 任务 | 验证方式 |
|---|---|---|
| D1 (2h) | 读 `README.md`、`docs/AI_PROJECT_GUIDE.md`；画出 8 个模块与端口表 | 能默写端口/context-path/对应库 |
| D2 (2h) | 启动基础设施（MySQL/Redis/Nacos），导入 8 个库 + Nacos 配置 | `nacos` 控制台能看到 8 个服务 |
| D3 (2h) | 启动 5 个核心服务；用 curl 登录、拉菜单 | 拿到 `session`，`/admin/api/v1/menus/route` 返回 200 |
| D4 (2h) | 启动前端，点遍左侧菜单，记录每个菜单对应的 URL 和表 | 列出一张"菜单 → 接口 → 表"对照表 |
| D5 (2h) | 读 `SecurityGlobalFilter` + `LoginController` + `PasswordHelper` | 能讲清 jsessionid → redis → X-USERINFO 全过程 |
| D6 (2h) | 读 `ReplaceTableInterceptor`，找一个跨库 SQL 验证 | 能解释为什么跨库只能读 |
| D7 (2h) | 读 `t_sys_quartz_task` 64 条任务，按分组归类 | 能说出"亚马逊数据是靠哪些定时任务进来的" |

**第 1 周必须搞懂的 5 个问题**
1. 登录后 session 存哪里？网关怎么校验？（Redis + `LOGIN_TOKEN_KEY`）
2. 服务之间怎么调用？（Feign + Nacos + `X-USERINFO`）
3. 一个服务能访问几个库？（1 个主库 + 跨库只读）
4. 定时任务在哪定义、怎么执行？（`t_sys_quartz_task.path` → HTTP GET）
5. 前端菜单从哪来？（`t_sys_menu` → `/menus/route` → 动态路由）

---

## 第 2 周：业务主干（16h）

| Day | 任务 | 关键表 / 代码 |
|---|---|---|
| D1 (2h) | 店铺与授权概念：shop / group / auth / marketplace 的关系 | `t_shop` `t_amazon_group` `t_amazon_auth` `t_marketplace` |
| D2 (3h) | 手工建一个物料（SKU），理解每个字段的业务含义（尺寸/箱规/MOQ/交期/采购价） | `t_erp_material`、`MaterialController.saveData` |
| D3 (2h) | 理解 SKU ↔ ASIN 关联规则（含 `t_product_in_opt.msku` 覆盖） | `ProductInfoMapper.xml` 的 join |
| D4 (3h) | 走完采购：建采购单 → 审批 → 入库，观察三张表变化 | `t_erp_purchase_form(_entry)`、`t_erp_inventory(_record)` |
| D5 (3h) | 走完 FBA 发货：建计划 → 装箱 → 报关 → 提交，观察 v2 表族 | `t_erp_ship_v2_inboundshipment*`、`ShipFormController(/api/v2/shipForm)` |
| D6 (2h) | 库存体系：流水 vs 快照、日/月汇总、库龄、周转 | `t_erp_inventory*`、`t_amz_rpt_inventory_*` |
| D7 (1h) | 复盘：画出"一个 SKU 的 20 个关键字段在不同表里怎么流转" | 一张图 |

**第 2 周必须搞懂的 5 个问题**
1. 为什么本地物料和亚马逊 Listing 是两张表？（内部主数据 vs 外部事实）
2. 采购单的 `auditstatus` / `inwhstatus` 状态机怎么流转？
3. 入库为什么要同时写 `record` 和 `inventory`？
4. FBA 发货 v1 和 v2 的区别是什么？为什么新版用 SP-API 入库计划？
5. "补货规划"的输入有哪些？输出怎么决定采购量？

---

## 第 3 周：亚马逊对接（重点，20h）

### 3.1 学习顺序（严格按此顺序，不要跳）

```
D1  授权模型（LWA/OAuth2/RDT）          ← 不懂这个，后面全看不懂
D2  SDK 结构（api/model/client/documents/SellingPartnerAPIAA）
D3  Region/Endpoint/Marketplace 三者关系
D4-D5  报表管道（申请→轮询→下载→解析）★核心
D6  订单双通道（报表 vs Orders API）
D7  Feed 反向写入
D8  FBA 入仓（Inbound 2024-03-20）
D9  广告域（独立授权 + 独立报表）
D10 通知订阅 + 限流 + 幂等
```

### 3.2 每日任务与验证

| Day | 任务 | 动手验证 |
|---|---|---|
| D1 | 读 `ApiBuildService`（`endpoint`/`getEndPoint`/`getRegion`）、`AmazonAuthorityServiceImpl.getRefreshTokenByCode`、`SellingPartnerAPIAA/*` | 画出"授权码 → refresh_token → access_token → 调用"的时序图；说清为什么 PII 要 RDT |
| D2 | 浏览 `com.amazon.spapi.api` 的 30 个 API 类，找出本项目实际用到的 | 列出"用了哪些 API、在哪个 Service 里调用" |
| D3 | 读 `t_marketplace` 全表 + `ApiBuildService.getRegion()` | 给定 marketplaceId，能说出用哪个 endpoint、什么币种、什么语言 |
| D4 | 读 `HandlerReportServiceImpl` 的 `requestReport` / `refreshReport` / `processReport` | 能讲清一个报表从申请到入库的完整状态流转 |
| D5 | 精读 `ReportAmzReservedInventoryServiceImpl`（110 行，最典型的实现） | **新增一个报表类型**：新建 Impl + 在 `t_amz_report_request_type` 注册 + 建表（见下方练习） |
| D6 | 对比 `ReportAmzOrderByOrderDateServiceImpl` 与 `OrdersController.refreshOrder` | 说出两条链路的差异、谁先谁后、冲突时以谁为准 |
| D7 | 读 `feed` 包 + `FeedFileInboundFBAXML` | 说清 XML 模板 → 上传 → createFeed → 轮询结果的闭环 |
| D8 | 读 `inboundV2` 包（`ShipInboundPlan*`），对照 `t_erp_ship_v2_*` | 画出"建计划→分仓→装箱→贴标→发货"对应哪些表和 API |
| D9 | 读 `wimoor-amazon-adv` 的 `advschedule` 定时任务与 `t_amz_adv_auth` | 说清广告为什么是独立授权、独立 profileId |
| D10 | 读 `notifications` 包 + `AmzAuthApiTimelimit` + 报表的 5 小时窗口 | 列出 3 种防限流/防重复的机制 |

### 3.3 第 3 周的核心练习（做完等于掌握 70%）

**练习 1：手写一个报表处理器（推荐报表类型：`GET_FBA_FULFILLMENT_INVENTORY_RECEIPTS_DATA`）**

```
1. 建表：db_amazon.t_amz_rpt_inventory_receipts（按 TSV 列设计）
2. 建实体 + Mapper
3. 新建 ReportAmzInventoryReceiptsServiceImpl extends ReportServiceImpl
     - myReportType() 返回 "GET_FBA_FULFILLMENT_INVENTORY_RECEIPTS_DATA"
     - treatResponse(br)：先 delete，再逐行 insert
4. 在 t_amz_report_request_type 插一行（bean = reportAmzInventoryReceiptsService）
5. 在 t_sys_quartz_task 插任务：
   name=库存收货, cron=0 30 6 * * ?, path=http://wimoor-amazon/amazon/api/v1/report/requestReport/GET_FBA_FULFILLMENT_INVENTORY_RECEIPTS_DATA
6. 重启 amazon 服务，手动调 /amazon/api/v1/report/requestReport/... 验证
```
👉 这一步做完，你就掌握了 Wimoor 80% 的亚马逊数据接入方式。

**练习 2：读懂一次真实的限流报错**

在 `t_amz_auth_api_timelimit` 里找一个接近上限的记录，追踪代码里是怎么在申请前检查的，然后解释"为什么订单报表每天只申请 1-2 次，而库存报表一天申请 5 次"。

**练习 3：画出"订单金额"从亚马逊到利润报表的字段映射**

`item_price`（TSV）→ `t_amz_order_item.item_price` → 利润计算 SQL → 前端列。中间经过哪些转换（币种、汇率、分摊）？

---

## 第 4 周：订单/结算/利润/财务 + 实战（12h）

| Day | 任务 | 关键点 |
|---|---|---|
| D1 (2h) | 订单主从表 + 归档机制 | `t_amz_order_main(_archive)`、`removeOrdersDataArchive` 为何要归档 |
| D2 (2h) | 结算报表字段含义 | `t_amz_settlement_report` 的交易类型（Principal/Commission/FBAFees/Refund…） |
| D3 (3h) | 利润计算全链路 | `profit` 包、`t_amz_*fee*` 配置表、汇率 `ExchangeRate` |
| D4 (2h) | 财务侧 | `db_finance` 科目/凭证/总账/期间结账 |
| D5 (3h) | **实战：查一个"利润异常"** | 按"收入→费用→成本→分摊"逐项核对 SQL |
| D6-D7 | 复盘 + 输出自己的业务手册 | 画一张全链路图，标注每个环节的表与接口 |

---

## 附：学习资源与自测题

### 官方资料
- Wimoor 文档：https://wiki.wimoor.com
- 亚马逊 SP-API 文档：https://developer-docs.amazon.com/sp-api/
- 报表类型字典：SP-API `ReportType` 枚举 + 本项目 `t_amz_report_request_type`

### 自测题（能答上 12 题就算入门）

1. `jsessionid` 在哪个组件生成、存哪里、谁校验？
2. 为什么 `wimoor-erp` 能 join `db_amazon` 的表，却不能 update 它？
3. `t_erp_material` 和 `t_product_info` 靠哪几个字段关联？为什么要 `ifnull(op.msku, t.sku)`？
4. 报表从申请到入库分几步？每步调哪个 API？
5. 为什么账期报表要 5 小时才允许再申请一次？
6. `us-east-1` / `eu-west-1` / `us-west-2` 分别对应哪个业务大区和域名？
7. Feed 和 Report 的方向区别是什么？
8. FBA 发货为什么要分"计划/装箱/报关"三层表？
9. 库存流水表和库存快照表各解决什么问题？
10. 一个 SKU 卖 100 单，利润为负，你会按什么顺序排查？
11. `t_amz_region` 和 `t_marketplace` 有什么区别？（提示：广告 vs SP-API）
12. 新增一个亚马逊报表类型，需要改哪 4 个地方？
13. 为什么 Seata 默认关闭？什么情况下必须打开？
14. 前端菜单新增一个页面，要改哪几张表 + 哪个目录？

### 名词速记
`MSKU`=本地SKU · `ASIN`=亚马逊商品码 · `FNSKU`=FBA条码 · `Listing`=站点商品记录 · `Marketplace`=站点 · `Region`=大区(NA/EU/FE) · `LWA`=亚马逊OAuth · `RDT`=受限数据令牌 · `Feed`=向亚马逊写 · `Report`=从亚马逊读 · `Settlement`=账期结算 · `SIPP`=SIPP 包装费 · `EPR`=欧盟生产者责任
