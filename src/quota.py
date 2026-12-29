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


_GOOGLE_AUTH_NAMES = {
    "__Secure-1PSID", "__Secure-3PSID", "SID", "SAPISID",
    "__Secure-1PAPISID", "OSID", "__Secure-OSID", "LSID",
}


class _NoAuthRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if newurl and ("accounts.google.com/ServiceLogin" in newurl or "accounts.google.com/v3/signin" in newurl):
            return None
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _google_cookie_header(cookies):
    pairs = []
    for c in cookies:
        dom = str(c.get("domain") or "").lower().lstrip(".")
        if dom and not (dom == "google.com" or dom.endswith(".google.com") or dom == "antigravity.google" or dom.endswith(".antigravity.google")):
            continue
        name = c.get("name")
        val = c.get("value")
        if name and val is not None:
            pairs.append("%s=%s" % (name, val))
    return "; ".join(pairs)


def _google_get(url, cookie_header, timeout=12):
    opener = urllib.request.build_opener(_NoAuthRedirect())
    req = urllib.request.Request(url, headers={
        "Cookie": cookie_header,
        "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8",
        "Sec-Fetch-Site": "none",
        "Sec-Fetch-Mode": "navigate",
        "Sec-Fetch-Dest": "document",
        "User-Agent": (
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
            "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15"
        ),
    }, method="GET")
    try:
        with opener.open(req, timeout=timeout) as resp:
            return resp.status, resp.geturl(), resp.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        loc = e.headers.get("Location", "") if e.headers else ""
        if e.code in (301, 302, 303, 307, 308) and ("accounts.google.com/ServiceLogin" in loc or "accounts.google.com/v3/signin" in loc):
            return 401, loc, ""
        return e.code, url, e.read().decode("utf-8", "replace")
    except Exception as e:
        return -1, url, str(e)


def _strip_scripts_styles(html):
    if not html:
        return ""
    cleaned = re.sub(r"<(script|style|noscript)[^>]*>.*?</\1>", " ", html, flags=re.IGNORECASE | re.DOTALL)
    cleaned = re.sub(r"<[^>]+>", " ", cleaned)
    return re.sub(r"\s+", " ", cleaned)


def _parse_google_tier(text):
    if not text:
        return ""
    patterns = [
        r"Google AI Ultra",
        r"Google AI Pro",
        r"Google AI Plus",
        r"Gemini Advanced",
        r"Team Premium",
        r"Team Standard",
        r"Workspace AI Credits",
    ]
    for pat in patterns:
        m = re.search(pat, text, re.IGNORECASE)
        if m:
            return m.group(0)
    return ""


def _parse_google_credits(text):
    if not text:
        return ""
    m = re.search(r"([\d,]+)\s*(?:AI\s*)?(?:credits|积分)", text, re.IGNORECASE)
    if m:
        return "%s AI 积分" % m.group(1)
    return ""


def _parse_google_usage_text(text):
    """仅从可见纯文本解析 Gemini / Google 用量（支持中英文「当前用量 / 每周限额」），绝不从原始 HTML/CSS 猜百分比。"""
    if not text:
        return None
    cur_used = None
    cur_reset = ""
    week_used = None
    week_reset = ""

    m_cur_zh = re.search(r"当前用量[\s\S]{0,80}?已使用\s*(\d{1,3})\s*%", text)
    if m_cur_zh:
        v = int(m_cur_zh.group(1))
        if 0 <= v <= 100:
            cur_used = v
    else:
        m_cur_en = re.search(r"Current\s+usage[\s\S]{0,80}?(\d{1,3})\s*%\s*used", text, re.IGNORECASE)
        if m_cur_en:
            v = int(m_cur_en.group(1))
            if 0 <= v <= 100:
                cur_used = v

    m_cur_r = re.search(r"当前用量[\s\S]{0,140}?重置时间[：:]\s*([^\n]+)", text)
    if not m_cur_r:
        m_cur_r = re.search(r"Current\s+usage[\s\S]{0,140}?Resets?(?:\s+at)?[：:\s]+([^\n]+)", text, re.IGNORECASE)
    if m_cur_r:
        cur_reset = m_cur_r.group(1).strip()[:40]

    m_wk_zh = re.search(r"每周限额[\s\S]{0,80}?已使用\s*(\d{1,3})\s*%", text)
    if m_wk_zh:
        v = int(m_wk_zh.group(1))
        if 0 <= v <= 100:
            week_used = v
    else:
        m_wk_en = re.search(r"Weekly\s+limit[\s\S]{0,80}?(\d{1,3})\s*%\s*used", text, re.IGNORECASE)
        if m_wk_en:
            v = int(m_wk_en.group(1))
            if 0 <= v <= 100:
                week_used = v

    m_wk_r = re.search(r"每周限额[\s\S]{0,140}?重置时间[：:]\s*([^\n]+)", text)
    if not m_wk_r:
        m_wk_r = re.search(r"Weekly\s+limit[\s\S]{0,140}?Resets?(?:\s+at)?[：:\s]+([^\n]+)", text, re.IGNORECASE)
    if m_wk_r:
        week_reset = m_wk_r.group(1).strip()[:40]

    if cur_used is None and week_used is None:
        return None
    primary_used = cur_used if cur_used is not None else week_used
    percent = max(0, 100 - primary_used)
    parts = []
    if cur_used is not None:
        s = "当前已用 %d%%" % cur_used
        if cur_reset:
            s += "（重置 %s）" % cur_reset
        parts.append(s)
    if week_used is not None:
        s = "每周已用 %d%%" % week_used
        if week_reset:
            s += "（重置 %s）" % week_reset
        parts.append(s)
    extra = ("周剩 %d%%" % max(0, 100 - week_used)) if (cur_used is not None and week_used is not None) else ""
    return {
        "text": "剩 %d%%" % percent,
        "percent": percent,
        "detail": "\n".join(parts),
        "extra": extra,
    }


def fetch_google_quota(cookie_path, apps=None):
    """只读检查 Google 登录态与可见文本中的套餐/AI 积分/用量（不从 CSS/JS 误匹配百分比，不调用内部 POST RPC）。"""
    if not cookie_path or not os.path.isfile(cookie_path):
        return {"ok": False, "error": "无 cookie 文件"}
    try:
        cookies = store.parse_cookie_file(cookie_path)
    except Exception as e:
        return {"ok": False, "error": "读取 cookie 失败: %s" % e}
    if not cookies:
        return {"ok": False, "error": "无有效 cookie"}
    auth_cookies = [c for c in cookies if c.get("name") in _GOOGLE_AUTH_NAMES]
    if not auth_cookies:
        return {"ok": False, "error": "缺少有效 Google 登录 Cookie"}
    cookie_header = _google_cookie_header(cookies)
    if not cookie_header:
        return {"ok": False, "error": "无有效 google.com cookie"}

    app_list = store.normalize_google_apps(apps or [])
    default_plan = " / ".join(
        "AGY" if a == "antigravity" else "Gemini" for a in app_list
    ) or "Google AI"

    plan = ""
    credits = ""
    usage = None
    login_ok = False
    expired_hit = False
    last_err = ""

    urls = ["https://gemini.google.com/usage", "https://one.google.com/ai/activity"]
    for u in urls:
        st, final_url, body = _google_get(u, cookie_header)
        if st == 401 or "accounts.google.com/ServiceLogin" in (final_url or "") or "accounts.google.com/v3/signin" in (final_url or ""):
            expired_hit = True
            continue
        if st == 200:
            login_ok = True
            visible = _strip_scripts_styles(body)
            if not plan:
                plan = _parse_google_tier(visible)
            if not credits:
                credits = _parse_google_credits(visible)
            if not usage:
                usage = _parse_google_usage_text(visible)
            if usage:
                break
        elif st == -1:
            last_err = body

    if not login_ok and expired_hit:
        return {"ok": False, "error": "Google 登录态已失效"}
    if not login_ok:
        return {"ok": False, "error": ("请求失败: %s" % last_err) if last_err else "无法连接 Google 用量页"}

    if usage:
        return {
            "ok": True,
            "source": "google",
            "plan": plan or default_plan,
            "text": usage["text"],
            "percent": usage["percent"],
            "detail": usage["detail"],
            "extra": usage["extra"] or credits,
            "status": "OK",
            "ts": int(time.time()),
        }

    text = credits if credits else (plan if plan else "登录有效")
    detail = "点「Gemini用量」或「刷额度」通过内置页读取实时百分比"
    return {
        "ok": True,
        "source": "google",
        "plan": plan or default_plan,
        "text": text,
        "percent": None,
        "detail": detail,
        "extra": credits if (credits and credits != text) else "",
        "status": "OK",
        "ts": int(time.time()),
    }


def fetch_google_quota_for_account(email, secret_path="", apps=None):
    candidates = store.cookie_file_candidates(email, secret_path)
    if not candidates:
        return {"ok": False, "error": "无 cookie 文件"}
    last_res = None
    for path in candidates:
        res = fetch_google_quota(path, apps=apps)
        if res.get("ok"):
            return res
        last_res = res
        if res.get("error") not in ("Google 登录态已失效", "缺少有效 Google 登录 Cookie", "无有效 cookie", "无有效 google.com cookie", "无 cookie 文件"):
            return res
    return last_res or {"ok": False, "error": "无 cookie 文件"}


def refresh_all():
    accs = store.load_accounts()
    cached = load_cached()
    targets = [
        (a["email"], a.get("secret", ""), store.effective_site(a), store.infer_google_apps(a))
        for a in accs
        if a.get("type") == "cookie" and store.effective_site(a) in ("muse", "google")
    ]

    def one(item):
        email, path, site, apps = item
        if site == "google":
            return email, fetch_google_quota_for_account(email, path, apps=apps)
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
