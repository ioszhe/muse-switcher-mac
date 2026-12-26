#!/usr/bin/env python3
"""账号库与配置持久化。遵循 macOS 规范：~/Library/Application Support/MuseSwitcher/data/（支持 MUSE_DATA_DIR 覆盖）。"""
import json, os, hashlib, time

DATA_DIR = os.environ.get("MUSE_DATA_DIR") or os.path.expanduser(
    "~/Library/Application Support/MuseSwitcher/data")
ACCOUNTS = os.path.join(DATA_DIR, "accounts.json")
CONFIG = os.path.join(DATA_DIR, "config.json")


def ensure_data():
    os.makedirs(DATA_DIR, exist_ok=True)


def load_accounts():
    ensure_data()
    if not os.path.exists(ACCOUNTS):
        return []
    try:
        with open(ACCOUNTS, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return []


def save_accounts(accs):
    ensure_data()
    with open(ACCOUNTS, "w", encoding="utf-8") as f:
        json.dump(accs, f, ensure_ascii=False, indent=2)


def load_config():
    ensure_data()
    cfg = {"KeepAlive": 1}
    if os.path.exists(CONFIG):
        try:
            with open(CONFIG, "r", encoding="utf-8") as f:
                cfg.update(json.load(f))
        except Exception:
            pass
    return cfg


def save_config(cfg):
    ensure_data()
    with open(CONFIG, "w", encoding="utf-8") as f:
        json.dump(cfg, f, ensure_ascii=False, indent=2)


def space_name(email):
    """每个账号对应一个稳定的 ego task space 名。"""
    return "up_" + hashlib.md5(email.encode("utf-8")).hexdigest()[:10]


def parse_account_line(line):
    """支持四种导入格式：
       邮箱----取码链接
       邮箱----密码----client_id----refresh_token
       邮箱----/path/to/cookie.txt   (Mac 版扩展，直接用 cookie 文件上号)
        /path/to/邮箱.txt            (Mac 版扩展，账号名自动取文件名去扩展名)
    """
    line = line.strip()
    if not line or line.startswith("#"):
        return None
    # 单行 cookie 文件路径：自动从文件名取邮箱（去掉最后一个扩展名）
    if "----" not in line and line.lower().endswith(".txt") and (line.startswith("/") or line.startswith("~")):
        path = os.path.expanduser(line)
        email = os.path.splitext(os.path.basename(path))[0]
        if email:
            return {"email": email, "type": "cookie", "secret": path}
    parts = [p.strip() for p in line.split("----")]
    if len(parts) < 2:
        return None
    email = parts[0]
    if "@" not in email:
        return None
    if len(parts) == 2:
        v = parts[1]
        if v.startswith("/") or v.startswith("~"):
            return {"email": email, "type": "cookie", "secret": os.path.expanduser(v)}
        return {"email": email, "type": "link", "secret": v}
    if len(parts) == 4:
        return {"email": email, "type": "oauth", "password": parts[1],
                "client_id": parts[2], "refresh_token": parts[3]}
    return None


def parse_cookie_file(path):
    """从 cookie 文本文件解析出有效 cookie 数组。"""
    with open(path, "r", encoding="utf-8") as f:
        raw = f.read()
    start = raw.find("[")
    if start < 0:
        raise ValueError("cookie 文件里找不到 JSON 数组")
    data = json.loads(raw[start:])
    now = int(time.time())
    valid = [c for c in data
             if not c.get("expires") or c.get("expires", -1) < 0 or c.get("expires", 0) > now]
    return valid
