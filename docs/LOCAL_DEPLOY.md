# Wimoor 本机部署脚本说明（Windows / Git Bash）

> 本文件说明 `run/` 下三个**本机适配脚本**的用途、与仓库原版的差异、以及实测踩过的坑。
> 通用启动流程见 `docs/OPERATION_GUIDE.md`，账号说明见 `docs/ADMIN_ACCOUNT.md`。
>
> 所有结论于 2026-12-16 在本机实测通过（8 个微服务 + Nacos + 前端全部启动，登录返回 `code:200`）。

---

## 一、三个脚本速查

| 脚本 | 作用 | 幂等 | 破坏性 |
|---|---|---|---|
| `run/import_db_local.sh` | 重建并导入 8 个业务库 + nacos 库 | 否 | **高**：会 DROP 全部业务库 |
| `run/create_superadmin.sql` | 创建全权限账号 `superadmin` | **是** | 低：只动 superadmin 自己的数据 |
| `run/start-all-local.sh` | 启动 8 个微服务并等待就绪 | 是（已运行则 SKIP） | 无 |
| `run/publish_nacos.py` | 发布 24 条 Nacos 配置 | 是（覆盖） | 低 |

**完整启动顺序**：

```bash
# 0) 一次性：JDK17 + Nacos 目录（见第四节）
# 1) 导入数据库（仅首次或需要重置时）
bash run/import_db_local.sh

# 2) 启动 Nacos（脚本不含 Nacos，需单独起）
cd run/nacos/bin && cmd //c "set JAVA_HOME=D:\jdk17_extract\jdk-17.0.21.1+2&& startup.cmd -m standalone"
# 等 http://127.0.0.1:8848/nacos/v1/console/health/readiness 返回 200

# 3) 发布 Nacos 配置
python run/publish_nacos.py

# 4) 创建全权限账号（幂等，可重复跑）
"D:/soft/mysql-8.0.40-winx64/bin/mysql.exe" -h127.0.0.1 -uroot -proot \
  --default-character-set=utf8mb4 < run/create_superadmin.sql

# 5) 启动 8 个微服务（自动等待端口就绪并报告结果）
bash run/start-all-local.sh

# 6) 启动前端
cd wimoor-ui && npx vite --port 8084 --host
```

---

## 二、`run/import_db_local.sh` — 数据库导入

### 与仓库原版 `run/import_db.sh` 的差异

原版脚本在文档里假定 `D:\work\...` 布局，本机不存在。本机适配版改了四处，**每一处都是实测踩坑后的修正**：

#### 1. 强制 `-h127.0.0.1`（性能差 8 倍）

本机 `localhost` 会走 MySQL named pipe，单次连接 **2.2 秒**；`-h127.0.0.1` 走 TCP 只要 **0.26 秒**。

800+ 个 SQL 文件逐个连接，named pipe 下要 **50 分钟以上**，TCP 下约 3 分钟。实测对比：

```
$ time mysql -uroot -proot -e "select 1"              # 2.2s
$ time mysql -h127.0.0.1 -P3306 -uroot -proot -e ...  # 0.26s
```

#### 2. 逐文件独立 session 导入（不能合并成单文件）

试过把每个库的 SQL 合并成一个大文件一次性导入，快很多但**会报错**。原因是 SQL 里含会话变量：

```sql
SET FOREIGN_KEY_CHECKS = 0;   -- 文件 A 设成 0
...
SET FOREIGN_KEY_CHECKS = 1;   -- 文件 A 结尾恢复
```

合并后变成一个 session，若中间某文件顺序变化或某条 SET 失败，**后续所有文件都在错误的 `FOREIGN_KEY_CHECKS` 状态下执行**，报大量外键错误。逐文件独立 session 才能保证隔离。

#### 3. `db_finance` 必须先导 `table-*.sql` 再导其余

目录里同时有建表脚本和增量脚本，字母序会让 `alter-fin-invoice.sql` 排在 `table-fin_invoice.sql` **前面**：

```
alter-fin-invoice.sql   ← 先跑，报「表 fin_invoice 不存在」
refresh*.sql
table-fin_invoice.sql   ← 后跑
```

脚本显式分两批：先 `table-*`，再其余。

#### 4. `db_datamove` 目录多一层

实际路径是 `数据库结构/db_datamove/db_datamove/`，脚本里单独处理。

### 已知"失败"与实际影响

导入会打印若干 `[FAIL]`，其中**大部分是重复导入导致的主键冲突**（数据已存在），不影响结果。真正需要验收的是数据完整性：

```sql
SELECT table_schema, COUNT(*) FROM information_schema.tables
WHERE table_schema LIKE 'db_%' OR table_schema='nacos' GROUP BY table_schema;
```

### 已知数据缺陷（原始 SQL 问题，非脚本问题）

- `db_admin.t_sys_menu` 有 **3 个菜单从根节点不可达**：`VAT`、`VAT发票`、`绩效`。它们的 `parent_id='13'`，但 `t_sys_menu` 里**不存在 id=13 这条记录**。无论怎么授权都拿不到，需补父菜单才能恢复。
- `db_admin.t_user` 初始账号是 `admin@wimoor.com`，且 `docs/ADMIN_ACCOUNT.md` 里记录的密码哈希**不是合法十六进制**（含 `h`/`z`/`v` 等字符），不可用。需按 `PasswordHelper` 算法重算。

---

## 三、`run/create_superadmin.sql` — 全权限账号

### 用法

```bash
"D:/soft/mysql-8.0.40-winx64/bin/mysql.exe" -h127.0.0.1 -uroot -proot \
  --default-character-set=utf8mb4 < run/create_superadmin.sql
```

| 项 | 值 |
|---|---|
| 账号 | `superadmin` |
| 密码 | `admin123` |
| 角色 | 超级管理员（`type=manager`, `issystem=1`） |
| 公司 | 超级管理员公司 |

**幂等**：脚本开头会先按 `account='superadmin'` 找到旧的 user/shop/role 并清理，再重建。可重复执行。

### 为什么必须是 `manager` 类型角色

`SysMenuServiceImpl.listRoute()` 里有这么一段：

```java
if (isadmin) {
    menuList = this.baseMapper.listRouteAll();
    menuList = filterMenuBySystemId(menuList, "1010");   // 硬裁剪成只剩「系统」
}
```

`usertype=admin` 的账号**被代码硬编码限定在「系统」模块**（`1010`），只能看到 1 个分组 / 20 个节点。这不是权限丢失，是设计如此。

`usertype` 由 `t_role.type` + `issystem` 推导，所以全权限账号必须用 `type='manager'` 的角色，再把全部菜单灌进 `t_sys_role_menu`。

### 脚本里的两个"隐藏必需项"

这两条不加会让新账号直接报错，都已写进脚本：

| 字段 | 为什么必需 |
|---|---|
| `t_user.leader_id` 指向自身 | `findShopIdByUserId` 靠 `leader_id` 找公司；指向别人会导致取不到店铺 |
| `t_manager_limit` 套餐记录 | 非 admin 账号调 `/menus/companytree` 会读 `t_manager_limit`，缺失则**空指针** |

### 密码算法

`PasswordHelper.encryptPassword()` 用的是 Shiro：

```java
new SimpleHash("md5", password, (account + salt).getBytes(), 2)
```

等价 Python：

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
```

> ⚠️ **哈希依赖 `account` 字符串本身**（salt 是 `account+salt` 拼出来的）。
> 改账号名必须同步重算密码，否则新旧两边都对不上。

---

## 四、`run/start-all-local.sh` — 启动微服务

### 用法

```bash
bash run/start-all-local.sh                 # 全部 8 个
bash run/start-all-local.sh erp admin       # 只起指定服务
bash run/start-all-local.sh --no-wait       # 只下发指令不等就绪
```

脚本会**逐个等待端口监听并报告结果**（最多 180 秒），失败时自动打印该服务日志尾部。

### 关键：必须强制 JDK17

本机环境变量 `JAVA_HOME` 指向 **JDK8**（`dragonwell-1.8`）。如果脚本写成 `${JAVA_HOME:-默认值}`，会沿用 JDK8，导致：

```
UnsupportedClassVersionError: ... class file version 55.0, this version of
the Java Runtime only recognizes class file versions up to 52.0
```

所以脚本里**硬覆盖** `JAVA_HOME`，可用 `WIMOOR_JAVA_HOME` 覆盖：

```bash
WIMOOR_JAVA_HOME="D:/your/jdk17" bash run/start-all-local.sh
```

### 关键：Git Bash 路径要转 Windows 路径

脚本用 PowerShell `Start-Process` 起进程。直接传 `/d/project/...` 这种 Git Bash 路径，PowerShell 无法识别，进程不会启动且**没有任何报错**。脚本用 `cygpath -w` 转换。

### 环境变量

| 变量 | 默认 | 说明 |
|---|---|---|
| `WIMOOR_JAVA_HOME` | `D:/jdk17_extract/jdk-17.0.21.1+2` | JDK 17 安装目录 |
| `WIMOOR_NACOS_ADDR` | `127.0.0.1:8848` | Nacos 地址 |

### 服务端口表

| 服务 | 端口 | jar 路径 |
|---|---|---|
| gateway | 8099 | `wimoor-gateway/target/wimoor-gateway.jar` |
| admin | 8100 | `wimoor-admin/admin-boot/target/admin-boot.jar` |
| erp | 8101 | `wimoor-erp/erp-boot/target/erp-boot.jar` |
| amazon | 8102 | `wimoor-amazon/amazon-boot/target/amazon-boot.jar` |
| amazon-adv | 8103 | `wimoor-amazon-adv/amazon-adv-boot/target/amazon-adv-boot.jar` |
| data | 8104 | `wimoor-data/target/wimoor-data.jar` |
| finance | 8106 | `wimoor-finance/target/wimoor-finance.jar` |
| gen | 8107 | `wimoor-gen/target/wimoor-gen.jar` |

---

## 五、`run/publish_nacos.py` — 发布 Nacos 配置

### 用法

```bash
python run/publish_nacos.py
```

发布 24 条配置（公共配置 4 个 dataId 变体 + 7 个 yaml 服务 × 2 + 2 个 properties 服务 × 3）。

### 本机适配的两处改写

```python
common = re.sub(r"^redis\.password=.*$", "redis.password=", common, flags=re.M)   # 本机 Redis 无密码
common = re.sub(r"^mysql\.password=.*$", "mysql.password=root", common, flags=re.M)
common = re.sub(r"^mysql\.username=.*$", "mysql.username=root", common, flags=re.M)
common = re.sub(r"^mysql\.host=.*$",     "mysql.host=127.0.0.1", common, flags=re.M)  # 见下
```

`mysql.host` 改成 `127.0.0.1` 的原因同第二节：原值 `localhost` 走 named pipe，**连接池初始化极慢**，会让 admin 服务启动超时。

脚本已改为相对自身定位仓库根（`os.path.dirname(os.path.dirname(__file__))`），换机器不用改路径；数据库凭据可用 `WIMOOR_MYSQL_HOST/USER/PWD`、`WIMOOR_REDIS_PWD` 覆盖。

---

## 六、本机一次性环境准备

以下内容**不入库**（已在 `.gitignore`），新机器需自行准备：

| 项 | 本机位置 | 说明 |
|---|---|---|
| JDK 17 | `D:/jdk17_extract/jdk-17.0.21.1+2` | 从清华镜像下载 Adoptium 17.0.21.1+2 |
| Nacos | `D:/project/wimoor/run/nacos`（617M） | 从 `D:/微服务App/nacos` 复制 |
| MySQL 8.0.40 | `D:/soft/mysql-8.0.40-winx64` | root/root |
| Redis 5.0.14 | `D:/soft/Redis-x64-5.0.14.1` | 无密码 |

### Nacos 配置改动

`run/nacos/conf/application.properties` 原本指向**远程库**，需改成本地：

```properties
db.url.0=jdbc:mysql://127.0.0.1:3306/nacos?characterEncoding=utf8&connectTimeout=1000&socketTimeout=3000&autoReconnect=true&useUnicode=true&useSSL=false&serverTimezone=UTC
db.user=root
db.password=root
```

### JDK17 下载

GitHub 直连会中断（实测只下到 5MB），用清华镜像：

```bash
curl -sL -o jdk17.zip "https://mirrors.tuna.tsinghua.edu.cn/Adoptium/17/jdk/x64/windows/OpenJDK17U-jdk_x64_windows_hotspot_17.0.21.1_2.zip"
unzip -q jdk17.zip -d D:/jdk17_extract
```

### 编译

```bash
export JAVA_HOME="D:/jdk17_extract/jdk-17.0.21.1+2"
export PATH="$JAVA_HOME/bin:$PATH"

# 先装两个私有 jar（否则 erp-boot 依赖解析失败）
mvn -B install:install-file -Dfile=wimoor-erp/erp-boot/src/main/resources/lib/ocean.client.java.biz.jar \
  -DgroupId=com.biz -DartifactId=biz -Dversion=1.0 -Dpackaging=jar
mvn -B install:install-file -Dfile=wimoor-erp/erp-boot/src/main/resources/lib/aop-sdk-message-0.9.0.jar \
  -DgroupId=alibaba.message -DartifactId=alibaba.message -Dversion=0.9.0 -Dpackaging=jar

# 编译（跳过 quote 模块）
mvn -B clean install -DskipTests -Dlombok.version=1.18.30 -Djava.version=11 \
  -Dmaven.javadoc.skip=true -pl '!wimoor-quote,!wimoor-quote/quote-boot'
```

---

## 七、验收

```bash
# 端口
netstat -ano | grep LISTENING | grep -E ":(8099|8100|8101|8102|8103|8104|8106|8107|8084|8848)\b"

# 登录 + 拉菜单
SID=$(curl -s -X POST http://127.0.0.1:8084/admin/api/v1/auth/login \
  -H "Content-Type: application/json" \
  -d '{"account":"superadmin","password":"admin123"}' \
  | python -c "import sys,json; print(json.load(sys.stdin)['data']['session'])")

curl -s http://127.0.0.1:8084/admin/api/v1/menus/route -H "jsessionid: $SID" \
  | python -c "import sys,json; d=json.load(sys.stdin); print('code=',d['code'],'分组=',len(d['data']))"
```

**期望**：`code=200`，12 个顶层分组（计算器/产品/销售/采购/仓库/发货/广告/账目/财务/设置/订制/系统），222 个菜单节点。

> 注意登录响应里有两个 session 字段：`data.session` 是**当前有效**的，
> `data.lastloginsession` 是上一次登录的旧值，用错会一直 401。

---

## 八、安全提示

1. `superadmin / admin123`、`admin / admin`、MySQL `root/root`、Redis 无密码，**均为本机开发弱口令**，仅限本机使用。
2. `run/create_superadmin.sql` 内含 salt 与密码哈希，**提交到公开仓库前请确认这是预期的**（哈希不可逆推明文，但明文 `admin123` 已写在本文件里）。
3. 公网/生产环境必须：改强密码 → 换 MySQL root 密码 → 给 Redis 设密码 → 上 HTTPS。

---

相关文档：
- `docs/OPERATION_GUIDE.md` — 通用启动与验收、业务流程
- `docs/ADMIN_ACCOUNT.md` — 账号说明
- `docs/BUSINESS_FLOW_AND_LEARNING_PLAN.md` — 业务流程全景与学习计划
