#!/usr/bin/env python3
"""账号库与配置持久化。遵循 macOS 规范：~/Library/Application Support/MuseSwitcher/data/（支持 MUSE_DATA_DIR 覆盖）。"""
import json, os, hashlib, time, re
from urllib.parse import urlparse

DATA_DIR = os.environ.get("MUSE_DATA_DIR") or os.path.expanduser(
    "~/Library/Application Support/MuseSwitcher/data")
ACCOUNTS = os.path.join(DATA_DIR, "accounts.json")
CONFIG = os.path.join(DATA_DIR, "config.json")
SYNC_META = os.path.join(DATA_DIR, "sync_meta.json")
DEFAULT_COOKIE_DOMAINS = ["muse.ai", "meta.com"]

SITE_INFO = {
    "muse": {
        "label": "Muse",
        "url": "https://muse.ai/",
        "domains": ["muse.ai", "meta.com"],
    },
    "google": {
        "label": "Google",
        "url": "https://gemini.google.com/app",
        "domains": ["google.com", "gemini.google.com", "antigravity.google.com", "antigravity.google", "googleusercontent.com", "gstatic.com"],
    },
    "gemini": {
        "label": "Gemini",
        "url": "https://gemini.google.com/app",
        "domains": ["google.com", "gemini.google.com", "googleusercontent.com", "gstatic.com"],
    },
    "antigravity": {
        "label": "Antigravity",
        "url": "https://antigravity.google.com/",
        "domains": ["google.com", "antigravity.google.com", "antigravity.google", "googleusercontent.com", "gstatic.com"],
    },
    "mail": {
        "label": "Mail",
        "url": "",
        "domains": ["163.com", "126.com", "qq.com", "live.com", "outlook.com", "icloud.com", "google.com"],
    },
}

_MAIL_HOME_RULES = [
    ("mail.google.com", "https://mail.google.com/"),
    ("outlook.live.com", "https://outlook.live.com/mail/"),
    ("outlook.office.com", "https://outlook.office.com/mail/"),
    ("outlook.com", "https://outlook.live.com/mail/"),
    ("live.com", "https://outlook.live.com/mail/"),
    ("mail.163.com", "https://mail.163.com/"),
    ("163.com", "https://mail.163.com/"),
    ("mail.126.com", "https://mail.126.com/"),
    ("126.com", "https://mail.126.com/"),
    ("mail.qq.com", "https://mail.qq.com/"),
    ("qq.com", "https://mail.qq.com/"),
    ("icloud.com", "https://www.icloud.com/mail/"),
    ("mail.proton.me", "https://mail.proton.me/"),
    ("proton.me", "https://mail.proton.me/"),
    ("protonmail.com", "https://mail.proton.me/"),
    ("mail.yahoo.com", "https://mail.yahoo.com/"),
    ("yahoo.com", "https://mail.yahoo.com/"),
    ("google.com", "https://mail.google.com/"),
]

_GOOGLE_DOMAIN_HINTS = {
    "google.com", "gemini.google.com", "antigravity.google.com", "antigravity.google",
}

_NON_GOOGLE_MAIL_HINTS = {
    "live.com", "outlook.com", "outlook.live.com", "outlook.office.com",
    "icloud.com", "163.com", "126.com", "qq.com", "proton.me", "protonmail.com", "yahoo.com",
}


def normalize_site(raw):
    s = (str(raw or "")).strip().lower()
    if s in ("muse", "muse.ai"):
        return "muse"
    if s in ("google", "gemini", "gemini.google.com", "antigravity", "agy", "antigravity.google", "antigravity.google.com"):
        return "google"
    if s in ("mail", "email", "generic", "other"):
        return "mail"
    return ""


def _read_cookie_domains(acc):
    cands = cookie_file_candidates(acc.get("email", ""), acc.get("secret", ""))
    if not cands:
        return []
    try:
        with open(cands[0], "r", encoding="utf-8") as f:
            raw = f.read()
        start = raw.find("[")
        if start < 0:
            return []
        data = json.loads(raw[start:])
        if not isinstance(data, list):
            return []
        domains = []
        seen = set()
        for c in data:
            if not isinstance(c, dict):
                continue
            d = str(c.get("domain") or "").strip().lower().lstrip(".")
            if d and d not in seen:
                seen.add(d)
                domains.append(d)
        return domains
    except Exception:
        return []


def effective_site(acc):
    """解析账号分组：muse / google / mail / blank。"""
    if not isinstance(acc, dict):
        return "muse"
    t = acc.get("type")
    if t == "blank":
        return "blank"
    explicit = normalize_site(acc.get("site"))
    if explicit:
        return explicit
    if t in ("link", "oauth"):
        return "mail"
    if t == "cookie":
        domains = _read_cookie_domains(acc)
        if domains:
            if any(d == "muse.ai" or d.endswith(".muse.ai") for d in domains):
                return "muse"
            if any(d == h or d.endswith("." + h) for d in domains for h in _GOOGLE_DOMAIN_HINTS):
                return "google"
            if any(d == h or d.endswith("." + h) for d in domains for h in _NON_GOOGLE_MAIL_HINTS):
                return "mail"
            return "mail"
    return "muse"


def resolve_home_url(acc, site=None):
    """解析账号默认打开网址。"""
    if not isinstance(acc, dict):
        return SITE_INFO["muse"]["url"]
    custom = str(acc.get("homeUrl") or "").strip()
    if custom:
        return custom if "://" in custom else ("https://" + custom)
    raw_site = str(acc.get("site") or "").strip().lower()
    if raw_site in ("antigravity", "agy", "antigravity.google", "antigravity.google.com"):
        return SITE_INFO["antigravity"]["url"]
    if raw_site in ("gemini", "gemini.google.com"):
        return SITE_INFO["gemini"]["url"]
    s = site or effective_site(acc)
    if s == "blank":
        return ""
    if s == "muse":
        return SITE_INFO["muse"]["url"]
    if s == "google":
        domains = _read_cookie_domains(acc)
        if any(d == "antigravity.google.com" or d == "antigravity.google" or d.endswith(".antigravity.google") for d in domains):
            return SITE_INFO["antigravity"]["url"]
        if any(d == "gemini.google.com" or d.endswith(".gemini.google.com") for d in domains):
            return SITE_INFO["gemini"]["url"]
        return SITE_INFO["google"]["url"]
    if acc.get("type") == "link":
        return str(acc.get("secret") or "").strip()
    domains = _read_cookie_domains(acc)
    for match_dom, target_url in _MAIL_HOME_RULES:
        if any(d == match_dom or d.endswith("." + match_dom) for d in domains):
            return target_url
    return ""


def normalize_google_apps(raw):
    """规范化 Google 子标签列表（仅保留 gemini / antigravity，保序去重）。"""
    if isinstance(raw, str):
        items = re.split(r"[,，;；\s]+", raw)
    elif isinstance(raw, (list, tuple, set)):
        items = list(raw)
    else:
        return []
    out = []
    seen = set()
    for part in items:
        s = str(part or "").strip().lower()
        if s in ("gemini", "gemini.google.com"):
            k = "gemini"
        elif s in ("antigravity", "agy", "antigravity.google", "antigravity.google.com"):
            k = "antigravity"
        else:
            continue
        if k not in seen:
            seen.add(k)
            out.append(k)
    return out


def infer_google_apps(acc):
    """获取或自动推断 Google 账号的细分标签（gemini / antigravity）。"""
    if not isinstance(acc, dict):
        return []
    if "apps" in acc and isinstance(acc.get("apps"), list):
        return normalize_google_apps(acc.get("apps"))
    found = []
    def add(k):
        if k not in found:
            found.append(k)
    raw_site = str(acc.get("site") or "").strip().lower()
    if raw_site in ("gemini", "gemini.google.com"):
        add("gemini")
    elif raw_site in ("antigravity", "agy", "antigravity.google", "antigravity.google.com"):
        add("antigravity")
    home_low = str(acc.get("homeUrl") or "").strip().lower()
    if "gemini.google.com" in home_low:
        add("gemini")
    if "antigravity.google" in home_low:
        add("antigravity")
    domains = _read_cookie_domains(acc)
    if any(d == "gemini.google.com" or d.endswith(".gemini.google.com") for d in domains):
        add("gemini")
    if any(d == "antigravity.google.com" or d == "antigravity.google" or d.endswith(".antigravity.google") for d in domains):
        add("antigravity")
    return found


def enrich_account(acc):
    out = dict(acc)
    site = effective_site(out)
    out["effectiveSite"] = site
    out["resolvedHomeUrl"] = resolve_home_url(out, site=site)
    out["googleApps"] = infer_google_apps(out) if site == "google" else []
    return out


def enrich_accounts(accs):
    return [enrich_account(a) for a in (accs or [])]


def normalize_cookie_domains(raw, fallback_default=True):
    """规范化 cookie 导出域名列表：
    - 支持 list/tuple 或逗号/分号/换行/空白分隔的字符串
    - 支持 '*' / 'all' / '全部' 表示导出全部域名
    - 自动提取 URL 的 hostname、去掉前导 '.'、端口及路径，并保序去重
    """
    items = []
    if isinstance(raw, str):
        items = re.split(r"[,，;；\s]+", raw)
    elif isinstance(raw, (list, tuple, set)):
        for entry in raw:
            if isinstance(entry, str):
                items.extend(re.split(r"[,，;；\s]+", entry))
    result = []
    seen = set()
    for part in items:
        s = (part or "").strip().lower()
        if not s:
            continue
        if s in ("*", "all", "全部"):
            return ["*"]
        if "://" in s:
            host = (urlparse(s).hostname or "").strip().lower()
        else:
            host = s.split("/", 1)[0].split("?", 1)[0].split("#", 1)[0].strip()
            if ":" in host:
                host = host.split(":", 1)[0].strip()
        host = host.lstrip(".")
        if not host or host in seen:
            continue
        seen.add(host)
        result.append(host)
    if not result and fallback_default:
        return list(DEFAULT_COOKIE_DOMAINS)
    return result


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
    cfg = {"KeepAlive": 1, "CookieDomains": list(DEFAULT_COOKIE_DOMAINS)}
    if os.path.exists(CONFIG):
        try:
            with open(CONFIG, "r", encoding="utf-8") as f:
                loaded = json.load(f)
                if isinstance(loaded, dict):
                    cfg.update(loaded)
        except Exception:
            pass
    cfg["CookieDomains"] = normalize_cookie_domains(
        cfg.get("CookieDomains"), fallback_default=True)
    return cfg


def save_config(cfg):
    ensure_data()
    with open(CONFIG, "w", encoding="utf-8") as f:
        json.dump(cfg, f, ensure_ascii=False, indent=2)


def load_sync_meta():
    ensure_data()
    if not os.path.exists(SYNC_META):
        return {"deleted": {}, "lastSyncAt": 0, "orderUpdatedAt": 0}
    try:
        with open(SYNC_META, "r", encoding="utf-8") as f:
            d = json.load(f)
            if isinstance(d, dict):
                deleted = d.get("deleted") if isinstance(d.get("deleted"), dict) else {}
                return {
                    "deleted": {str(k): int(v) for k, v in deleted.items() if isinstance(v, (int, float))},
                    "lastSyncAt": int(d.get("lastSyncAt") or 0),
                    "orderUpdatedAt": int(d.get("orderUpdatedAt") or 0),
                }
    except Exception:
        pass
    return {"deleted": {}, "lastSyncAt": 0, "orderUpdatedAt": 0}


def save_sync_meta(meta):
    ensure_data()
    with open(SYNC_META, "w", encoding="utf-8") as f:
        json.dump(meta, f, ensure_ascii=False, indent=2)


def record_deleted(email, ts=None):
    if not email:
        return
    meta = load_sync_meta()
    meta["deleted"][email] = int(ts if ts is not None else time.time())
    save_sync_meta(meta)


def clear_deleted(email):
    if not email:
        return
    meta = load_sync_meta()
    if email in meta["deleted"]:
        meta["deleted"].pop(email, None)
        save_sync_meta(meta)


def touch_order_updated(ts=None):
    meta = load_sync_meta()
    prev = int(meta.get("orderUpdatedAt") or 0)
    cand = int(ts if ts is not None else time.time())
    meta["orderUpdatedAt"] = max(cand, prev + 1) if ts is None else cand
    save_sync_meta(meta)


def get_device_name():
    """读取本机同步名称（优先 webdav.json 中的自定义 deviceName，其次主机名）。"""
    import platform
    wd_path = os.path.join(DATA_DIR, "webdav.json")
    if os.path.isfile(wd_path):
        try:
            with open(wd_path, "r", encoding="utf-8") as f:
                d = json.load(f)
                dn = str(d.get("deviceName") or "").strip()
                if dn:
                    return dn[:60]
        except Exception:
            pass
    host = (platform.node() or "").split(".")[0].strip()
    return (host or "Mac")[:60]


def space_name(email):
    """每个账号对应一个稳定的 ego task space 名。"""
    return "up_" + hashlib.md5(email.encode("utf-8")).hexdigest()[:10]


def runtime_cookie_path(email):
    """与 Mac 版 Swift AppPaths.runtimeCookiePath 一致的运行态 cookie 文件路径。"""
    safe = "".join(ch if ch.isalnum() or ch in ".-_" else "_" for ch in (email or ""))
    return os.path.join(DATA_DIR, "runtime_cookies", safe + ".txt")


def cookie_file_candidates(email, secret_path=""):
    """按优先级返回存在的 cookie 文件路径：优先 runtime_cookies（最新登录态），再回退源文件 secret。"""
    paths = []
    rt = runtime_cookie_path(email) if email else ""
    for p in (rt, secret_path or ""):
        if not p:
            continue
        norm = os.path.realpath(p)
        if os.path.isfile(p) and all(os.path.realpath(x) != norm for x in paths):
            paths.append(p)
    return paths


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
