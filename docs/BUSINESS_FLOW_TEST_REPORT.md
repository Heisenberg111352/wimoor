# Wimoor ERP 业务流转实测说明书

> **实测日期**：2026-12-16
> **实测环境**：本机 Windows / JDK 17 / MySQL 8.0.40 / Redis 5.0.14 / Nacos 2.x，8 个微服务 + 前端全部启动
> **实测账号**：`superadmin` / `admin123`（`usertype=manager`，225 菜单全授权）
> **验证方式**：全部通过 HTTP 接口真实调用 + 数据库落表核对，**非代码推断**

---

## 一、结论速览

| 阶段 | 状态 | 说明 |
|---|---|---|
| 0 数据准备（亚马逊同步） | ❌ **卡死** | 需真实 SP-API 凭据，无凭据无法启动 |
| 1 建立本地物料 | ✅ **走通** | 有 2 个坑，已绕过 |
| 2 补货判断 | ⚠️ **未验证** | 依赖阶段 0 的销量数据，无数据可算 |
| 3 采购下单 | ✅ **走通** | 有 1 个接口格式坑 |
| 4 收货入库 | ✅ **走通** | 库存状态机正确 |
| 5 FBA 发货 | ❌ **卡死** | 依赖阶段 0 的授权 |
| 6 销售与库存回传 | ❌ **卡死** | 依赖阶段 0 |
| 7 结算与利润 | ❌ **卡死** | 依赖阶段 0 |
| 8 财务入账 | ❌ **卡死** | 财务基础数据全空，与阶段 0 无关 |

**一句话**：本地 ERP 主干（物料 → 采购 → 入库）完全可用；**所有涉及亚马逊的环节都卡在同一个根因上——没有真实的 SP-API 授权凭据**。财务模块另有一个独立问题：科目/凭证类型/会计期间等基础数据一张表都没初始化。

---

## 二、实测走通的链路（阶段 1 → 3 → 4）

### 阶段 1：建立本地物料

#### 1.1 建仓库

```bash
curl -X POST http://127.0.0.1:8084/erp/api/v1/warehouse/saveData \
  -H "jsessionid: $SID" -H "Content-Type: application/json" \
  -d '{"name":"深圳自有仓","ftype":"self","address":"深圳市宝安区","country":"CN"}'
```

**结果**：`code=200`，生成 `id=2133088552542466050`、`number=M202612160001`（流水号自动生成）。

##### 🐛 卡点 1：新建仓库在列表里查不到

**现象**：建仓返回 200，但 `GET /erp/api/v1/warehouse/list` 返回 `data: []`。

**根因**：`WarehouseServiceImpl.getWarehouseTreeList()` 第 116-121 行：

```java
for (int i = 0; i < result.size(); i++) {
    Warehouse trees = result.get(i);
    if (trees.getChildren() == null || trees.getChildren().size() == 0) {
        result.remove(trees);      // ← 没有子仓位的仓库被直接删掉
    }
}
```

该接口返回的是**树形结构**，且会**主动剔除所有没有子节点的仓库**。新建的父仓库还没有子仓位，所以被过滤掉了。

**影响**：这是一个**前端可见的功能缺陷**——新建仓库后列表空白，用户会以为没建成功。

**绕过方式**：建完父仓库必须立刻建子仓位（仓位）。

```bash
curl -X POST http://127.0.0.1:8084/erp/api/v1/warehouse/saveData \
  -H "jsessionid: $SID" -H "Content-Type: application/json" \
  -d '{"name":"深圳自有仓-正品","ftype":"self_usable","parentid":"2133088552542466050"}'
```

建完子仓位后列表正常返回：

```
顶层: 深圳自有仓 ftype=self
  └ 正品 ftype=self_usable
```

**建议修复**：`getWarehouseTreeList` 不应剔除叶子节点。改为返回全部节点，由前端决定是否展示空父节点；或至少在新建仓库时自动补一个默认子仓位。

---

#### 1.2 建供应商

供应商主表是 **`db_erp.t_erp_customer`**（客户表兼供应商，用 `ftype` 区分），不是独立的 supplier 表。

```bash
curl -X POST http://127.0.0.1:8084/erp/api/v1/customer/saveData \
  -H "jsessionid: $SID" -H "Content-Type: application/json" \
  -d '{"name":"义乌测试供应商","ftype":"supplier","fullname":"义乌测试供应链有限公司",
       "goodtype":"家居用品","contacts":"张三","phoneNum":"13800138000"}'
```

**结果**：`code=200`，`id=2133089127866757122`、`number=K202612160001`。

`ftype` 会被服务端归一化（`CustomerController.saveData` 第 104-108 行）：

| 传入 | 落库 |
|---|---|
| `"0"` / `"供应商"` / `"supplier"` | `supplier` |
| `"1"` / `"采购商"` / `"purchaser"` | `purchaser` |

对应字典在 `db_erp.t_parameterconfig`（`ptype='customer'`）。

---

#### 1.3 建物料

接口是 **multipart**，业务数据放在 `infostr` 字段里（JSON 字符串）。

```bash
curl -X POST http://127.0.0.1:8084/erp/api/v1/material/saveData \
  -H "jsessionid: $SID" \
  -F 'infostr={"material":{"sku":"TEST-001","name":"便携折叠水杯","upc":"012345678901",
       "specification":"500ml","price":12.5,"boxnum":24,"issfg":"0"},
       "itemDim":{"length":20,"width":8,"height":8,"weight":0.35},
       "pkgDim":{"length":22,"width":10,"height":10,"weight":0.45},
       "boxDim":{"length":60,"width":40,"height":40,"weight":11}}'
```

**结果**：`code=200`，`id=102210246918799393`，三组尺寸自动落到 `t_dimensions`。

##### 🐛 卡点 2：MOQ 传了不生效（落库为 0）

**现象**：我在 `material` 里传了 `"moq":500`，接口返回 200，但数据库 `t_erp_material.MOQ` 是 **0**。

**根因**：`MaterialServiceImpl.saveMaterial()` **从不读取 `materialvo.getMOQ()`**。MOQ 只在 `MaterialSupplierServiceImpl.saveOrUpdateSupplier()` 里、且供应商 `isdefault=true` 时才回写到物料表（第 224 行）：

```java
if (isdefault == true) {
    ...
    material.setMOQ(moq);              // ← 只有这里设置 MOQ
    material.setPrice(maxprice);       // ← 采购价也只在这里兜底
    material.setDeliveryCycle(item.getDeliverycycle());
    materialMapper.updateById(material);
}
```

**结论**：`t_erp_material` 上的 `MOQ` / `supplier` / `productCode` / `purchaseUrl` / `delivery_cycle` 都是**供应商信息的冗余快照**，必须通过 `supplierList` 传入才能落库。直接在 `material` 里传这些字段会被静默丢弃。

**正确做法**：把供应商信息放进 `supplierList` 一起提交。

```bash
-F 'infostr={"material":{"id":"102210246918799393","sku":"TEST-001",...},
     "itemDim":{...},"pkgDim":{...},"boxDim":{...},
     "supplierList":[{"supplierid":"2133089127866757122","isdefault":true,
       "moq":500,"deliverycycle":15,"productCode":"YW-TEST-001",
       "otherCost":0.5,"badrate":0.01,
       "stepList":[{"amount":500,"price":12.5}]}]}'
```

**结果**（三张表同时正确）：

| 表 | 校验结果 |
|---|---|
| `t_erp_material` | `MOQ=500`、`delivery_cycle=15`、`supplier=2133089127866757122`、`productCode=YW-TEST-001`、`other_cost=0.5` |
| `t_erp_material_supplier` | `MOQ=500`、`isdefault=1` |
| `t_erp_material_supplier_stepwise` | `amount=500`、`price=12.5` |

##### ⚠️ 字段名大小写坑

`MaterialVO` 里 MOQ 字段是 `private int MOQ`，但 Lombok 生成 `getMOQ()`，Jackson 推导出的属性名是 **`moq`**（全小写）。

传 `"MOQ":500` 会报：

```
UnrecognizedPropertyException: Unrecognized field "MOQ"
```

必须传 `"moq":500`。**其他大写开头的字段同理**（如 `AWSRegion` → `awsregion`）。

##### ⚠️ 尺寸必须带 id 更新

第二次提交时如果 `itemDim` 不带 `id`，`saveDim()` 会**新建一条尺寸记录**，旧记录变成孤儿。更新物料时要把原 `itemDimensions` / `pkgDimensions` / `boxDimensions` 的 id 带回去。

---

### 阶段 3：采购下单

```bash
curl -X POST http://127.0.0.1:8084/erp/api/v1/purchase_form/saveData \
  -H "jsessionid: $SID" -H "Content-Type: application/json" \
  -d '{"warehouseid":"2133088552542466050",
       "planwarehouseid":"2133088552542466050",
       "purchaser":"102210246918799385",
       "remark":"业务流程验证采购单",
       "orderitemlist":"{\"sku\":\"TEST-001\",\"materialid\":\"102210246918799393\",\"supplier\":\"2133089127866757122\",\"amount\":500,\"itemprice\":12.5,\"orderprice\":6250,\"deliverydate\":\"2026-12-31\"}"}'
```

**结果**：`code=200`，生成采购单 `PO202612160001`（批次 `DP202612160001`），明细 `auditstatus=1`（待审核）。

#### 🐛 卡点 3：`orderitemlist` 不接受 JSON 数组

**现象**：传 `"orderitemlist": [{...}]`（标准 JSON 数组）报：

```
class com.alibaba.fastjson.JSONArray cannot be cast to class java.util.Map
```

**根因**：`GeneralUtil.jsonStringToMapList()`（`wimoor-common` 第 1875 行）**不用 JSON 库解析数组**，而是手工字符串切分：

```java
String[] arr = list.split("},");          // 按 "}," 切
for (int i = 0; i < arr.length; i++) {
    if (i == arr.length - 1) {
        map = (Map<String, Object>) JSON.parse(arr[i]);          // 末段直接 parse
    } else {
        map = (Map<String, Object>) JSON.parse(arr[i] + "}");    // 非末段补 "}"
    }
}
```

它假定输入是 **`{...},{...}` 这种没有外层方括号**的裸序列。带方括号时 `JSON.parse("[{...}]")` 返回 `JSONArray`，强转 `Map` 失败。

**正确格式**：`orderitemlist` 是**字符串**，内容为去掉外层方括号的 JSON 序列：

```
"{...}"              ← 单条
"{...},{...}"        ← 多条
```

**影响范围**：全项目凡是走 `GeneralUtil.jsonStringToMapList()` 的接口都有这个约定，包括 `AssemblyFormController` 等。前端如果按标准 JSON 数组传，会全部失败。

**建议修复**：`jsonStringToMapList` 改为 `JSON.parseArray(list, Map.class)`，兼容带方括号和不带方括号两种格式。

#### 🐛 次要问题：`saveid` 返回 `[null]`

响应里 `"saveid":[null]`——`formidList.add(form.getId())` 在 `savePurchaseForm` 之前执行，此时 `form.getId()` 还是 null（MyBatis-Plus 插入后才回填）。前端拿不到新建的单号，只能从 `formList[].id` 里取。

#### 审批

```bash
curl "http://127.0.0.1:8084/erp/api/v1/purchase_form/approval?ids=2133089393441697793" \
  -H "jsessionid: $SID"
```

**结果**：`code=200`。明细状态 `auditstatus: 1 → 2`，同时：

| 字段 | 变化 |
|---|---|
| `inwhstatus` | `null → 0`（未入库） |
| `paystatus` | `null → 0` |
| `auditor` / `audittime` | 写入 |

**库存副作用**：`approvalInStockByRead()` 立刻在采购单仓库建了一条**在途库存**：

```
t_erp_inventory:      warehouseid=深圳自有仓, quantity=500, status=inbound_purchase
t_erp_inventory_record: quantity=500, startinbound=0, inbound=500, endinbound=500, formtype=purchase
```

---

### 阶段 4：收货入库

```bash
curl -X POST http://127.0.0.1:8084/erp/api/v1/purchase_form/rec \
  -H "jsessionid: $SID" -H "Content-Type: application/json" \
  -d '{"entryid":"2133089393441697793","warehouseid":"2133088629369532417",
       "amount":"500","ftype":"in","remark":"业务流程验证收货"}'
```

**结果**：`code=200`。库存状态机正确流转：

| 仓库 | 状态 | 数量 |
|---|---|---|
| 深圳自有仓（父） | `inbound_purchase` | 500 → **0** |
| 深圳自有仓-正品（子） | `fulfillable` | 0 → **500** |

采购明细：`totalin=500`、`inwhstatus=1`（全部入库）。

**库存流水 3 条**（`t_erp_inventory_record`），完整记录了这次流转：

| # | 仓库 | quantity | startinbound | inbound | endinbound |
|---|---|---|---|---|---|
| 1 | 深圳自有仓 | 500 | 0 | 500 | 500 | ← 审批：在途 +500 |
| 2 | 深圳自有仓 | 500 | 500 | **-500** | 0 | ← 收货：在途 −500 |
| 3 | 深圳自有仓-正品 | 500 | 0 | NULL | 0 | ← 收货：可售 +500 |

**注意**：`ftype` 参数决定方向——`"in"` 是入库，其他值走退货分支（`saveReceive` 第 549 行）。

---

### 已完成链路的查询验证

```bash
# 物料列表
POST /erp/api/v1/material/list  {"pageNum":1,"pageSize":10}
→ code=200, 1 条：sku=TEST-001, name=便携折叠水杯, price=12.5

# 采购单列表
POST /erp/api/v1/purchase_form/list  {"pageNum":1,"pageSize":10}
→ code=200, 1 条：number=PO202612160001, auditstatus=2, inwhstatus=1, amount=500

# 库存明细（注意参数是 sku + warehouseid，不是 materialid）
GET /erp/api/v1/material/getMaterialInventoryInfo?sku=TEST-001&warehouseid=2133088629369532417
→ code=200, fulfillable.quantity=500, status=fulfillable, moq=500, price=12.5
```

---

## 三、卡死的环节与解决方案

### 🔴 卡点 A（根因）：没有真实亚马逊 SP-API 授权凭据

**影响阶段**：0、2、5、6、7——**所有涉及亚马逊的环节**

#### 实测过程

我尝试打通授权链路，逐层定位：

| 步骤 | 调用 | 结果 |
|---|---|---|
| 1 | `GET /amazon/api/v1/amzauthority/getAuthUrl`（无参） | ❌ `Cannot invoke "Marketplace.getAwsRegion()" because "market" is null` |
| 2 | 建店铺组 `PUT /amazon/api/v1/amzgroup/save` | ✅ `id=102210246918799406` |
| 3 | `getAuthUrl?groupid=...&marketplaceid=ATVPDKIKX0DER` | ✅ 返回亚马逊授权 URL |
| 4 | `POST /amazon/api/v1/amzauthority/saveAuth`（无 clientId） | ❌ `Client Id 不能为空` |
| 5 | `saveAuth`（补齐字段，字段名 `refresh_token`） | ❌ `Refresh Token 不能为空` |
| 6 | `saveAuth`（改用 `refreshToken`） | ❌ `Endpoint not set` |
| 7 | `saveAuth`（补 `awsregion=us-east-1`） | ❌ **`LWA调用错误：Error getting LWA Token`** ← 真正卡点 |
| 8 | `GET /erp/api/v1/shipForm/createShipment?shipmentid=TEST` | ❌ `Cannot invoke "ShipInboundShipment.getInboundplanid()" because "shipment" is null` |

第 7 步的 `LWA Token` 错误来自 `wimoor-amazon/amazon-sp-api/.../LWAClient.java` 第 66-80 行——这是亚马逊官方的 LWA（Login with Amazon）令牌交换客户端，**必须用真实 `client_id` + `client_secret` + `refresh_token` 才能换到 access_token**。

我用的是占位凭据（`amzn1.application-oa2-client.test`），亚马逊直接拒绝。

#### 缺失的东西

| 缺失项 | 当前值 | 需要什么 |
|---|---|---|
| `appid` | `amzn1.sellerapps.app.1234a12b-12a3-1234-1a234-a123abcd1d12`（**明显是占位符**） | 真实 SP-API 应用 ID |
| `redirecturl` | `https://mywebsit.com/authresult`（**假域名**） | 公网可达的 OAuth 回调地址 |
| `client_id` / `client_secret` | 无 | 亚马逊开发者后台申请的 LWA 凭据 |
| `refresh_token` | 无 | 卖家完成 OAuth 授权后换取 |
| `sandbox` | `false` | 可改为 `true` 用沙箱（有测试数据） |

配置位置：Nacos `wimoor-amazon.yaml`。

#### 为什么这一步绕不过去

`AmazonAuthorityServiceImpl.saveAuth()` 第 326-334 行是**硬校验**：

```java
if (StrUtil.isBlank(auth.getClientId()))     throw new BizException("Client Id 不能为空");
if (StrUtil.isBlank(auth.getClientSecret())) throw new BizException("Client Secret 不能为空");
if (StrUtil.isBlank(auth.getRefreshToken())) throw new BizException("Refresh Token 不能为空");
```

即使绕过这个校验（我直接写库试过），下一步 `refreshMarketByAuth()` 会真实调用 `SellersApi.getMarketplaceParticipations()`，没有有效 token 一样失败。

**结论：这不是代码问题，是缺少外部凭据。** 授权链路本身的代码是通的（`getAuthUrl` 能正确拼出亚马逊授权 URL）。

#### 解决方案

**方案 1（推荐）：申请 SP-API 沙箱凭据**

1. 注册亚马逊开发者账号：https://developer.amazon.com/
2. 创建 SP-API 应用，拿到 `LWA Client ID` / `Client Secret`
3. 申请 **Sandbox** 角色（`sandbox: true`），沙箱有模拟数据，不需要真实卖家店铺
4. 在 Nacos `wimoor-amazon.yaml` 配：
   ```yaml
   auth:
     appid: <真实 appid>
     sandbox: true
     redirecturl: <你的公网回调地址>
   ```
5. 重启 amazon 服务，走「店铺授权」页面完成 OAuth

**方案 2：本地 Mock SP-API**

如果只想验证 ERP 内部逻辑，可以拦截 `ApiBuildService` 的所有 `get*Api()` 方法，返回 Mock 对象：

```java
// 在 ApiBuildService 里加一个 mock 开关
if (mockEnabled) {
    return mockSellersApi();   // 返回预置的站点/商品/订单数据
}
```

工作量比方案 1 大，但不需要外部依赖。适合做自动化测试。

**方案 3：只验证本地 ERP 链路**

如果目标只是跑通 ERP 内部逻辑（物料/采购/入库/发货单），可以跳过阶段 0，直接：
- 手工在 `db_amazon.t_product_info` 插入模拟 Listing
- 手工在 `t_erp_ship_v2_inboundshipment` 插入模拟货件
- 然后验证 ERP 侧的库存扣减、发货单流转

我本次实测走的就是这个思路（阶段 1/3/4 不依赖授权，全部走通）。

#### 顺带发现的 3 个配置/代码问题

| 问题 | 位置 | 说明 |
|---|---|---|
| `getEndPoint()` 只认 3 个 region | `ApiBuildService:156-178` | 只处理 `us-east-1`/`eu-west-1`/`us-west-2`，其他值返回空字符串 → `Endpoint not set`。授权时必须写 `awsregion`（不是 `region`） |
| `AWSRegion` 字段名易错 | `AmazonAuthority.java:83` | 字段是 `private String AWSRegion`，Jackson 属性名是 **`awsregion`**（全小写）。传 `AWSRegion` 会被忽略 |
| `getAuthUrl` 无参直接 NPE | `AmazonAuthorityServiceImpl:441-443` | `getById(marketplaceid)` 返回 null 时未判空就调 `getAwsRegion()`。建议加参数校验 |

---

### 🔴 卡点 B：财务模块基础数据完全未初始化

**影响阶段**：8 财务入账

#### 实测结果

```
db_finance 全部核心表 0 行：
  fin_accounting_subjects   科目          0
  fin_subject_type          科目类型      0
  fin_voucher_type          凭证类型      0
  fin_accounting_periods    会计期间      0
  fin_currency              币种          0
  fin_vouchers              凭证          0
  fin_general_ledger        总账          0
```

表结构都在（39 张表），但**一行基础数据都没有**。

#### 根因

`init-config/mysql/数据/db_finance/` 目录下**只有 1 个数据文件**：

```
fin_report_mapping_rules_default.sql
```

科目表、凭证类型、会计期间这些**必须由用户按公司会计准则自行建立**的数据，原始 SQL 里没有提供。这不是导入脚本的问题——是这套 ERP 的设计：财务科目要按公司自己配。

#### 解决方案

**方案 1：手工建立基础数据（推荐）**

在「财务 → 科目设置」页面按公司会计准则建科目体系。最小可用集：

1. **科目类型**（`fin_subject_type`）：资产 / 负债 / 权益 / 收入 / 成本 / 损益
2. **会计期间**（`fin_accounting_periods`）：至少建当前年度 12 个月
3. **币种**（`fin_currency`）：CNY / USD / EUR
4. **凭证类型**（`fin_voucher_type`）：记 / 收 / 付 / 转
5. **科目**（`fin_accounting_subjects`）：至少建到二级科目

**方案 2：导入标准科目表模板**

如果不想手工建，可以找一份中国企业会计准则科目表 SQL 导入。需要注意：
- `fin_accounting_subjects` 有 `shopid` 字段，科目是**按公司隔离**的
- 导入时要把 `shopid` 替换成你的公司 ID（本机是 `102210246918799386`）

**方案 3：验证财务模块的最小路径**

如果只想验证凭证录入 → 总账 → 结账的代码逻辑，可以只建 3-5 个科目跑通一条凭证。完整科目体系不是必需的。

#### 注意

财务模块的接口前缀不统一（实测发现的）：

| Controller | 前缀 |
|---|---|
| `FinGeneralLedgerController` | `/ledger` |
| `FinDetailLedgerController` | `/detail_ledger` |
| `SubjectBalanceController` | `/api/subject` |
| `FinInvoiceLedgerController` | `/api/v1/invoice` |
| `FinPurchaseLedgerController` | `/api/v1/purchase/ledger` |

部分接口没有 `/api/v1` 前缀，调用时注意。

---

### 🟡 卡点 C：3 个菜单永远拿不到（数据缺陷）

**影响**：菜单完整性

`superadmin` 实测拿到 222 个菜单，全表 225 个，差 3 个：

| id | 名称 | parent_id |
|---|---|---|
| 123 | VAT | 13 |
| 124 | VAT发票 | 123 |
| 1012154 | 绩效 | 13 |

**根因**：`t_sys_menu` 里**不存在 `id=13` 这条记录**，这 3 个菜单从根节点不可达。这是 `init-config/mysql` 原始数据缺失，**授权也救不回来**。

**验证 SQL**：

```sql
WITH RECURSIVE tree AS (
  SELECT id FROM db_admin.t_sys_menu WHERE parent_id='0'
  UNION ALL
  SELECT m.id FROM db_admin.t_sys_menu m JOIN tree t ON m.parent_id = t.id
)
SELECT m.id, m.name, m.parent_id
FROM db_admin.t_sys_menu m LEFT JOIN tree t ON t.id = m.id
WHERE t.id IS NULL;
```

**解决方案**：需要确认这 3 个菜单原本属于哪个分组，然后补一条 `id=13` 的父菜单。

从 `VAT` / `VAT发票` 的语义看，应该属于「财务」分组；`绩效` 可能属于「销售」或「财务」。补之前建议查一下原版 wimoor 的菜单数据或问项目维护者。

---

### 🟡 卡点 D：补货规划无数据可算

**影响阶段**：2 补货判断

补货建议量的计算公式依赖：

```
日均销量（近 30/60 天）  ← t_amz_order_main（阶段 0）
FBA 可售 / 在途          ← t_amz_rpt_inventory_summary（阶段 0）
```

这两张表都空，所以补货规划页面会算不出建议量。**这不是独立卡点，是卡点 A 的连带影响**——打通授权后定时任务会自动填充。

---

## 四、实测数据汇总

本次操作在数据库留下的真实数据（`shopid=102210246918799386`）：

| 表 | 行数 | 关键内容 |
|---|---|---|
| `t_erp_warehouse` | 2 | 深圳自有仓（父）+ 深圳自有仓-正品（子） |
| `t_erp_customer` | 1 | 义乌测试供应商 `K202612160001` |
| `t_erp_material` | 1 | `TEST-001` 便携折叠水杯，采购价 12.5，MOQ 500 |
| `t_erp_material_supplier` | 1 | 默认供应商，MOQ 500，交期 15 天 |
| `t_erp_material_supplier_stepwise` | 1 | 阶梯价：500 件 @ 12.5 |
| `t_dimensions` | 3 | 商品/包装/装箱尺寸 |
| `t_erp_purchase_form` | 1 | `PO202612160001` |
| `t_erp_purchase_form_entry` | 1 | 500 件，`auditstatus=2`，`inwhstatus=1` |
| `t_erp_inventory` | 2 | 在途 0 + 可售 500 |
| `t_erp_inventory_record` | 3 | 完整流水（见阶段 4） |
| `t_amazon_group` | 1 | 测试美国站 |

**已清理**：测试用的亚马逊授权记录（假凭据 `A1TESTSELLER`）已从 `t_amazon_auth` 删除，不留脏数据。

---

## 五、关键 ID 速查（本机）

| 实体 | ID |
|---|---|
| 公司 shopid | `102210246918799386` |
| 用户 superadmin | `102210246918799385` |
| 父仓库 深圳自有仓 | `2133088552542466050` |
| 子仓位 深圳自有仓-正品 | `2133088629369532417` |
| 供应商 义乌测试供应商 | `2133089127866757122` |
| 物料 TEST-001 | `102210246918799393` |
| 采购单 PO202612160001 | `2133089393399754753` |
| 采购明细 | `2133089393441697793` |
| 店铺组 测试美国站 | `102210246918799406` |

> 这些 ID 是 `uuid_short()` 生成的，**重建账号或重跑导入脚本后会变**。脚本和流程可复现，ID 不可硬编码。

---

## 六、接口调用速查（实测通过）

```bash
# 登录（注意用 data.session，不是 lastloginsession）
SID=$(curl -s -X POST http://127.0.0.1:8084/admin/api/v1/auth/login \
  -H "Content-Type: application/json" \
  -d '{"account":"superadmin","password":"admin123"}' \
  | python -c "import sys,json; print(json.load(sys.stdin)['data']['session'])")

# 建仓库 / 子仓位
POST /erp/api/v1/warehouse/saveData        {"name":"...","ftype":"self","parentid":"..."}

# 建供应商
POST /erp/api/v1/customer/saveData         {"name":"...","ftype":"supplier",...}

# 建物料（multipart，infostr 是 JSON 串）
POST /erp/api/v1/material/saveData         -F 'infostr={...}'
#   material 里用 moq（小写），MOQ/供应商信息必须放 supplierList

# 建采购单（orderitemlist 是「无外层方括号」的 JSON 串）
POST /erp/api/v1/purchase_form/saveData    {"warehouseid":"...","orderitemlist":"{...}"}

# 审批
GET  /erp/api/v1/purchase_form/approval?ids=<entryid>

# 收货入库（ftype="in" 入库，其他值退货）
POST /erp/api/v1/purchase_form/rec         {"entryid":"...","warehouseid":"...","amount":"500","ftype":"in"}

# 查询
POST /erp/api/v1/material/list             {"pageNum":1,"pageSize":10}
POST /erp/api/v1/purchase_form/list        {"pageNum":1,"pageSize":10}
GET  /erp/api/v1/material/getMaterialInventoryInfo?sku=TEST-001&warehouseid=<id>
GET  /erp/api/v1/warehouse/list
GET  /erp/api/v1/warehouse/getlist?ftype=self_usable
```

---

## 七、给后续开发者的建议

### 优先级排序

| 优先级 | 问题 | 类型 | 工作量 |
|---|---|---|---|
| P0 | 申请 SP-API 沙箱凭据，打通阶段 0 | 配置 | 外部依赖，1-2 天 |
| P0 | 财务基础数据初始化 | 数据 | 半天（手工建科目） |
| P1 | `getWarehouseTreeList` 剔除空父节点 | 代码缺陷 | 10 分钟 |
| P1 | `jsonStringToMapList` 不兼容标准 JSON 数组 | 代码缺陷 | 15 分钟 |
| P1 | 补 `t_sys_menu` 的 `id=13` 父菜单 | 数据缺失 | 需确认归属 |
| P2 | `saveid` 返回 `[null]` | 代码缺陷 | 5 分钟 |
| P2 | `getAuthUrl` 无参 NPE | 代码缺陷 | 5 分钟 |
| P2 | 财务接口前缀不统一 | 设计问题 | 需重构 |

### 已确认的代码设计（非缺陷）

- **`admin` 类型账号只能看到「系统」菜单**：`SysMenuServiceImpl.listRoute()` 对 `usertype=admin` 调 `filterMenuBySystemId(menuList, "1010")` 硬裁剪。这是设计如此，全权限账号要用 `manager` 类型角色。
- **网关对 admin/manager 全放行**：`SecurityGlobalFilter.checkAuthority` 不拦这两个角色，所以后端接口层不校验 URL 权限。
- **`t_user_shop.shop_id` 有 UNIQUE 索引**：一个公司只能有一条店主绑定，所以 `superadmin` 用了独立公司，没法与 `admin` 共享数据。

---

相关文档：
- `docs/LOCAL_DEPLOY.md` — 本机部署脚本说明
- `docs/ADMIN_ACCOUNT.md` — 账号说明
- `docs/OPERATION_GUIDE.md` — 通用启动与验收
- `docs/BUSINESS_FLOW_AND_LEARNING_PLAN.md` — 业务流程全景与学习计划
