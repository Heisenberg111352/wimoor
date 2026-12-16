import json, urllib.request, urllib.parse, os, re

NACOS = os.environ.get("WIMOOR_NACOS_URL", "http://127.0.0.1:8848/nacos")
GROUP = "DEFAULT_GROUP"
# 相对脚本定位仓库根，换机器不用改路径
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "init-config", "nacos", "DEFAULT_GROUP")

MYSQL_HOST = os.environ.get("WIMOOR_MYSQL_HOST", "127.0.0.1")
MYSQL_USER = os.environ.get("WIMOOR_MYSQL_USER", "root")
MYSQL_PWD = os.environ.get("WIMOOR_MYSQL_PWD", "root")
REDIS_PWD = os.environ.get("WIMOOR_REDIS_PWD", "")

def post(path, params):
    data = urllib.parse.urlencode(params).encode()
    req = urllib.request.Request(NACOS + path, data=data, method="POST")
    with urllib.request.urlopen(req) as r:
        return r.read().decode()

def publish(data_id, content, ctype="properties"):
    try:
        res = post("/v1/cs/configs", {"dataId": data_id, "group": GROUP,
                                      "content": content, "type": ctype})
        print(f"[OK] {data_id} ({ctype}) -> {res}")
    except Exception as e:
        print(f"[FAIL] {data_id}: {e}")

def read(name):
    with open(os.path.join(SRC, name), encoding="utf-8") as f:
        return f.read()

# 1. 公共配置：修正 mysql / redis 密码
common = read("wimoor-common")
common = re.sub(r"^redis\.password=.*$", "redis.password=" + REDIS_PWD, common, flags=re.M)
common = re.sub(r"^mysql\.password=.*$", "mysql.password=" + MYSQL_PWD, common, flags=re.M)
common = re.sub(r"^mysql\.username=.*$", "mysql.username=" + MYSQL_USER, common, flags=re.M)
# 本机 localhost 会走 named pipe，单次连接 2.2s，连接池初始化极慢；改为 127.0.0.1
common = re.sub(r"^mysql\.host=.*$", "mysql.host=" + MYSQL_HOST, common, flags=re.M)

# 2. 扩展公共配置
ext = read("wimoor-commom-ext")

# 发布公共配置（多个 dataId 变体，兼容不同读取方式）
for did in ["wimoor-common", "wimoor-common.properties"]:
    publish(did, common, "properties")
for did in ["wimoor-commom-ext", "wimoor-commom-ext.properties"]:
    publish(did, ext, "properties")

# 3. 各服务私有配置
yaml_services = ["wimoor-gateway", "wimoor-amazon", "wimoor-erp",
                 "wimoor-data", "wimoor-finance", "wimoor-gen", "wimoor-quote"]
prop_services = ["wimoor-admin", "wimoor-amazon-adv"]

for name in yaml_services:
    c = read(name)
    publish(name + ".yaml", c, "yaml")
    publish(name + ".yml", c, "yaml")

for name in prop_services:
    c = read(name)
    publish(name + ".Properties", c, "properties")
    publish(name + ".properties", c, "properties")
    publish(name, c, "properties")

print("DONE")
