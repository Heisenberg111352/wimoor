# Wimoor 账号说明（系统管理员 + 全权限管理员）

> 本文件记录本机开发环境的登录账号。
>
> ⚠️ **2026-12-16 更新**：本机数据库由 `run/import_db_local.sh` 从 `init-config/mysql` 重新导入，
> 文档原先记录的 `biz@wimoor.com` 账号**在当前库中不存在**（原始 SQL 里没有这条数据）。
> 现已改用 `run/create_superadmin.sql` 创建全权限账号 `superadmin`，并于 2026-12-16 实测通过。

## 快速登录（复制即用）

```
地址：http://localhost:8084

全权限账号（12 个菜单分组全开，日常用这个）
账号：superadmin
密码：admin123

系统账号（只有「系统」设置菜单）
账号：admin
密码：admin
```

> 登录页账号栏直接粘贴即可，无格式校验。两个账号属于**不同公司**，看到的数据不互通。

---

## 一、两个账号一览

| 用途 | 账号 | 密码 | usertype | 可见菜单 |
|---|---|---|---|---|
| **全权限管理员**（全部业务功能） | `superadmin` | `admin123` | `manager` | 12 个分组，222 个节点 |
| **系统管理员**（后台设置） | `admin` | `admin` | `admin` | 1 个分组「系统」，20 个节点 |

登录地址：http://localhost:8084

> **要操作采购、仓库、Amazon、财务等业务功能，请用 `superadmin`。**
> `admin` 是系统设置后台账号，看不到业务菜单——这不是权限丢失，是代码设计如此（见第二节）。

### `superadmin` 账号详情

| 项目 | 值 |
|---|---|
| 用户 ID | `102210246918799371` |
| 姓名 | 超级管理员 |
| 角色 | 超级管理员（`type=manager`, `issystem=1`） |
| 公司 | 超级管理员公司（`invitecode=SADM001`） |
| 菜单绑定 | 225 / 225（全表） |
| 按钮权限 | 14 / 14（`t_sys_permission` 全表） |
| 套餐 | `tariffpackage=4`（旗舰版），有效期至 2099-12-31 |

建号脚本：`run/create_superadmin.sql`（**幂等，可重复执行**），详见 `docs/LOCAL_DEPLOY.md` 第三节。

---

## 关于原文档里的 `biz@wimoor.com`

原文档记录的 `biz@wimoor.com` / `Wimoor@2026` 账号，在本机重新导入数据库后**已不存在**：

- `init-config/mysql` 的原始数据里只有 `admin` 一个账号
- 该账号依赖的 `support`（店铺归属支撑）角色同样不在原始数据里
- 原文档记录的密码哈希 `383e605040f41ce57853d98b6eab9d22` **不是合法十六进制**（含 `h`/`z`/`v`），不可用

如需恢复该账号，需自行执行建号 SQL；日常使用建议直接用 `superadmin`。

---

## 二、系统管理员 `admin` / `admin`

| 项目 | 值 |
|---|---|
| 用户 ID | `26138972975759242` |
| 姓名 | 管理员 |
| 角色 | `admin`（`type=admin`，`issystem=1`） |
| 店铺绑定 | `t_user_shop.shop_id = 26138972975530053`（店主本人） |
| 账号状态 | 正常 |

### 为什么它只看到「系统」一个分组？

`SysMenuServiceImpl.listRoute()` 对 `usertype=admin` 走的是：

```java
menuList = this.baseMapper.listRouteAll();
menuList = filterMenuBySystemId(menuList, "1010");   // 只保留 1010（系统）模块
```

即内置超管**被硬编码限定在「系统」模块**（用户、角色、菜单、字典、定时任务等）。
它的 `t_sys_role_menu` 里虽有 143 条记录，但 menu_id 是 1~143 这类**早已不存在的旧 ID**（历史脏数据），实际不参与菜单渲染。

所以：`admin` 能进「系统管理」，但看不到商品/销售/采购等业务菜单。**这是正常的，不是故障。**

---

## 三、全权限管理员 `superadmin` / `admin123`

| 项目 | 值 |
|---|---|
| 用户 ID | `102210246918799371` |
| 姓名 | 超级管理员 |
| `usertype` | `manager` |
| 公司（shopid） | 独立公司「超级管理员公司」（`invitecode=SADM001`） |
| 上级（leader_id） | 指向自身 |
| 角色 | 1 个：超级管理员（`type=manager`, `issystem=1`） |
| 菜单 | 12 个分组 / 222 个节点 / 225 条菜单绑定 |
| 按钮权限 | 14 条（`t_sys_permission` 全表） |

实测一级分组：**计算器、产品、销售、采购、仓库、发货、广告、账目、财务、设置、订制、系统**

### 为什么用 `manager` 类型角色

`usertype` 由 `t_role.type` + `issystem` 推导。`SysMenuServiceImpl.listRoute()` 对 `usertype=admin` 会调用
`filterMenuBySystemId(menuList, "1010")` 把菜单硬裁剪成只剩「系统」模块（见上一节）。

所以全权限账号必须：

1. 角色 `type='manager'`（不被系统菜单过滤）
2. `t_sys_role_menu` 灌入全部 225 个菜单
3. `t_sys_role_permission` 灌入全部 14 个按钮权限

### 两个"隐藏必需项"

| 字段 | 为什么必需 |
|---|---|
| `t_user.leader_id` 指向自身 | `findShopIdByUserId` 靠 `leader_id` 找公司；指向别人会取不到店铺 |
| `t_manager_limit` 套餐记录 | 非 admin 账号调 `/menus/companytree` 会读该表，缺失则**空指针** |

这两条都已写进 `run/create_superadmin.sql`。

> 注：`t_user_shop.shop_id` 上有 UNIQUE 唯一索引，所以 `superadmin` 用了**独立公司**，
> 而不是像原 `biz@wimoor.com` 那样借 `support` 角色共享 admin 的公司。

---

## 四、实测验证（复制即用）

```bash
# 全权限管理员
SID=$(curl -s -X POST http://127.0.0.1:8099/admin/api/v1/auth/login \
  -H "Content-Type: application/json" \
  -d '{"account":"superadmin","password":"admin123"}' \
  | python -c "import sys,json; print(json.load(sys.stdin)['data']['session'])")
# 期望：code:200，"usertype":"manager"

# 拉菜单验证权限
curl -s http://127.0.0.1:8099/admin/api/v1/menus/route -H "jsessionid: $SID"
# 期望：code:200，12 个顶层分组，222 个节点

# 系统管理员
curl -s -X POST http://127.0.0.1:8099/admin/api/v1/auth/login \
  -H "Content-Type: application/json" -d '{"account":"admin","password":"admin"}'
# 期望：code:200，"usertype":"admin"
```

> ⚠️ 登录响应里有两个 session 字段：`data.session` 是**当前有效**的，
> `data.lastloginsession` 是上一次登录的旧值。用错会一直 401。

2026-12-16 实测对照：

| 账号 | 登录结果 | 菜单 |
|---|---|---|
| `superadmin` | `code:200`，`usertype:manager` | 顶层 12 个分组，共 222 节点 |
| `admin` | `code:200`，`usertype:admin` | 顶层 1 个分组，共 20 节点 |

跨服务抽查（`superadmin` session）：`/menus/companytree` 返回 225 菜单，Amazon `amzgroup/list`、admin `roles` 均返回 `code:200`。

### 3 个拿不到的菜单（数据缺陷，非权限问题）

`superadmin` 实测拿到 222 个菜单，全表 225 个，差 3 个：`VAT`、`VAT发票`、`绩效`。

它们的 `parent_id='13'`，但 `t_sys_menu` 里**不存在 id=13 这条记录**，因此从根节点不可达。
这是 `init-config/mysql` 原始数据缺失，授权也救不回来——除非补一条 id=13 的父菜单。

---

## 五、改密码 / 忘记密码重置

### 5.1 页面改密

登录后 → 右上角头像 → 个人设置 → 修改密码（需原密码）。

> 改密会重新生成 salt，**旧密码立刻失效**；同时"修改账号"也会让哈希失效——因为盐源是「账号 + salt」。

### 5.2 密码加密规则

`PasswordHelper.java`：

```java
new SimpleHash("md5", 密码, ByteSource.Util.bytes(账号 + salt), 2).toHex()
```

即 Shiro `SimpleHash`：MD5 迭代 **2 轮**，salt = 「登录账号 + 库中 salt 字段」。

### 5.3 恢复到已知密码（已验证组合）

**admin → admin：**

```sql
UPDATE db_admin.t_user
SET account='admin', password='383e605040f41ce57853d98b6eab9d22',
    salt='a339598eb2ec5f757c47bb03dffb25b8'
WHERE id=26138972975759242;
```

**superadmin → admin123：**

```sql
UPDATE db_admin.t_user
SET account='superadmin', password='e4caafa3974fd0524c922f3b97b4619d',
    salt='f633f1f3-1980-456c-8e49-152e57548d05'
WHERE id=102210246918799371;
```

> ⚠️ **哈希依赖 `account` 字符串本身**（salt 是 `account + salt` 拼出来的）。
> 改账号名必须同步重算密码，否则新旧两边都对不上——这是最容易踩的坑。

### 5.4 生成任意新密码的哈希

```python
import hashlib

def shiro_hash(account, pwd, salt, iters=2):
    d = hashlib.md5()
    d.update((account + salt).encode('utf-8'))
    d.update(pwd.encode('utf-8'))
    h = d.digest()
    for _ in range(iters - 1):
        d = hashlib.md5(); d.update(h); h = d.digest()
    return h.hex()

print(shiro_hash('superadmin', '新密码', '新salt或沿用旧salt'))
```

或用项目自带的 Shiro：

```java
import org.apache.shiro.crypto.hash.SimpleHash;
import org.apache.shiro.util.ByteSource;

String account = "superadmin";
String salt    = "新 UUID 或沿用旧 salt";
String pwd     = "要设置的密码";
System.out.println(new SimpleHash("md5", pwd, ByteSource.Util.bytes(account + salt), 2).toHex());
```

---

## 六、前端 dev server 的起停

页面提示「无法访问此网站」，绝大多数情况是 **8084 的 vite 进程退出了**（关掉终端窗口就会退）。

```bash
cd wimoor-ui && npx vite --port 8084 --host   # 前台启动，保持窗口不关
```

脚本日志：`run/logs/ui.log`。重启后浏览器刷新 http://localhost:8084 即可。

> 注意：仓库里的 `run/start-ui.sh` 是**仓库原版**，假定 `D:\work\...` 布局，本机不可直接用。

---

## 七、复查账号现状

```sql
USE db_admin;
SELECT u.id, u.account, u.leader_id, u.isActive+0 act, u.disable+0 dis, i.name
FROM t_user u LEFT JOIN t_userinfo i ON i.id = u.id;

SELECT u.account, r.name, r.type, r.issystem+0 sys,
       (SELECT COUNT(*) FROM t_sys_role_menu rm WHERE rm.role_id = r.id) menus
FROM t_user u
JOIN t_user_role ur ON ur.user_id = u.id
JOIN t_role r       ON r.id = ur.role_id
ORDER BY u.id;
```

2026-12-16 实测：

| account | 角色 | 菜单绑定 |
|---|---|---|
| `admin` | `admin / admin` | 143（历史脏 ID，不参与渲染） |
| `superadmin` | `超级管理员 / manager` | 225 |

---

## 八、建号所用脚本

- 建号 SQL：`run/create_superadmin.sql`（**幂等，可重复执行**）
- 脚本说明：`docs/LOCAL_DEPLOY.md` 第三节

```bash
"D:/soft/mysql-8.0.40-winx64/bin/mysql.exe" -h127.0.0.1 -uroot -proot \
  --default-character-set=utf8mb4 < run/create_superadmin.sql
```

> 若执行过 `run/import_db_local.sh`（会 DROP 全部业务库），账号数据会被清掉，需重新执行本脚本。

---

## 九、安全提示

1. `superadmin / admin123`、`admin / admin` 均为开发环境弱口令，仅限本机使用。
2. `run/create_superadmin.sql` 内含 salt 与密码哈希。哈希不可逆推明文，但明文 `admin123` 已写在本文件里——**公开仓库请自行评估**。
3. 公网/生产环境必须：改强密码 → 换 MySQL root 密码 → 给 Redis 设密码 → 上 HTTPS。
4. `t_user_shop.shop_id` 上有 UNIQUE 唯一索引，一个公司只能有一条「店主」绑定；如需支持"一公司多员工"，要改表结构并同步改 `findByCompanyId` 的单值返回逻辑。

---

相关文档：
- `docs/LOCAL_DEPLOY.md` — 本机部署脚本说明
- `docs/OPERATION_GUIDE.md` — 整体启动与验收、业务流程
- `docs/BUSINESS_FLOW_AND_LEARNING_PLAN.md` — 业务流程全景与学习计划
