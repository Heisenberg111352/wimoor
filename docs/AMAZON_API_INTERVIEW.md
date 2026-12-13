# 亚马逊 SP-API 对接：面试技术文档

> 适用场景：面试中回答「你做过哪些第三方 API 对接」「跨境电商 ERP 的技术难点」。
> 本文所有实现细节均来自本项目真实代码（`wimoor-amazon` / `wimoor-amazon-adv`），标注了可查证的类路径，避免背概念。

---

## 一、先用一句话讲清楚

> 「我做的是一个亚马逊卖家 ERP 的亚马逊侧对接层：**一个店铺授权进来，用一套报表异步管道把订单、库存、结算、流量、广告等 36 类数据拉回来清洗入库，再用 Feed 和通知订阅把改价、改库存、发货这些操作反向写回亚马逊**。难点不在调通接口，而在**配额治理、异步状态机、幂等、以及亚马逊数据的不稳定格式**。」

这句话的作用：先给面试官一个整体坐标，后面所有细节都往这个框架里挂。

---

## 二、技术全景

```
                          ┌──────────────────────────────────────────┐
   卖家点击授权           │            wimoor-amazon (8102)          │
   ──────────────►       │                                          │
   spapi_oauth_code      │  auth/      授权、LWA、RDT、限流          │
        │                │  report/    报表管道（42 个处理器）        │
        ▼                │  orders/    订单实时补全（RDT）            │
   OAuth2 换 refresh     │  feed/      反向写入（改价/库存/入库）     │
   token 落库            │  notifications/ SQS 事件订阅              │
        │                │  product/   商品、Listing、定价、利润      │
        ▼                └──────────────┬───────────────────────────┘
   后续所有请求                     ▲    │ 报表数据
   refresh_token ──► access_token  │    ▼
        (内存缓存 1h)               │   db_amazon (MySQL)
                                    │    ▲
   定时调度 (db_admin.            │    │
   t_sys_quartz_task 64 条)  ──────┘    │
   admin 服务用 HTTP 回调                 │
   各服务的 /report/... 接口              │
                                          │
                          wimoor-amazon-adv (8103) 广告域
                          独立的 Advertising API + 同一套报表管道
```

三条数据通路，面试时可以主动画出来：

| 通路 | 方向 | 实现 | 典型场景 |
|---|---|---|---|
| 报表管道 | 拉 | Reports API 异步申请 → 轮询 → 下载 TSV → 解析入库 | 订单、库存、结算、流量、库龄 |
| 实时 API | 拉 | Orders / Catalog / Pricing / Fees / Tokens | 订单详情补全、定价、商品信息 |
| Feed + 通知 | 推/写 | Feeds API 提交 → 轮询状态；SQS 接收 ORDER_CHANGE | 改价、改库存、FBA 入库、订单变更 |

---

## 三、认证与授权（最容易被追问的部分）

### 3.1 先纠正一个常见误解

**SP-API 不用 AWS SigV4 签名。** 它用的是 LWA（Login with Amazon）的 OAuth2 access_token，放在 `x-amz-access-token` 请求头里。
SigV4 只在极少数 AWS 资源（如 SQS）场景出现。面试里如果对方问「你们怎么做签名」，答「SP-API 不需要签名，是 token 制，我们做的是 token 生命周期管理」——这本身就是个加分点。

### 3.2 授权链路

```
卖家在 Seller Central 点授权
  → 回调 redirecturl，带 spapi_oauth_code + selling_partner_id
  → POST https://api.amazon.com/auth/o2/token
     grant_type=authorization_code & code & redirect_uri & client_id & client_secret
  → 拿 refresh_token 落库（t_amazon_auth：refresh_token / refresh_token_time / sellerid / region / groupid）
  → 后续每次调用：refresh_token 换 access_token（有效期 1h）
```

代码：`AmazonAuthorityServiceImpl.getRefreshTokenByCode()`、`ApiBuildService.getLWAAuthorizationCredentials()`。

### 3.3 access_token 缓存（可讲并发细节）

`LWAAccessTokenCacheImpl`：

```java
private long expiryAdjustment = 60 * 1000;              // 提前 60 秒失效
private ConcurrentHashMap<Object, Object> accessTokenHashMap = new ConcurrentHashMap<>();

public String get(Object meta) {
    long expired = item.getAccessTokenExpiredTime() - expiryAdjustment;
    if (System.currentTimeMillis() < expired) return item.getAccessToken();
    return null;                                        // 过期则重新换
}
```

讲法：
- **为什么提前 60 秒**：避免"取到 token 时还没过期、请求到达亚马逊时已过期"这种边界失效。
- **为什么 ConcurrentHashMap**：多个报表任务并发处理同一店铺，必须线程安全；key 用请求元数据（clientId + refreshToken + scope），天然按店铺隔离。
- **局限（主动说）**：这是纯内存缓存，服务重启后失效要多换一次 token；多实例部署时每个实例各换一次，属于"可接受的冗余"，因为换 token 不消耗 SP-API 业务配额。

### 3.4 refresh_token 失效怎么救（真实生产问题）

refresh_token 理论上长期有效，但会因为卖家解绑、迁移、长时间未用而失效，报 `invalid grant parameter : refresh_token`。

项目里的处理分两层：

1. **标记不健康的授权**（`AmazonAuthority.setApiStatus`）：

```java
if (e.getErrorMessage().contains("invalid grant parameter : refresh_token")) {
    this.status = "invalid";          // 落库，调度时跳过这个店铺
}
```

2. **自助续期**（`refreshTokenByAuth`）：用 grantless 方式调 `AuthorizationApi.getAuthorizationCode(sellingPartnerId, developerId, mwsAuthToken)` 重新拿授权码，再换新 refresh_token。

面试价值：说明你处理过**授权态数据**，知道「401 不一定是代码问题，可能是授权本身失效，要区分可重试/不可重试」。

### 3.5 RDT：拿买家 PII 的唯一合法方式

SP-API 默认不给买家姓名、地址、电话。要拿必须申请 Restricted Data Token：

```java
RestrictedResource resource = new RestrictedResource()
    .method(GET)
    .path("/orders/v0/orders/" + orderId);
resource.dataElements(Arrays.asList("buyerInfo", "shippingAddress"));

String rdt = tokensApi.createRestrictedDataToken(req).getRestrictedDataToken();
// 用 RDT 替换 access_token 调业务接口
Request request = new Request.Builder()
    .url(endpoint + path)
    .addHeader("x-amz-access-token", rdt)
    .build();
```

代码位置：`ApiBuildService.getRestrictedData()` / `OrderManagerServiceImpl:1220`。

讲法要点：
- RDT 是**按资源路径 + 数据元素**申请的，最小权限原则；过期时间短（分钟级），不适合缓存。
- 我们的策略是「订单主表先用普通 token 拉，只有需要发货地址时才为那一单单独申请 RDT」，避免为全量订单申请 RDT 带来的配额消耗。
- 合规视角：PII 落库要脱敏/加密，我们只保留发货必需字段。

### 3.6 Grantless 接口

通知订阅、应用迁移这类接口不需要卖家授权，用 `client_credentials` + scope：

```java
LWAAuthorizationCredentials.builder()
    .withScope(ScopeConstants.SCOPE_NOTIFICATIONS_API)
```

---

## 四、限流治理（这是我最有底气讲的一块）

SP-API 的限流不是简单的全局 QPS，而是 **按「店铺 + API 操作」维度**的令牌桶，每个接口有独立的 `rate`（恢复速率）和 `burst`（突发容量），超了返 `429` 且带 `x-amzn-RateLimit-Limit` 响应头告诉你当前速率。

### 4.1 朴素做法的问题

SDK 自带的是 `RateLimiter.create(固定值)`，两个致命问题：
- 固定值对不上亚马逊的真实配额（不同接口差 10 倍以上）；
- 多店铺共用一个 ApiClient 时互相挤占。

### 4.2 项目采用的「自适应 + 按店铺按 API」方案

核心思路：**把亚马逊返回的速率当成配置，回写数据库，下一次建 ApiClient 时用它做令牌桶速率。**

```java
// AmazonAuthority 实现 SDK 的 RateLimitConfiguration 接口
public Double getRateLimitPermit() {
    AmzAuthApiTimelimit limit = service.getApiLimit(this.getId(), this.useApi);
    return limit == null ? 1.0 : limit.getRestore();   // 默认 1 QPS
}

public Long getTimeOut() {
    return Long.MAX_VALUE;   // 宁可排队等待，也不抛限流异常
}
```

```java
// 每次请求后：从响应头读真实速率，落库
List<String> header = responseHeaders.get("x-amzn-RateLimit-Limit");
if (header != null) rateLimit = Double.parseDouble(header.get(0));

if (e != null && rateLimit == null) rateLimit = 0.01;   // 出错降速到 0.01 QPS
else if (rateLimit == null)        rateLimit = 1.00;   // 没头信息用默认值

limit.setRestore(rateLimit);
limit.setPages(limit.getPages() + 1);                   // 顺带记翻页数
limit.setNexttoken(token);                              // 顺带存分页游标
```

表结构（`t_amz_auth_api_timelimit`），主键是 `(amazonauthid, apiname)`：

| 字段 | 含义 |
|---|---|
| `amazonauthid` + `apiname` | 店铺 × API 维度的配额单元 |
| `restore` | 当前生效的恢复速率（QPS），来自亚马逊响应头 |
| `start_time` / `end_time` | 配额窗口 |
| `pages` / `nexttoken` | 分页进度，支持断点续拉 |
| `log` | 最近一次异常原因 |

### 4.3 可以主动承认的取舍（面试加分）

| 设计 | 好处 | 代价 / 我的判断 |
|---|---|---|
| 速率用响应头自适应 | 不需要人工维护每个接口的配额表 | 首次请求永远是默认值，会先撞一次 429 才校正 |
| `getTimeOut = Long.MAX_VALUE` | 绝不因为本地限流抛异常，任务不会失败 | 极端情况下任务会长时间阻塞，靠外层 600s 监控线程兜底取消 |
| 限流状态存 MySQL | 多实例能共享，重启不丢 | 每次请求多一次 DB 读写，高并发下是瓶颈；更优解是 Redis 或本地 Guava + 定期同步 |
| 令牌桶是进程内 `RateLimiter` | 实现简单 | 多实例部署时实际速率 = 实例数 × 配置速率，需要按实例数折算 |

这几条写出来比只讲"我做了限流"要有价值得多，因为它证明你知道方案的边界。

### 4.4 翻页游标的复用

`nexttoken` 落库是个实用设计：报表/订单分页拉到一半失败，下次直接从游标续拉，不用重新从第一页开始，节省配额（配额按请求数算）。面试讲这个能体现"配额是稀缺资源"的意识。

---

## 五、报表管道（异步状态机）

### 5.1 为什么不实时调 API

亚马逊的订单/库存接口有「只能查最近 N 天」「分页配额极低」「历史数据查不全」三重限制。ERP 需要几年历史数据做利润核算，所以必须走 **Bulk 报表**：申请一次 → 亚马逊后台生成 → 我们下载 TSV。

一句话对比（面试常问"为什么不直接用 Orders API"）：
> 「Orders API 适合补单笔详情和增量；全量历史、结算、库存快照必须用 Reports API，否则配额撑不住，也拉不到 60 天以前的数据。」

### 5.2 状态机

```
[申请] POST /reports/2021-06-30/reports
   │  reportId 落 t_amz_report_request_record (status=SUBMITTED)
   ▼
[轮询] GET /reports?reportTypes=...   定时任务每 10~30 分钟
   │  IN_QUEUED → IN_PROGRESS → DONE
   ▼
[取文档] GET /documents/{reportDocumentId}
   │  返回 { url, compressionAlgorithm=GZIP }
   ▼
[下载] GET url  → GZIPInputStream → BufferedReader
   │  下载前写 status=treat, isrun=true（占位锁）
   ▼
[解析入库] treatResponse(BufferedReader) 按 \t 分列，按报表类型分发到 42 个处理器之一
   ▼
[终态] status=success / DONE，isnewest=false
```

### 5.3 幂等：三道锁（重点）

报表任务最怕"重复调度导致同一份报表被解析两次"，会造成库存/结算数据翻倍。项目用了三层保护：

**第一层：下载前重新读库做状态判定**

```java
ReportRequestRecord db = service.getById(record.getId());
if (db.isIsrun() || "treat".equals(db.getReportProcessingStatus())
    || "success".equals(db.getReportProcessingStatus()) || !db.getIsnewest()) {
    return "skip";
}
```

**第二层：进入解析前立刻置位**

```java
record.setReportProcessingStatus("treat");
record.setIsrun(true);
service.updateById(record);    // 先占位，再干活
```

**第三层：终态写入与 isnewest 置 false**

```java
record.setReportProcessingStatus("success");
record.setIsrun(false);
record.setIsnewest(false);     // 同一份报表不会被再次消费
```

可以补一句诚实的评价：
> 「这是基于数据库的状态锁，不是严格意义的分布式锁——两个实例同时读到 skip 判定之前的状态仍然可能并发进入。要彻底解决得上 `SELECT ... FOR UPDATE` 或 Redis 分布式锁。我们目前的调度周期和单实例部署下够用。」

### 5.4 背压：不是所有报表都等权重

`refreshProcessReportList` 里的这段很值得讲：

```java
List<ReportRequestRecord> list = mapper.selectNeedProcessRequest(null, null);
if (list.size() > 0) runnables.add(processReportList(list));

if (list.size() < 100) {                      // 积压不多时，才补处理结算报表
    List<ReportRequestRecord> settlement =
        mapper.selectNeedProcessRequest(ReportType.SettlementReport, null);
    if (settlement.size() > 0) runnables.add(processReportList(settlement));
}
```

讲法：
> 「结算报表是财务对账的关键路径，但单次拉取量大。我的策略是**先消化常规积压，只有待处理量低于 100 条阈值时才追加结算报表**，避免一次把线程池和内存打满。这是典型的背压控制。」

### 5.5 按区域分组并发

```java
Map<String, ArrayList<Marketplace>> map = marketplaceService.getRegionMapList(); // NA / EU / FE
for (entry : map) runnables.add(getReportListRunnable(reporttype, entry.getValue()));
amazonAuthorityService.executThread(runnables, "refreshGetReportList");
```

三个大区（北美 `us-east-1`、欧洲 `eu-west-1`、远东 `us-west-2`）对应三个不同 endpoint，互不干扰，可以并行；同一区域内串行，避免同店铺并发抢配额。

### 5.6 下载实现里的工程细节（很能体现深度）

```java
OkHttpClient.Builder builder = new OkHttpClient.Builder();
builder.connectTimeout(300, TimeUnit.MINUTES);   // 大报表几百 MB，超时给足
builder.readTimeout(300, TimeUnit.MINUTES);
```

```java
MediaType mediaType = MediaType.parse(response.header("Content-Type"));
Charset charset = mediaType.charset();
if (charset == null) charset = Charset.forName("utf-8");   // 亚马逊常不返回 charset
InputStream in = responseBody.byteStream();
if ("GZIP".equals(compressionAlgorithm)) in = new GZIPInputStream(in);
```

```java
ExecutorService executor = Executors.newSingleThreadExecutor();
Future<?> future = executor.submit(() -> { ... treatResponse(...) ... });
future.get();
executor.shutdown();
```

以及 `finally` 里统一收尾：

```java
finally {
    closeThis.close();  responseBody.close();
    record.setTreatnumber(record.getTreatnumber() + 1);   // 处理次数计数
    if (log 不含 "error"/"校验失败") {
        status = "success"; isnewest = false;
    } else {
        status = "DONE";                                   // 留待下次重试
    }
    service.updateById(record);
}
```

可讲的点：
1. **字符集兜底**：亚马逊的 TSV 有时不带 charset，默认 UTF-8，否则中文商品名会乱码。
2. **GZIP 流式解压**：不落磁盘，直接流式解压，几百 MB 报表不占本地空间。
3. **单线程 Executor + `future.get()`**：解析跑在独立线程，主线程可控地等待与捕获异常；`finally` 保证连接、流、状态一定被收尾。
4. **`treatnumber` 重试计数**：失败不无限重试，配合调度周期自然退避，超过次数可人工介入。
5. **大文件超时 300 分钟**：这是踩过坑的痕迹——默认 60s 超时会让大报表永远下载失败。

### 5.7 TSV 解析的两个真实防御

**防御一：列数变化**
库存报表的解析不靠表头映射，而是按位置取值，同时先探测表头：

```java
if (lineNumber == 0 && line.contains("afn-fulfillable-quantity-remote")) {
    hasremote = true;    // 亚马逊中途加了列，按表头判断是否读取
}
```

**防御二：字段超长**
```java
if (sku != null && sku.length() > 50) sku = sku.substring(0, 50);  // 对齐库字段长度
```

面试可以这么说：
> 「亚马逊的报表格式会在不通知的情况下加列、改列序，甚至某些站点字段为空。我们的策略是**表头探测 + 位置解析 + 长度截断 + 缺列容忍**，宁可少解析一列，也不能因为一行脏数据让整份报表入库失败。」

### 5.8 策略模式 + 配置驱动（架构题答案）

36 种报表类型不是写 if-else，而是**数据库注册 + Spring Bean 分发**：

```java
private IReportService getService(String requestType) {
    ReportRequestType type = reportTypeService.findByTypeCode(requestType);
    return (IReportService) SpringUtil.getBean(type.getBean());
}
```

注册表 `t_amz_report_request_type` 三列：`ename`（业务名）、`code`（SP-API reportType）、`bean`（处理器 Bean 名）。

```
ProductListings   GET_MERCHANT_LISTINGS_ALL_DATA              reportAmzProductAllListService
OrdersByOrderDateReport  GET_FLAT_FILE_ALL_ORDERS_DATA_BY_ORDER_DATE_GENERAL  reportAmzOrderByOrderDateService
InventoryReport   GET_FBA_MYI_UNSUPPRESSED_INVENTORY_DATA     reportAmzInventoryService
```

**新增一种报表 = 写一个 `ReportServiceImpl` 子类 + 插一行配置**，不改任何调度代码。

抽象基类 `ReportServiceImpl` 定义模板方法：`requestReport / refreshReport / getReportDocument / download / treatResponse`，子类只实现 `treatResponse`（怎么解析）和 `myReportType()`。

这就是面试里"如何设计可扩展的数据接入层"的标准答案，而且有真实落地。

---

## 六、并发与容错

### 6.1 线程池 + 超时监控 + 防重入

`AmazonAuthorityServiceImpl.executThread()` 是全局任务派发入口：

```java
ThreadPoolTaskExecutor pool = SpringUtil.getBean("threadPoolTaskExecutor");
int maxTryNumber = 3, waitSecond = 600;

if (!type.equals("normal")) {
    int tryNumber = runMap.getOrDefault(type, 0);
    runMap.put(type, tryNumber + 1);
    if (tryNumber > 1 && tryNumber < maxTryNumber) return;   // 同类任务防重入
}

for (Runnable r : runnables) futures.add(pool.submit(r));

// 监控线程：单任务超过 600s 未完成则 cancel(true)
new Thread(() -> {
    while (!futures.isEmpty()) {
        if (now - startTime > waitSecond * 1000L && !future.isDone()) {
            future.cancel(true);
        }
    }
}).start();
```

可讲的三个设计：
- **`runMap` 防重入**：调度周期 10 分钟，但上一轮还没跑完，不能叠加。用「同类型计数器 + 最大重试 3」来节流。
- **600 秒监控线程**：防止某个店铺的请求挂死导致整个批次卡住（`cancel(true)` 会中断阻塞线程）。
- **统一入口**：所有报表/授权/订单批量任务都走这一个方法，便于统一超时和日志。

诚实评价：用 `ConcurrentHashMap<String,Integer>` 计数做节流，本质是进程内的粗糙信号量，重启后归零；生产级应该换成分布式调度锁（项目里也有 `t_tasklock` 表，是另一个锁机制）。

### 6.2 `synchronized` 解析

`ReportAmzInventoryServiceImpl.treatResponse` 是 `synchronized` 方法。

这是个可以被追问的点，答案要诚实：
> 「库存报表的解析涉及"先删旧快照再插入新快照"，同一时刻只允许一个线程处理库存，否则会出现快照被删了一半的中间态。代价是库存报表的处理串行化，但由于报表按店铺分批、且这一步是内存计算 + 批量写，实测不构成瓶颈。如果规模再大，应该改成"按店铺分片加锁"而不是方法级同步。」

### 6.3 通知订阅（SQS）

```
启动时（ApplicationReady）→ AwsSQSService.runTask()
  循环：ReceiveMessage(max=10)  →  每个消息丢线程池  →  处理成功才 deleteMessage
        空队列 sleep 60s，有消息但处理完为空 sleep 20s
```

可讲的点：
- **至少一次语义**：处理成功才删除，失败的消息回到队列（或进死信队列），依赖业务处理幂等。
- **长轮询缺失**：代码用的是短轮询 + sleep，会浪费请求；SQS 支持 `WaitTimeSeconds` 长轮询（最长 20s），能显著降低空转。这是可以主动说的优化点。
- **为什么要有推送**：`ORDER_CHANGE` 推送让订单能分钟级入库，不用等报表的 T+1，是「报表兜底 + 事件加速」的组合。

---

## 七、Feed：反向写入

```
本地生成数据（XML 或 Excel 模板）
  → POST /feeds/2021-06-30/documents         上传得到 feedDocumentId
  → POST /feeds/2021-06-30/feeds             提交得到 feedId（入 t_amz_submit_feed_queue）
  → 定时任务「提交处理」每 5 分钟 → POST /feed/process
  → 轮询 GET /feeds/{feedId}                 结果回写 t_amazon_feed_status
```

代码：`SubmitfeedServiceImpl`（`createFeedDocument` → `createFeed` → 回写 feedId）、`FeedFileInboundFBAXML` / `FeedFileInboundFBAExcel`。

可讲的点：
- **两步式上传**是 Amazon 的固定玩法（先传 Document 拿 id，再提交 Feed 引用它），因为内容可能很大。
- **异步 + 队列表**：提交动作和状态轮询解耦，提交失败可重试，不阻塞用户操作。
- **结果不只看 HTTP 200**：Feed 提交成功不代表业务成功，必须解析 `processingReport` 才能知道每条 SKU 是成功还是报错——这是很多人踩的坑。

---

## 八、广告域（独立服务）

- 独立的授权体系（`t_amz_adv_auth`）和 `profileId`（一个卖家可能有多个广告账户）。
- 独立的 endpoint 和 API（Amazon Advertising API，和 SP-API 是两套东西）。
- 同样的报表管道思路，但节奏更密：日间 10 分钟一轮、夜间 30 分钟一轮、按小时申请。
- 额外的「快照」链路：拉广告活动/关键词的当前状态，用于即时展示，不依赖 T+1 报表。

面试价值：说明你能区分「同一业务域下不同 API 体系的授权模型差异」，而不是把广告当成 SP-API 的一个接口。

---

## 九、真实踩坑清单（这段最能体现"真做过"）

| 坑 | 现象 | 处理 |
|---|---|---|
| 大报表下载超时 | 默认 60s 读超时，几百 MB 报表必失败 | 读写超时提到 300 分钟 |
| TSV 中文乱码 | 商品名成问号 | Content-Type 无 charset 时兜底 UTF-8 |
| 报表格式加列 | 解析错位，库存数全乱 | 表头探测 `afn-fulfillable-quantity-remote`，按存在与否决定读取 |
| 字段超长入库失败 | SKU 超 50 字符报 data too long | 入库前截断 |
| refresh_token 失效 | 全店 401，报表全空 | 标记 `status=invalid` + grantless 自助续期 |
| 重复处理同一报表 | 库存/结算翻倍 | `isrun` + `treat` + `isnewest` 三重状态锁 |
| 报表积压打爆线程池 | 服务 OOM、任务雪崩 | 待处理量 > 100 时只处理常规报表，结算延后 |
| 任务叠加 | 上一轮未完成下一轮又起 | `runMap` 计数器节流 + 600s 超时取消 |
| 限流 429 | 批量拉取被亚马逊限速 | 响应头 `x-amzn-RateLimit-Limit` 自适应 + 按店铺按 API 落库 |
| sandbox 开关失效 | 配置 `sandbox=true` 仍走生产 | `getEndPoint()` 里硬编码 `sandbox="false"` 覆盖了配置（历史遗留，属待修 bug） |

最后一条要主动说，因为它证明你能读懂别人的代码并识别缺陷——比"我们系统很完美"可信得多。

---

## 十、高频追问与答法

**Q：SP-API 和老的 MWS 有什么区别？**
A：MWS 是 XML + SigV4 签名 + 单一 endpoint；SP-API 是 RESTful JSON + LWA token + 按区域分 endpoint，并且引入 RDT 控制 PII 访问。迁移时最大的坑是 authorization code 换取机制和 region 路由。

**Q：同一个 refresh_token 能并发换 access_token 吗？**
A：可以，但没必要。我们用内存缓存 + 提前 60s 过期，同一店铺的并发任务共享一个 token，减少换取次数。

**Q：429 了你们怎么处理？**
A：三层：请求前用 RateLimiter 按店铺+API 的速率排队（`getTimeOut = Long.MAX_VALUE` 表示宁可等）；请求后读响应头回写真实速率；出错时降速到 0.01 QPS。重试交给下一轮调度，不在请求内做无脑立即重试。

**Q：报表下载慢怎么办？**
A：超时放宽 + 流式 GZIP 解压 + 分区域并发 + 按店铺分批；解析不落磁盘，直接读流。更大的优化是异步化到消息队列，把「下载」和「解析」拆成两个阶段各自限流。

**Q：怎么保证数据不重复、不丢？**
A：申请阶段的 record 有唯一 reportId；下载阶段有三重状态锁；入库阶段按「先删当期快照再插入」，保证最终一致。丢数据的兜底是调度周期内反复扫未完成记录（`selectNeedProcessRequest`）。

**Q：多店铺怎么隔离？**
A：授权表按 sellerid 隔离，限流表按 `(authId, apiName)` 隔离，报表记录按 sellerid + marketplaceid 隔离，线程池按 region 分组。跨店铺不共享可变状态（除了 token 缓存，那是按店铺 key 的）。

**Q：你们的报表数据量多大？**
A：36 种报表类型、42 个处理器、23 个站点、62 个定时任务；单店铺单次全量商品报表可达数十万行，所以必须流式解析 + 批量入库，不能一次 load 到内存。

**Q：怎么新增一个国家/站点？**
A：`t_marketplace` 加一行（endpoint / 币种 / region / marketplaceId），报表申请会自动按 region 分组带上新的 marketplaceIds，不需要改代码。

**Q：怎么做测试？没有真实店铺。**
A：SP-API 有 sandbox endpoint（`sandbox.sellingpartnerapi-*.amazon.com`），但报表能力有限；我们的做法是把 `treatResponse` 做成纯函数（输入 BufferedReader，输出入库），用真实报表样本做单元测试，这样解析逻辑可以脱离网络验证。

**Q：你觉得这套架构哪里可以改进？**
A：四点——(1) 限流状态从 MySQL 挪到 Redis，减少每请求 DB 开销；(2) 报表处理改成消息队列驱动，按店铺分片，替代当前的表驱动调度；(3) `synchronized` 改成按店铺粒度加锁；(4) SQS 改长轮询 + 死信队列。

---

## 十一、3 分钟自述模板

> 「我负责亚马逊卖家 ERP 的亚马逊平台对接层。
>
> 整体上是三条通路：**报表异步管道**拉全量数据、**实时 API** 补增量、**Feed 和通知**做回写和事件驱动。授权走 LWA OAuth2，refresh_token 落库，access_token 内存缓存并提前 60 秒过期，需要买家地址时单独申请 RDT。
>
> 最有挑战的是**配额治理**。SP-API 是按店铺、按接口限流的，我们做了一套自适应方案：每次请求后读响应头里的 `x-amzn-RateLimit-Limit`，把真实速率回写到按「店铺×接口」维度的限流表，下次建客户端时用它做令牌桶速率；出错就降到 0.01 QPS 保守放行。这样不用人工维护配额表，能自动跟上亚马逊的调整。
>
> 其次是**报表管道的可靠性**。报表是异步的，要经过申请、轮询、下载、解析四段，任何一段重复执行都会导致数据翻倍，所以做了三重状态锁做幂等；同时用「待处理量超过 100 就延后结算报表」做背压，避免打爆线程池。下载层处理了 GZIP 流式解压、字符集兜底、300 分钟超时；解析层用表头探测兼容亚马逊中途加列。
>
> 架构上是策略模式 + 配置驱动，36 种报表类型由一张注册表映射到 42 个 Spring Bean，新增报表只需要一个处理器类加一行配置，不动调度代码。
>
> 这套东西服务 23 个站点、60 多个定时任务，稳定跑了两三年。」

---

## 十二、数字速记（面试前扫一眼）

| 项 | 数字 |
|---|---|
| 报表类型（注册表） | 36 |
| 报表处理器（Spring Bean） | 42 |
| API 工厂方法 | 24 |
| 接入站点 | 23 |
| 亚马逊相关定时任务 | 62（总 64） |
| 区域 endpoint | 3（NA / EU / FE） |
| access_token 有效期 | 3600s，提前 60s 失效 |
| 大报表下载超时 | 300 分钟 |
| 任务超时监控 | 600 秒 |
| 背压阈值 | 待处理 < 100 才追加结算报表 |
| 限流降级值 | 0.01 QPS |

---

## 十三、代码索引（被问"怎么实现的"时能报出位置）

| 关注点 | 类 / 文件 |
|---|---|
| 授权换 token | `AmazonAuthorityServiceImpl.getRefreshTokenByCode` |
| refresh_token 续期 | `AmazonAuthorityServiceImpl.refreshTokenByAuth` |
| token 缓存 | `SellingPartnerAPIAA/LWAAccessTokenCacheImpl` |
| 限流（客户端侧） | `AmazonAuthority.getRateLimitPermit / setRateLimit` |
| 限流表 | `t_amz_auth_api_timelimit` |
| endpoint 路由 | `ApiBuildService.getEndPoint` |
| RDT | `ApiBuildService.getRestrictedData` |
| 报表编排 | `HandlerReportServiceImpl` |
| 报表模板基类 | `ReportServiceImpl`（抽象类，42 个子类） |
| 下载与幂等 | `ReportServiceImpl.download` |
| 库存解析（synchronized） | `ReportAmzInventoryServiceImpl.treatResponse` |
| 线程池与监控 | `AmazonAuthorityServiceImpl.executThread` |
| SQS 消费 | `AwsSQSService.runTask` |
| Feed 提交 | `SubmitfeedServiceImpl` |
| 报表注册表 | `db_amazon.t_amz_report_request_type` |

---

## 十四、别踩的雷（面试诚实度）

1. 不要把 SP-API 说成 SigV4 签名，一问就露。
2. 不要吹"分布式锁"——项目里是 DB 状态位，说清边界比吹更安全。
3. 不要吹"多租户高并发百万级"——这套系统的量级是「几十到几百店铺 × T+1 报表」，如实说。
4. 不要把所有 42 个报表都说成自己写的，可以说「我负责管道框架和其中 N 个核心报表（订单/库存/结算）」。
5. 被问"你的个人贡献"时，先把「框架 + 限流 + 幂等」这三件讲清楚，这是最能体现设计能力的部分。
