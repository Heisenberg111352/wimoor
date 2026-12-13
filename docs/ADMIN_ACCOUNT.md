# Wimoor 账号说明（系统管理员 + 业务管理员）

> 本文件记录本机开发环境的登录账号。所有结论均于 2026-12-09 在运行中的服务上**实测通过**（登录接口返回 `code:200`）。

## 快速登录（复制即用）

```
地址：http://localhost:8084

业务账号（功能全，日常用这个）
账号：biz@wimoor.com
密码：Wimoor@2026

系统账号（只有「系统」设置菜单）
账号：admin
密码：admin
```

> 登录页账号栏直接粘贴即可，无格式校验。两个账号同属一个公司，看到同一套数据。

---

---

## 一、两个账号一览

| 用途 | 账号 | 密码 | usertype | 可见菜单 |
|---|---|---|---|---|
| **系统管理员**（后台设置） | `admin` | `admin` | `admin` | 1 个分组「系统」，20 个节点 |
| **业务管理员**（全部业务功能） | `biz@wimoor.com` | `Wimoor@2026` | `manager` | 12 个分组，222 个节点 |

两个账号属于**同一个公司**（`shopid = 26138972975530053`），看到的是同一套业务数据。

登录地址：http://localhost:8084

> **要操作采购、仓库、Amazon、财务等业务功能，请用 `biz@wimoor.com`。**
> `admin` 是系统设置后台账号，看不到业务菜单——这不是权限丢失，是代码设计如此（见第二节）。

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

## 三、业务管理员 `biz@wimoor.com` / `Wimoor@2026`

| 项目 | 值 |
|---|---|
| 用户 ID | `26138972975759243` |
| 姓名 | 业务管理员 |
| `usertype` | `manager` |
| 公司（shopid） | `26138972975530053`（与 admin 同公司） |
| 上级（leader_id） | `26138972975759242`（admin，店主） |
| 角色 | 2 个，见下 |
| 菜单 | 12 个分组 / 222 个节点 / 225 条菜单绑定 |

实测一级分组：**计算器、产品、销售、采购、仓库、发货、广告、账目、财务、设置、订制、系统**

### 为什么绑两个角色？

`t_user_shop.shop_id` 上有 **UNIQUE 唯一索引** —— 一个公司只能有一条「店主」绑定，所以子账号无法直接插入自己的店铺记录。
`SysUserServiceImpl.getUserShopByUser()` 里留了一个回退口子：**当角色 `type=support` 时，返回其 leader（店主）的 shop**。于是：

| 角色 | id | type | 作用 |
|---|---|---|---|
| 业务管理员 | `26138972975989608` | `manager` | 决定身份标签为「管理员」，绑定全部 225 个菜单 |
| 店铺归属支撑 | `26138972975989609` | `support` | 让账号借 admin 的 shop 完成归属解析 |

`setUserInfoMap()` 判定顺序是 admin → manager → support，所以最终 `usertype=manager`（不是 support）。
这样在**不改表结构**的前提下，实现了"同公司数据 + 全部业务菜单 + 管理员身份"。

---

## 四、实测验证（复制即用）

```bash
# 系统管理员
curl -s -X POST http://127.0.0.1:8099/admin/api/v1/auth/login \
  -H "Content-Type: application/json" -d '{"account":"admin","password":"admin"}'

# 业务管理员
curl -s -X POST http://127.0.0.1:8099/admin/api/v1/auth/login \
  -H "Content-Type: application/json" -d '{"account":"biz@wimoor.com","password":"Wimoor@2026"}'
# 期望：code:200，"usertype":"manager"

# 拉菜单验证权限
curl -s http://127.0.0.1:8099/admin/api/v1/menus/route -H "jsessionid: $SID"
```

实测对照：

| 账号 | 登录结果 | 菜单 |
|---|---|---|
| `admin` | `code:200`，`usertype:admin` | 顶层 1 个分组，共 20 节点 |
| `biz@wimoor.com` | `code:200`，`usertype:manager` | 顶层 12 个分组，共 222 节点 |

跨服务抽查（业务账号 session）：Amazon `amzgroup/list`、admin `roles` 均返回 `code:200`。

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

**biz@wimoor.com → Wimoor@2026：**

```sql
UPDATE db_admin.t_user
SET account='biz@wimoor.com', password='77ffcdbc7dda83c9401f11c713b7a629',
    salt='0cb00bbb-8b3a-49db-a7ba-d166afc4f35b'
WHERE id=26138972975759243;
```

### 5.4 生成任意新密码的哈希

```java
import org.apache.shiro.crypto.hash.SimpleHash;
import org.apache.shiro.util.ByteSource;

String account = "biz@wimoor.com";
String salt    = "新 UUID 或沿用旧 salt";
String pwd     = "要设置的密码";
System.out.println(new SimpleHash("md5", pwd, ByteSource.Util.bytes(account + salt), 2).toHex());
```

---

## 六、前端 dev server 的起停

页面提示「无法访问此网站」，绝大多数情况是 **8084 的 vite 进程退出了**（关掉终端窗口就会退）。

```bash
bash run/start-ui.sh          # 前台启动，保持窗口不关
bash run/status.sh            # 查看 8084 / 8099 等端口状态
```

脚本日志：`run/logs/ui.log`。重启后浏览器刷新 http://localhost:8084 即可。

---

## 七、复查账号现状

```sql
USE db_admin;
SELECT u.id, u.account, u.leader_id, u.isActive+0 act, u.disable+0 dis, i.name
FROM t_user u LEFT JOIN t_userinfo i ON i.id = u.id;

SELECT u.account, r.name, r.type, r.issystem+0 sys
FROM t_user u
JOIN t_user_role ur ON ur.user_id = u.id
JOIN t_role r       ON r.id = ur.role_id
ORDER BY u.id;

SELECT role_id, COUNT(*) FROM t_sys_role_menu GROUP BY role_id;
```

期望：

| account | 角色 | 菜单绑定 |
|---|---|---|
| `admin` | `admin / admin` | 143（历史脏 ID，不参与渲染） |
| `biz@wimoor.com` | `业务管理员 / manager` + `店铺归属支撑 / support` | 225 |

---

## 八、建号所用脚本与备份

- 建号 SQL：`run/tmp/create_biz_user.sql`
- 建号前备份：`run/tmp/backup_before_bizuser.sql`（`t_user`/`t_userinfo`/`t_user_role`/`t_user_shop`/`t_role`/`t_sys_role_menu`）

如需完整还原到建号前：

```bash
/d/work/mysql/mysql-8.0.34-winx64/mysql-8.0.34-winx64/bin/mysql -uroot -proot db_admin \
  < run/tmp/backup_before_bizuser.sql
```

---

## 九、安全提示

1. `admin / admin` 与 `Wimoor@2026` 均为开发环境弱口令，仅限本机使用。
2. 公网/生产环境必须：改强密码 → 换 MySQL root 密码 → 给 Redis 设密码 → 上 HTTPS。
3. 业务账号依赖 `support` 角色做店铺归属回退，删除「店铺归属支撑」角色会导致该账号登录失败（提示"账号不存在"）。
4. `t_user_shop.shop_id` 唯一索引未改动；如后续要支持"一公司多员工"，需要改表结构并同步改 `findByCompanyId` 的单值返回逻辑。

---

相关文档：整体启动与验收见 `docs/OPERATION_GUIDE.md`。
