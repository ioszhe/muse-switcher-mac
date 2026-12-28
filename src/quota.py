#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Muse 额度查询：通过 Next.js server action 读取订阅额度，缓存到 data/quotas.json。"""
import json, os, re, sys, time, urllib.request, urllib.error
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import store

BASE = "https://muse.ai"
DEFAULT_ACTION_ID = "40c985ea28ddf1a46e03882544f090568fddef8571"
ACTION_CACHE = os.path.join(store.DATA_DIR, "quota_action.txt")
QUOTAS_FILE = os.path.join(store.DATA_DIR, "quotas.json")

HEADERS = {
    "Origin": BASE,
    "Referer": BASE + "/",
    "Accept": "text/x-component",
    "Content-Type": "text/plain;charset=UTF-8",
    "Sec-Ch-Ua": '"Chromium";v="136", "Google Chrome";v="136", "Not.A/Brand";v="99"',
    "Sec-Ch-Ua-Mobile": "?0",
    "Sec-Ch-Ua-Platform": '"macOS"',
    "Sec-Fetch-Site": "same-origin",
    "Sec-Fetch-Mode": "cors",
    "Sec-Fetch-Dest": "empty",
    "User-Agent": (
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
        "(KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36"
    ),
}


def _request(url, cookie="", extra=None, data=None, timeout=15, accept=None):
    h = dict(HEADERS)
    if accept:
        h["Accept"] = accept
    if cookie:
        h["Cookie"] = cookie
    if extra:
        h.update(extra)
    req = urllib.request.Request(url, data=data, headers=h,
                                 method="POST" if data is not None else "GET")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, resp.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")
    except Exception as e:
        return -1, str(e)


def load_cached():
    try:
        with open(QUOTAS_FILE, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return {}


def save_cached(quotas):
    store.ensure_data()
    with open(QUOTAS_FILE, "w", encoding="utf-8") as f:
        json.dump(quotas, f, ensure_ascii=False, indent=2)


def _load_action_id():
    try:
        with open(ACTION_CACHE, "r", encoding="utf-8") as f:
            v = f.read().strip()
            if re.fullmatch(r"[0-9a-f]{32,64}", v):
                return v
    except Exception:
        pass
    return DEFAULT_ACTION_ID


def _save_action_id(aid):
    store.ensure_data()
    with open(ACTION_CACHE, "w", encoding="utf-8") as f:
        f.write(aid)


def discover_action_id(cookie):
    """muse 前端改版时从 JS chunk 里重新找 fetchSubscriptionAction 的 id。"""
    st, html = _request(BASE + "/", cookie=cookie, accept="text/html")
    if st != 200:
        return None
    scripts = list(dict.fromkeys(re.findall(r'<script[^>]+src="([^"]+\.js)"', html)))
    pat = re.compile(r'createServerReference\("([0-9a-f]{32,64})"[^)]*?"fetchSubscriptionAction"')
    for sp in scripts[:120]:
        url = BASE + sp if sp.startswith("/") else sp
        st, js = _request(url, cookie=cookie, accept="*/*")
        if st == 200:
            m = pat.search(js)
            if m:
                aid = m.group(1)
                _save_action_id(aid)
                return aid
    return None


def _extract_subscription(body):
    """RSC 流每行形如 1:{...}，找含 subscription.usage 的 JSON 对象。"""
    for line in body.splitlines():
        s = line.strip()
        m = re.match(r"^\d+:", s)
        if m:
            s = s[m.end():]
        if not s.startswith("{"):
            continue
        try:
            val = json.loads(s)
        except Exception:
            continue
        sub = val.get("subscription") if isinstance(val, dict) else None
        if isinstance(sub, dict) and isinstance(sub.get("usage"), dict):
            return sub
    return None


def _format_result(sub):
    u = sub.get("usage") or {}
    state = u.get("state") or ""
    pct_used = u.get("percentUsed")
    status = u.get("quotaStatus") or ""
    tier = (sub.get("tier") or {}).get("name") or ""
    plan = sub.get("usageRowLabel") or tier or "订阅额度"
    if state == "UNLIMITED":
        text = "无限额度"
        percent = None
    elif isinstance(pct_used, (int, float)):
        pct = max(0, min(100, int(round(pct_used))))
        text = sub.get("usageRowValueLabel") or ("%d%% used" % pct)
        percent = max(0, 100 - pct)
    elif status == "DEPLETED":
        text, percent = sub.get("usageRowValueLabel") or "已用尽", 0
    else:
        text = sub.get("usageRowValueLabel") or "额度充足"
        percent = None
    return {
        "ok": True,
        "plan": str(plan),
        "text": str(text),
        "percent": percent,
        "detail": str(sub.get("statusSubtitle") or ""),
        "extra": str(sub.get("topupRowValueLabel") or ""),
        "status": str(status or state),
        "ts": int(time.time()),
    }


def fetch_quota(cookie_path):
    if not cookie_path or not os.path.isfile(cookie_path):
        return {"ok": False, "error": "无 cookie 文件"}
    try:
        cookies = store.parse_cookie_file(cookie_path)
    except Exception as e:
        return {"ok": False, "error": "读取 cookie 失败: %s" % e}
    if not cookies:
        return {"ok": False, "error": "无有效 cookie"}
    muse_cookies = [c for c in cookies if not c.get("domain") or "muse.ai" in str(c.get("domain", "")).lower()]
    if not muse_cookies:
        return {"ok": False, "error": "无有效 muse.ai cookie"}
    cookie = "; ".join("%s=%s" % (c["name"], c["value"]) for c in muse_cookies)
    aid = _load_action_id()
    for attempt in range(3):
        st, body = _request(
            BASE + "/", cookie=cookie,
            extra={"Next-Action": aid},
            data=b'[{"includeAgreement":true}]',
        )
        if st == 200:
            sub = _extract_subscription(body)
            if sub:
                return _format_result(sub)
            return {"ok": False, "error": "额度响应解析失败"}
        if st in (401, 403):
            return {"ok": False, "error": "登录态已失效"}
        if st == 409 and attempt == 0:
            fresh = discover_action_id(cookie)
            if fresh and fresh != aid:
                aid = fresh
                continue
            aid = DEFAULT_ACTION_ID
            continue
        time.sleep(0.4)
    return {"ok": False, "error": "额度请求失败 (HTTP %s)" % st}


def fetch_quota_for_account(email, secret_path=""):
    """优先使用 runtime_cookies 中的最新登录态刷额度，失效或缺失时再回退源文件 secret。"""
    candidates = store.cookie_file_candidates(email, secret_path)
    if not candidates:
        return {"ok": False, "error": "无 cookie 文件"}
    last_res = None
    for path in candidates:
        res = fetch_quota(path)
        if res.get("ok"):
            return res
        last_res = res
        if res.get("error") not in ("登录态已失效", "无有效 cookie", "无有效 muse.ai cookie", "无 cookie 文件"):
            return res
    return last_res or {"ok": False, "error": "无 cookie 文件"}


def refresh_all():
    accs = store.load_accounts()
    cached = load_cached()
    targets = [(a["email"], a.get("secret", "")) for a in accs if a.get("type") == "cookie"]

    def one(item):
        email, path = item
        return email, fetch_quota_for_account(email, path)

    updated, failed = 0, 0
    with ThreadPoolExecutor(max_workers=4) as ex:
        for email, res in ex.map(one, targets):
            if res.get("ok"):
                cached[email] = res
                updated += 1
            else:
                failed += 1
    save_cached(cached)
    return {"ok": True, "quotas": cached, "updated": updated, "failed": failed}
