import json, urllib.request, urllib.parse, os, re

NACOS = "http://127.0.0.1:8848/nacos"
GROUP = "DEFAULT_GROUP"
SRC = r"D:/code/project/wimoor/init-config/nacos/DEFAULT_GROUP"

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
common = re.sub(r"^redis\.password=.*$", "redis.password=", common, flags=re.M)
common = re.sub(r"^mysql\.password=.*$", "mysql.password=root", common, flags=re.M)
common = re.sub(r"^mysql\.username=.*$", "mysql.username=root", common, flags=re.M)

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
