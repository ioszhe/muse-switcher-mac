#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""上号器后端 CLI：SwiftUI 前端通过 Process 调用，输入 JSON 参数，输出 JSON 结果。
用法: python3 backend.py <command> [json-args]
"""
import os, sys, json, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import store, ego_bridge, quota

MUSE_URL = "https://muse.ai/"


def out(obj):
    if isinstance(obj, dict) and isinstance(obj.get("accounts"), list):
        obj = dict(obj)
        obj["accounts"] = store.enrich_accounts(obj["accounts"])
    print(json.dumps(obj, ensure_ascii=False))


def cmd_load(args):
    out({"ok": True, "accounts": store.load_accounts(),
         "config": store.load_config(), "quotas": quota.load_cached()})


def cmd_import(args):
    added = 0
    now = int(time.time())
    accs = store.load_accounts()
    forced_site = store.normalize_site(args.get("site"))
    for line in args.get("lines", []):
        a = store.parse_account_line(line)
        if not a:
            continue
        if any(x["email"] == a["email"] for x in accs):
            continue
        a["profileId"] = ""
        a["lastUsed"] = 0
        a["updatedAt"] = now
        a["createdBy"] = store.get_device_name()
        if forced_site:
            a["site"] = forced_site
        store.clear_deleted(a["email"])
        accs.append(a)
        added += 1
    store.save_accounts(accs)
    out({"ok": True, "accounts": accs, "added": added})


def cmd_delete(args):
    email = args["email"]
    accs = store.load_accounts()
    target = next((a for a in accs if a["email"] == email), None)
    accs = [a for a in accs if a["email"] != email]
    ego_bridge.close_space(store.space_name(email))
    store.save_accounts(accs)
    if target and target.get("type") != "blank":
        store.record_deleted(email)
    out({"ok": True, "accounts": accs})


def cmd_add_blank(args):
    """新建一个空账号条目，供空白隔离页在左侧列表中管理。"""
    import uuid
    accs = store.load_accounts()
    n = sum(1 for a in accs if a.get("type") == "blank") + 1
    email = "blank_%s" % uuid.uuid4().hex[:8]
    accs.append({"email": email, "type": "blank", "secret": "",
                 "profileId": "", "lastUsed": 0, "name": "空白页 %d" % n})
    store.save_accounts(accs)
    out({"ok": True, "accounts": accs, "email": email})


def cmd_set_ka(args):
    cfg = store.load_config()
    cfg["KeepAlive"] = int(args["keepAlive"])
    store.save_config(cfg)
    out({"ok": True, "config": cfg})


def cmd_set_cookie_domains(args):
    domains = store.normalize_cookie_domains(args.get("domains"), fallback_default=False)
    if not domains:
        out({"ok": False, "error": "请至少填写一个域名，或填 * 表示全部域名"})
        return
    cfg = store.load_config()
    cfg["CookieDomains"] = domains
    store.save_config(cfg)
    out({"ok": True, "config": cfg, "domains": domains})


def cmd_list_profiles(args):
    r = ego_bridge.list_profiles()
    out(r)


def cmd_sync_profiles(args):
    r = ego_bridge.list_profiles()
    accs = store.load_accounts()
    if r.get("ok"):
        m = {p["name"]: p["id"] for p in r["profiles"]}
        for a in accs:
            if a["email"] in m:
                a["profileId"] = m[a["email"]]
        store.save_accounts(accs)
    out({"ok": r.get("ok"), "accounts": accs, "count": len(r.get("profiles", []))})


def _safe_key(email):
    return "".join(ch if (ch.isalnum() or ch in ".-_") else "_" for ch in email)


def _merge_device_id(email, device_id):
    if not device_id:
        return False
    d = os.path.join(store.DATA_DIR, "webdata", _safe_key(email))
    os.makedirs(d, exist_ok=True)
    path = os.path.join(d, "localStorage.json")
    data = {}
    if os.path.exists(path):
        try:
            with open(path, "r", encoding="utf-8") as f:
                loaded = json.load(f)
                if isinstance(loaded, dict):
                    data = loaded
        except Exception:
            data = {}
    if data.get("hatch:debug:device-id") == device_id:
        return False
    data["hatch:debug:device-id"] = device_id
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False)
    return True


def cmd_sync(args):
    """扫描 ego 已登录指定目标（muse / gemini / antigravity）的 profile，导出真实 cookie 存 txt，合并进账号库（type=cookie）。
    gemini / antigravity 统一归入 google 分组，并记录对应的 default homeUrl。
    仅 muse 会同步 hatch:debug:device-id 到 data/webdata/<账号>/localStorage.json。"""
    ids = args.get("profileIds")
    if not ids and args.get("profileId"):
        ids = [args["profileId"]]
    raw_site = str(args.get("site") or "muse").strip().lower()
    if raw_site in ("antigravity", "agy", "antigravity.google", "antigravity.google.com"):
        probe_site, group_site, home_url = "antigravity", "google", store.SITE_INFO["antigravity"]["url"]
    elif raw_site in ("gemini", "gemini.google.com", "google"):
        probe_site, group_site, home_url = "gemini", "google", store.SITE_INFO["gemini"]["url"]
    else:
        probe_site, group_site, home_url = "muse", "muse", ""
    if "domains" in args:
        domains = store.normalize_cookie_domains(args.get("domains"), fallback_default=False)
        if not domains:
            domains = list(store.SITE_INFO[probe_site]["domains"])
    else:
        cfg_domains = store.load_config().get("CookieDomains", store.DEFAULT_COOKIE_DOMAINS)
        domains = cfg_domains if probe_site == "muse" else list(store.SITE_INFO[probe_site]["domains"])
    r = ego_bridge.sync_profiles(ids or None, site=probe_site)
    if not r.get("ok"):
        out(r)
        return
    accs = store.load_accounts()
    added, updated, cookie_fail, id_synced = 0, 0, 0, 0
    synced_emails = []
    synced_device_ids = {}
    try:
        import cookie_export
        ak = cookie_export.aes_key() if cookie_export.AES else None
    except Exception:
        ak = None
    for pr in r.get("profiles", []):
        if not pr.get("loginOk"):
            continue
        email = pr["name"]
        pid = pr["id"]
        dev_id = (pr.get("deviceId") or "").strip() if probe_site == "muse" else ""
        if dev_id:
            if _merge_device_id(email, dev_id):
                id_synced += 1
            synced_device_ids[email] = dev_id
        cookie_path = None
        if ak:
            try:
                cs = cookie_export.export_cookies(pid, ak, domains=domains)
                if cs:
                    cookie_path = cookie_export.save_cookies(email, cs, store.DATA_DIR)
            except Exception:
                pass
        if not cookie_path:
            cookie_fail += 1
        existing = next((a for a in accs if a["email"] == email), None)
        if existing:
            if cookie_path:
                existing["type"] = "cookie"
                existing["secret"] = cookie_path
                existing["profileId"] = pid
                existing["site"] = group_site
                if probe_site in ("gemini", "antigravity"):
                    cur_apps = store.infer_google_apps(existing)
                    if probe_site not in cur_apps:
                        cur_apps.append(probe_site)
                    existing["apps"] = cur_apps
                if home_url:
                    existing["homeUrl"] = home_url
                updated += 1
                synced_emails.append(email)
            continue
        rec = {"email": email, "type": "cookie" if cookie_path else "profile",
               "secret": cookie_path or pid, "profileId": pid,
               "site": group_site, "lastUsed": 0, "updatedAt": int(time.time()),
               "createdBy": store.get_device_name()}
        if probe_site in ("gemini", "antigravity"):
            rec["apps"] = [probe_site]
        if home_url:
            rec["homeUrl"] = home_url
        accs.append(rec)
        added += 1
        if cookie_path:
            synced_emails.append(email)
    store.save_accounts(accs)
    r["added"] = added
    r["updated"] = updated
    r["cookie_fail"] = cookie_fail
    r["id_synced"] = id_synced
    r["syncedEmails"] = synced_emails
    r["syncedDeviceIds"] = synced_device_ids
    r["domains"] = domains
    r["site"] = group_site
    r["accounts"] = accs
    out(r)


def cmd_export_profiles(args):
    """按配置域名直接从 ego 磁盘 SQLite 导出所选 profile 的 cookie（不探测 muse.ai 登录态）。"""
    ids = args.get("profileIds") or []
    if not ids and args.get("profileId"):
        ids = [args["profileId"]]
    ids = [str(x) for x in ids if x]
    if not ids:
        out({"ok": False, "error": "未选择 profile"})
        return
    if "domains" in args:
        domains = store.normalize_cookie_domains(args.get("domains"), fallback_default=False)
        if not domains:
            out({"ok": False, "error": "请至少填写一个域名，或填 * 表示全部域名"})
            return
    else:
        domains = store.load_config().get("CookieDomains", store.DEFAULT_COOKIE_DOMAINS)
    out_dir = (args.get("outputDir") or "").strip()
    if out_dir:
        out_dir = os.path.expanduser(out_dir)
    else:
        out_dir = os.path.join(store.DATA_DIR, "cookies")
    os.makedirs(out_dir, exist_ok=True)
    r = ego_bridge.list_profiles()
    if not r.get("ok"):
        out(r)
        return
    by_id = {p["id"]: p["name"] for p in r.get("profiles", [])}
    try:
        import cookie_export
        ak = cookie_export.aes_key() if cookie_export.AES else None
    except Exception as e:
        out({"ok": False, "error": "读取 ego 解密密钥失败: %s" % e})
        return
    if not ak:
        out({"ok": False, "error": "缺少 pycryptodome 或无法获取 ego safe storage 密钥"})
        return
    results = []
    total_cookies = 0
    ok_count = 0
    for pid in ids:
        name = by_id.get(pid) or pid
        try:
            cs = cookie_export.export_cookies(pid, ak, domains=domains)
            if not cs:
                results.append({"id": pid, "name": name, "ok": False, "count": 0, "error": "无匹配域名 cookie"})
                continue
            path = cookie_export.save_cookies_to_dir(name, cs, out_dir)
            total_cookies += len(cs)
            ok_count += 1
            results.append({"id": pid, "name": name, "ok": True, "count": len(cs), "path": path})
        except Exception as e:
            results.append({"id": pid, "name": name, "ok": False, "count": 0, "error": str(e)})
    out({
        "ok": True,
        "outputDir": out_dir,
        "domains": domains,
        "exported": ok_count,
        "total": len(ids),
        "totalCookies": total_cookies,
        "results": results,
    })


def _read_device_id(email):
    path = os.path.join(store.DATA_DIR, "webdata", _safe_key(email), "localStorage.json")
    if not os.path.isfile(path):
        return ""
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, dict):
            return str(data.get("hatch:debug:device-id") or "").strip()
    except Exception:
        pass
    return ""


def _resolve_ego_profile(acc, email):
    if acc["type"] == "profile":
        return acc.get("profileId") or acc["secret"], None
    pr = ego_bridge.ensure_profile(email)
    if not pr.get("ok"):
        return None, pr
    pid = pr["profile"]["id"]
    acc["profileId"] = pid
    return pid, None


def cmd_open(args):
    email = args["email"]
    accs = store.load_accounts()
    acc = next((a for a in accs if a["email"] == email), None)
    if not acc:
        out({"ok": False, "error": "账号不存在"})
        return
    pid, err = _resolve_ego_profile(acc, email)
    if err:
        out(err)
        return
    site = store.effective_site(acc)
    if site == "blank":
        site = "mail"
    home_url = store.resolve_home_url(acc, site=site)
    ego_site = site
    if site == "google":
        low = (home_url or "").lower()
        ego_site = "antigravity" if "antigravity.google" in low else ("gemini" if "gemini.google.com" in low else "google")
    cookies, link = None, None
    if acc["type"] == "cookie":
        cands = store.cookie_file_candidates(email, acc.get("secret", ""))
        if not cands:
            out({"ok": False, "error": "找不到 cookie 文件"})
            return
        try:
            cookies = store.parse_cookie_file(cands[0])
        except Exception as e:
            out({"ok": False, "error": "读取 cookie 失败: %s" % e})
            return
        link = home_url or None
    elif acc["type"] == "link":
        link = acc["secret"]
    elif acc["type"] == "oauth":
        link = home_url or MUSE_URL
    device_id = _read_device_id(email) if site == "muse" else ""
    r = ego_bridge.open_account(
        store.space_name(email), pid,
        cookies=cookies, link=link, keep=True,
        device_id=device_id, keep_mode="all", site=ego_site
    )
    if r.get("ok"):
        acc["lastUsed"] = int(time.time())
        store.save_accounts(accs)
    r["accounts"] = accs
    out(r)


def cmd_close_all(args):
    accs = store.load_accounts()
    for a in accs:
        if a.get("profileId"):
            ego_bridge.close_space(store.space_name(a["email"]))
            a["lastUsed"] = 0
    store.save_accounts(accs)
    out({"ok": True, "accounts": accs})


def cmd_touch(args):
    """内部 WebView 上号后更新 lastUsed，并按 KeepAlive 淘汰，返回仍保活的邮箱。"""
    email = args["email"]
    accs = store.load_accounts()
    for a in accs:
        if a["email"] == email:
            a["lastUsed"] = int(time.time())
    ka = store.load_config().get("KeepAlive", 1)
    active = sorted([a for a in accs if a.get("lastUsed", 0)],
                    key=lambda a: a["lastUsed"], reverse=True)
    kept = active if ka == 0 else active[:max(ka, 1)]
    kept_emails = {a["email"] for a in kept}
    for a in accs:
        if a["email"] not in kept_emails:
            a["lastUsed"] = 0
    store.save_accounts(accs)
    out({"ok": True, "accounts": accs, "active": sorted(kept_emails), "keepAlive": ka})


def cmd_space_name(args):
    out({"ok": True, "name": store.space_name(args["email"])})


def cmd_rename(args):
    email = args["email"]
    name = (args.get("name") or "").strip()[:80]
    accs = store.load_accounts()
    for a in accs:
        if a["email"] == email:
            if name:
                a["name"] = name
            else:
                a.pop("name", None)
            a["updatedAt"] = int(time.time())
    store.save_accounts(accs)
    out({"ok": True, "accounts": accs})


def cmd_set_created_by(args):
    email = (args.get("email") or "").strip()
    created_by = (args.get("createdBy") or "").strip()[:60]
    if not email:
        out({"ok": False, "error": "账号不能为空"})
        return
    accs = store.load_accounts()
    target = next((a for a in accs if a["email"] == email), None)
    if not target:
        out({"ok": False, "error": "账号不存在"})
        return
    if created_by:
        target["createdBy"] = created_by
    else:
        target.pop("createdBy", None)
    target["updatedAt"] = int(time.time())
    store.save_accounts(accs)
    out({"ok": True, "accounts": accs, "createdBy": created_by})


def cmd_set_proxy(args):
    email = (args.get("email") or "").strip()
    proxy = (args.get("proxy") or "").strip()[:300]
    if not email:
        out({"ok": False, "error": "账号不能为空"})
        return
    accs = store.load_accounts()
    target = next((a for a in accs if a["email"] == email), None)
    if not target:
        out({"ok": False, "error": "账号不存在"})
        return
    if proxy:
        target["proxy"] = proxy
    else:
        target.pop("proxy", None)
    target["updatedAt"] = int(time.time())
    store.save_accounts(accs)
    out({"ok": True, "accounts": accs, "proxy": proxy})


def cmd_backfill_created_by(args):
    dev_name = (args.get("deviceName") or "").strip()[:60] or store.get_device_name()
    accs = store.load_accounts()
    now_ts = int(time.time())
    count = 0
    for a in accs:
        if a.get("type") == "blank":
            continue
        if not (a.get("createdBy") or "").strip():
            a["createdBy"] = dev_name
            a["updatedAt"] = now_ts
            count += 1
    if count > 0:
        store.save_accounts(accs)
    out({"ok": True, "accounts": accs, "count": count, "deviceName": dev_name})


def cmd_set_site(args):
    email = (args.get("email") or "").strip()
    site = store.normalize_site(args.get("site"))
    if not email or not site:
        out({"ok": False, "error": "无效的账号或分组"})
        return
    accs = store.load_accounts()
    target = next((a for a in accs if a["email"] == email), None)
    if not target:
        out({"ok": False, "error": "账号不存在"})
        return
    target["site"] = site
    if "apps" in args:
        if site == "google":
            target["apps"] = store.normalize_google_apps(args.get("apps"))
        else:
            target.pop("apps", None)
    elif site != "google":
        target.pop("apps", None)
    if "homeUrl" in args:
        home_url = (args.get("homeUrl") or "").strip()
        if home_url:
            target["homeUrl"] = home_url if "://" in home_url else ("https://" + home_url)
        else:
            target.pop("homeUrl", None)
    target["updatedAt"] = int(time.time())
    store.save_accounts(accs)
    out({"ok": True, "accounts": accs, "site": site})


def cmd_duplicate(args):
    """复制已有账号（含最新 Cookie 副本，创建独立新账号条目，插入在原账号后面）。"""
    import shutil
    src_email = (args.get("email") or "").strip()
    if not src_email:
        out({"ok": False, "error": "原账号不能为空"})
        return
    accs = store.load_accounts()
    src_idx = next((i for i, a in enumerate(accs) if a["email"] == src_email), -1)
    if src_idx < 0:
        out({"ok": False, "error": "原账号不存在"})
        return
    src = accs[src_idx]
    if src.get("type") == "blank":
        out({"ok": False, "error": "空白页不支持复制，请直接点「空白隔离页」新建"})
        return

    new_email = (args.get("newEmail") or "").strip()
    if not new_email:
        base = src_email + "_copy"
        cand = base
        n = 2
        existing_low = {a["email"].lower() for a in accs}
        while cand.lower() in existing_low:
            cand = "%s%d" % (base, n)
            n += 1
        new_email = cand
    if any(a["email"].lower() == new_email.lower() for a in accs):
        out({"ok": False, "error": "账号标识已存在: %s" % new_email})
        return

    src_site = store.effective_site(src)
    site = store.normalize_site(args.get("site")) or (src_site if src_site != "blank" else "mail")
    new_name = (args.get("name") or "").strip()[:80]
    if not new_name:
        base_name = (src.get("name") or src_email).strip()
        new_name = ("%s 副本" % base_name)[:80]

    new_secret = src.get("secret", "")
    if src.get("type") == "cookie":
        cookies_dir = os.path.join(store.DATA_DIR, "cookies")
        rt_dir = os.path.join(store.DATA_DIR, "runtime_cookies")
        os.makedirs(cookies_dir, exist_ok=True)
        os.makedirs(rt_dir, exist_ok=True)
        safe_new = "".join(ch if ch.isalnum() or ch in "@._-" else "_" for ch in new_email)
        new_secret = os.path.join(cookies_dir, safe_new + ".txt")
        new_rt = store.runtime_cookie_path(new_email)
        cands = store.cookie_file_candidates(src_email, src.get("secret", ""))
        if cands:
            shutil.copy2(cands[0], new_secret)
            shutil.copy2(cands[0], new_rt)
        else:
            with open(new_secret, "w", encoding="utf-8") as f:
                f.write("[]")
            with open(new_rt, "w", encoding="utf-8") as f:
                f.write("[]")

    if site == "muse":
        old_ls = os.path.join(store.DATA_DIR, "webdata", _safe_key(src_email), "localStorage.json")
        if os.path.isfile(old_ls):
            new_wd = os.path.join(store.DATA_DIR, "webdata", _safe_key(new_email))
            os.makedirs(new_wd, exist_ok=True)
            shutil.copy2(old_ls, os.path.join(new_wd, "localStorage.json"))

    new_acc = {
        "email": new_email,
        "type": src.get("type", "cookie"),
        "secret": new_secret,
        "profileId": "",
        "lastUsed": 0,
        "updatedAt": int(time.time()),
        "name": new_name,
        "createdBy": store.get_device_name(),
        "site": site,
    }
    if site == "google":
        if "apps" in args:
            new_acc["apps"] = store.normalize_google_apps(args.get("apps"))
        else:
            new_acc["apps"] = store.infer_google_apps(src)
    if "homeUrl" in args:
        hu = (args.get("homeUrl") or "").strip()
        if hu:
            new_acc["homeUrl"] = hu if "://" in hu else ("https://" + hu)
    elif src.get("homeUrl"):
        new_acc["homeUrl"] = src["homeUrl"]
    if src.get("proxy"):
        new_acc["proxy"] = str(src["proxy"]).strip()[:300]

    store.clear_deleted(new_email)
    accs.insert(src_idx + 1, new_acc)
    store.save_accounts(accs)
    out({"ok": True, "accounts": accs, "email": new_email, "secret": new_secret})


def cmd_promote_blank(args):
    """将空白隔离页绑定邮箱并转为普通持久化 cookie 账号（保留列表顺序）。"""
    old_email = (args.get("oldEmail") or "").strip()
    new_email = (args.get("newEmail") or "").strip()
    name = (args.get("name") or "").strip()[:80]
    secret_path = (args.get("secret") or "").strip()
    site = store.normalize_site(args.get("site"))
    home_url = (args.get("homeUrl") or "").strip()
    if not old_email or not new_email:
        out({"ok": False, "error": "邮箱不能为空"})
        return
    accs = store.load_accounts()
    target = next((a for a in accs if a["email"] == old_email), None)
    if not target:
        out({"ok": False, "error": "原空白账号不存在"})
        return
    if target.get("type") != "blank":
        out({"ok": False, "error": "仅支持转换空白隔离页"})
        return
    if any(a["email"].lower() == new_email.lower() and a["email"] != old_email for a in accs):
        out({"ok": False, "error": "邮箱已存在: %s" % new_email})
        return
    if not secret_path:
        cookies_dir = os.path.join(store.DATA_DIR, "cookies")
        os.makedirs(cookies_dir, exist_ok=True)
        safe = "".join(ch if ch.isalnum() or ch in "@._-" else "_" for ch in new_email)
        secret_path = os.path.join(cookies_dir, safe + ".txt")
    if not os.path.exists(secret_path):
        os.makedirs(os.path.dirname(secret_path), exist_ok=True)
        with open(secret_path, "w", encoding="utf-8") as f:
            f.write("[]")
    target["email"] = new_email
    target["type"] = "cookie"
    target["secret"] = secret_path
    target["profileId"] = ""
    target["lastUsed"] = int(time.time())
    target["updatedAt"] = int(time.time())
    if not target.get("createdBy"):
        target["createdBy"] = store.get_device_name()
    if site:
        target["site"] = site
    if "apps" in args and site == "google":
        target["apps"] = store.normalize_google_apps(args.get("apps"))
    if home_url:
        target["homeUrl"] = home_url if "://" in home_url else ("https://" + home_url)
    elif "homeUrl" in target:
        target.pop("homeUrl", None)
    if name:
        target["name"] = name
    elif (target.get("name") or "").startswith("空白页 "):
        target.pop("name", None)
    store.clear_deleted(new_email)
    store.save_accounts(accs)
    out({"ok": True, "accounts": accs, "email": new_email, "secret": secret_path})


def cmd_rename_email(args):
    """修改已有账号的邮箱（账号标识），并同步迁移额度缓存 key。"""
    old_email = (args.get("oldEmail") or "").strip()
    new_email = (args.get("newEmail") or "").strip()
    secret_path = (args.get("secret") or "").strip()
    if not old_email or not new_email:
        out({"ok": False, "error": "邮箱不能为空"})
        return
    accs = store.load_accounts()
    target = next((a for a in accs if a["email"] == old_email), None)
    if not target:
        out({"ok": False, "error": "账号不存在"})
        return
    if any(a["email"].lower() == new_email.lower() and a["email"] != old_email for a in accs):
        out({"ok": False, "error": "邮箱已存在: %s" % new_email})
        return
    target["email"] = new_email
    target["updatedAt"] = int(time.time())
    if secret_path:
        target["secret"] = secret_path
    store.save_accounts(accs)
    if old_email != new_email:
        store.record_deleted(old_email)
        store.clear_deleted(new_email)
    cached = quota.load_cached()
    if old_email in cached and old_email != new_email:
        cached[new_email] = cached.pop(old_email)
        quota.save_cached(cached)
    out({"ok": True, "accounts": accs, "quotas": cached, "email": new_email})


def cmd_quota(args):
    """刷新单个账号额度并写缓存。支持 Muse 与 Google（Gemini / Antigravity）。"""
    email = args.get("email")
    accs = store.load_accounts()
    acc = next((a for a in accs if a["email"] == email and a.get("type") == "cookie"), None)
    if not acc:
        out({"ok": False, "error": "账号无 cookie 文件"})
        return
    site = store.effective_site(acc)
    if site not in ("muse", "google"):
        out({"ok": False, "error": "该分组不支持额度查询"})
        return
    cached = quota.load_cached()
    if site == "google":
        res = quota.fetch_google_quota_for_account(
            email, acc.get("secret", ""), apps=store.infer_google_apps(acc)
        )
    else:
        res = quota.fetch_quota_for_account(email, acc.get("secret", ""))
    if res.get("ok"):
        cached[email] = res
        quota.save_cached(cached)
    out({"ok": True, "quota": res, "quotas": cached})


def cmd_set_quota(args):
    """保存手动记录或前端 WebView 实时读取到的额度信息。"""
    email = (args.get("email") or "").strip()
    if not email:
        out({"ok": False, "error": "账号不能为空"})
        return
    q = args.get("quota") or {}
    if not isinstance(q, dict):
        out({"ok": False, "error": "无效的额度数据"})
        return
    pct = q.get("percent")
    if isinstance(pct, (int, float)):
        pct = max(0, min(100, int(round(pct))))
    else:
        pct = None
    cached = quota.load_cached()
    entry = {
        "ok": True,
        "source": str(q.get("source") or "manual"),
        "plan": str(q.get("plan") or "").strip()[:60],
        "text": str(q.get("text") or "").strip()[:120],
        "percent": pct,
        "detail": str(q.get("detail") or "").strip()[:200],
        "extra": str(q.get("extra") or "").strip()[:200],
        "status": str(q.get("status") or "OK"),
        "ts": int(time.time()),
    }
    cached[email] = entry
    quota.save_cached(cached)
    out({"ok": True, "quota": entry, "quotas": cached})


def cmd_refresh_quotas(args):
    """并发刷新全部 cookie 账号额度并写缓存。"""
    out(quota.refresh_all())


def cmd_reorder(args):
    """按指定邮箱顺序持久化账号列表，并记录顺序更新时间用于同步。"""
    accs = store.load_accounts()
    emails = args.get("emails") or []
    by_email = {a["email"]: a for a in accs}
    ordered = [by_email[e] for e in emails if e in by_email]
    seen = set(emails)
    ordered += [a for a in accs if a["email"] not in seen]
    store.save_accounts(ordered)
    store.touch_order_updated()
    out({"ok": True, "accounts": ordered})


def _safe_source_cookie_path(email):
    cookies_dir = os.path.join(store.DATA_DIR, "cookies")
    os.makedirs(cookies_dir, exist_ok=True)
    safe = "".join(ch if ch.isalnum() or ch in "@._-" else "_" for ch in (email or ""))
    return os.path.join(cookies_dir, (safe or "acct") + ".txt")


def _read_cookie_array_any(path):
    if not path or not os.path.isfile(path):
        return []
    try:
        with open(path, "r", encoding="utf-8") as f:
            raw = f.read()
        start = raw.find("[")
        end = raw.rfind("]")
        if start < 0 or end <= start:
            return []
        arr = json.loads(raw[start:end + 1])
        return arr if isinstance(arr, list) else []
    except Exception:
        return []


def _normalize_sync_cookie(c):
    if not isinstance(c, dict):
        return None
    name = str(c.get("name") or "").strip()
    if not name:
        return None
    exp = c.get("expires")
    if exp is None:
        exp = c.get("expirationDate", -1)
    try:
        exp_val = float(exp) if exp is not None else -1.0
    except Exception:
        exp_val = -1.0
    domain = str(c.get("domain") or "muse.ai").strip() or "muse.ai"
    path = str(c.get("path") or "/").strip() or "/"
    out_c = {
        "name": name,
        "value": str(c.get("value") or ""),
        "domain": domain,
        "path": path,
        "expires": exp_val,
        "httpOnly": bool(c.get("httpOnly", False)),
        "secure": bool(c.get("secure", False)),
    }
    ss = c.get("sameSite")
    if isinstance(ss, str) and ss.strip() and ss.strip().lower() != "null":
        out_c["sameSite"] = ss.strip()
    return out_c


def _write_cookie_array(path, cookies):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    sorted_c = sorted(cookies, key=lambda x: (str(x.get("domain") or "").lower(), str(x.get("name") or "").lower()))
    with open(path, "w", encoding="utf-8") as f:
        json.dump(sorted_c, f, ensure_ascii=False, indent=2)


def _load_local_storage_dict(email):
    ls_path = os.path.join(store.DATA_DIR, "webdata", _safe_key(email), "localStorage.json")
    if not os.path.isfile(ls_path):
        return {}
    try:
        with open(ls_path, "r", encoding="utf-8") as f:
            d = json.load(f)
            return d if isinstance(d, dict) else {}
    except Exception:
        return {}


def _save_local_storage_dict(email, d):
    if not isinstance(d, dict) or not d:
        return
    wd = os.path.join(store.DATA_DIR, "webdata", _safe_key(email))
    os.makedirs(wd, exist_ok=True)
    with open(os.path.join(wd, "localStorage.json"), "w", encoding="utf-8") as f:
        json.dump(d, f, ensure_ascii=False, indent=2)


def _build_sync_manifest(bump_order=False):
    now = int(time.time())
    accs = store.load_accounts()
    cfg = store.load_config()
    quotas = quota.load_cached()
    meta = store.load_sync_meta()
    order_ts = int(meta.get("orderUpdatedAt") or 0)
    if bump_order or order_ts <= 0:
        order_ts = now
        meta["orderUpdatedAt"] = order_ts
        store.save_sync_meta(meta)
    entries = []
    order = []
    for a in accs:
        email = (a.get("email") or "").strip()
        atype = a.get("type") or "cookie"
        if not email or atype == "blank":
            continue
        order.append(email)
        eff_site = store.effective_site(a)
        item = {
            "email": email,
            "type": atype,
            "profileId": a.get("profileId") or "",
            "lastUsed": int(a.get("lastUsed") or 0),
            "updatedAt": int(a.get("updatedAt") or a.get("lastUsed") or 0),
            "site": eff_site if eff_site in ("muse", "google", "mail") else "muse",
        }
        if a.get("name"):
            item["name"] = a["name"]
        if a.get("createdBy"):
            item["createdBy"] = a["createdBy"]
        if a.get("homeUrl"):
            item["homeUrl"] = a["homeUrl"]
        if a.get("proxy"):
            item["proxy"] = str(a["proxy"]).strip()[:300]
        if item["site"] == "google":
            item["googleApps"] = store.infer_google_apps(a)
        if a.get("password"):
            item["password"] = a["password"]
        if a.get("client_id"):
            item["client_id"] = a["client_id"]
        if a.get("refresh_token"):
            item["refresh_token"] = a["refresh_token"]

        if atype == "cookie":
            cands = store.cookie_file_candidates(email, a.get("secret") or "")
            raw_cookies = _read_cookie_array_any(cands[0]) if cands else []
            cookies = [nc for nc in (_normalize_sync_cookie(c) for c in raw_cookies) if nc]
            item["cookies"] = cookies
            item["cookieUpdatedAt"] = int(os.path.getmtime(cands[0])) if cands else 0
            if item["site"] == "muse":
                ls = _load_local_storage_dict(email)
                if ls:
                    item["localStorage"] = ls
        elif atype == "link":
            sec = a.get("secret") or ""
            if sec and not sec.startswith("/"):
                item["secretInline"] = sec

        q = quotas.get(email)
        if isinstance(q, dict) and q.get("ts"):
            item["quota"] = q
        entries.append(item)

    return {
        "version": 1,
        "exportedAt": now,
        "device": "mac",
        "deviceName": store.get_device_name(),
        "config": {
            "KeepAlive": int(cfg.get("KeepAlive") or 1),
            "CookieDomains": list(cfg.get("CookieDomains") or store.DEFAULT_COOKIE_DOMAINS),
        },
        "accounts": entries,
        "order": order,
        "orderUpdatedAt": order_ts,
        "deleted": meta.get("deleted") or {},
    }


def cmd_sync_export(args):
    """生成跨端同步清单 JSON（写到 manifestPath 避免命令行参数与 stdout 截断）。"""
    path = (args.get("manifestPath") or "").strip()
    if not path:
        out({"ok": False, "error": "缺少 manifestPath"})
        return
    manifest = _build_sync_manifest(bump_order=bool(args.get("bumpOrder")))
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False)
    out({"ok": True, "count": len(manifest["accounts"]), "exportedAt": manifest["exportedAt"]})


def cmd_sync_merge(args):
    """将远端同步清单合并进本机账号库、Cookie、localStorage、额度缓存与删除记录。"""
    path = (args.get("manifestPath") or "").strip()
    if not path or not os.path.isfile(path):
        out({"ok": False, "error": "同步清单文件不存在"})
        return
    with open(path, "r", encoding="utf-8") as f:
        remote = json.load(f)
    if not isinstance(remote, dict) or not isinstance(remote.get("accounts"), list):
        out({"ok": False, "error": "同步包格式无效"})
        return

    now = int(time.time())
    accs = store.load_accounts()
    by_email = {a["email"]: a for a in accs}
    quotas = quota.load_cached()
    cfg = store.load_config()
    meta = store.load_sync_meta()
    local_deleted = dict(meta.get("deleted") or {})
    remote_deleted = remote.get("deleted") if isinstance(remote.get("deleted"), dict) else {}

    # 合并删除记录（保留更新的时间戳）
    for em, ts in remote_deleted.items():
        if isinstance(ts, (int, float)):
            ts_i = int(ts)
            if ts_i > local_deleted.get(em, 0):
                local_deleted[em] = ts_i

    added = 0
    updated = 0
    removed = 0
    skipped = 0
    changed_emails = []

    # 1. 先处理远端删除记录（仅当删除时间严格新于本地更新/使用/Cookie 时间）
    kept_accs = []
    for a in accs:
        em = a.get("email") or ""
        if a.get("type") == "blank":
            kept_accs.append(a)
            continue
        del_ts = int(remote_deleted.get(em) or 0) if isinstance(remote_deleted.get(em), (int, float)) else 0
        cands = store.cookie_file_candidates(em, a.get("secret") or "") if a.get("type") == "cookie" else []
        local_cookie_ts = int(os.path.getmtime(cands[0])) if cands else 0
        local_ts = max(int(a.get("updatedAt") or 0), int(a.get("lastUsed") or 0), local_cookie_ts)
        if del_ts > 0 and del_ts > local_ts:
            ego_bridge.close_space(store.space_name(em))
            quotas.pop(em, None)
            removed += 1
            changed_emails.append(em)
            by_email.pop(em, None)
            continue
        kept_accs.append(a)
    accs = kept_accs

    # 2. 合并远端账号
    for r in remote["accounts"]:
        if not isinstance(r, dict):
            continue
        em = str(r.get("email") or "").strip()
        rtype = str(r.get("type") or "cookie").strip() or "cookie"
        if not em or rtype == "blank":
            continue
        r_updated = int(r.get("updatedAt") or r.get("lastUsed") or 0)
        r_cookie_ts = int(r.get("cookieUpdatedAt") or 0)
        r_last_used = int(r.get("lastUsed") or 0)
        # 若本地已删除且删除时间更新于远端账号，则跳过
        l_del_ts = local_deleted.get(em, 0)
        if l_del_ts > 0 and l_del_ts > max(r_updated, r_last_used, r_cookie_ts):
            skipped += 1
            continue

        r_site = store.normalize_site(r.get("site")) or "muse"
        r_cookies_raw = r.get("cookies") if isinstance(r.get("cookies"), list) else []
        r_cookies = [nc for nc in (_normalize_sync_cookie(c) for c in r_cookies_raw) if nc]
        r_ls = r.get("localStorage") if isinstance(r.get("localStorage"), dict) else {}
        r_quota = r.get("quota") if isinstance(r.get("quota"), dict) else None

        existing = by_email.get(em)
        if existing is None:
            new_secret = ""
            if rtype == "cookie":
                src_path = _safe_source_cookie_path(em)
                rt_path = store.runtime_cookie_path(em)
                _write_cookie_array(src_path, r_cookies)
                _write_cookie_array(rt_path, r_cookies)
                if r_cookie_ts > 0:
                    try:
                        os.utime(src_path, (r_cookie_ts, r_cookie_ts))
                        os.utime(rt_path, (r_cookie_ts, r_cookie_ts))
                    except Exception:
                        pass
                new_secret = src_path
                if r_site == "muse" and r_ls:
                    _save_local_storage_dict(em, r_ls)
            elif rtype == "link":
                new_secret = str(r.get("secretInline") or r.get("secret") or "")

            new_acc = {
                "email": em,
                "type": rtype,
                "secret": new_secret,
                "profileId": str(r.get("profileId") or ""),
                "lastUsed": r_last_used,
                "updatedAt": r_updated or now,
                "site": r_site,
            }
            if r.get("name"):
                new_acc["name"] = str(r["name"])[:80]
            if r.get("createdBy"):
                new_acc["createdBy"] = str(r["createdBy"]).strip()[:60]
            if r.get("homeUrl"):
                new_acc["homeUrl"] = str(r["homeUrl"]).strip()
            if r.get("proxy"):
                new_acc["proxy"] = str(r["proxy"]).strip()[:300]
            if r_site == "google" and isinstance(r.get("googleApps"), list):
                new_acc["apps"] = store.normalize_google_apps(r.get("googleApps"))
            if r.get("password"):
                new_acc["password"] = str(r["password"])
            if r.get("client_id"):
                new_acc["client_id"] = str(r["client_id"])
            if r.get("refresh_token"):
                new_acc["refresh_token"] = str(r["refresh_token"])

            accs.append(new_acc)
            by_email[em] = new_acc
            if em in local_deleted and max(r_updated, r_last_used, r_cookie_ts) >= l_del_ts:
                local_deleted.pop(em, None)
            if r_quota and isinstance(r_quota.get("ts"), (int, float)):
                quotas[em] = r_quota
            added += 1
            changed_emails.append(em)
        else:
            account_changed = False
            l_updated = int(existing.get("updatedAt") or existing.get("lastUsed") or 0)
            remote_meta_newer = r_updated > l_updated

            if r_last_used > int(existing.get("lastUsed") or 0):
                existing["lastUsed"] = r_last_used
                account_changed = True
            if remote_meta_newer:
                if r.get("name"):
                    existing["name"] = str(r["name"])[:80]
                elif "name" in existing and not r.get("name"):
                    existing.pop("name", None)
                if r.get("createdBy") and str(r["createdBy"]).strip():
                    existing["createdBy"] = str(r["createdBy"]).strip()[:60]
                existing["site"] = r_site
                if r_site == "google" and isinstance(r.get("googleApps"), list):
                    existing["apps"] = store.normalize_google_apps(r.get("googleApps"))
                elif r_site != "google":
                    existing.pop("apps", None)
                if r.get("homeUrl"):
                    existing["homeUrl"] = str(r["homeUrl"]).strip()
                elif "homeUrl" in existing:
                    existing.pop("homeUrl", None)
                if "proxy" in r:
                    r_proxy = str(r.get("proxy") or "").strip()[:300]
                    if r_proxy:
                        existing["proxy"] = r_proxy
                    else:
                        existing.pop("proxy", None)
                if r.get("profileId"):
                    existing["profileId"] = str(r["profileId"])
                existing["updatedAt"] = r_updated
                account_changed = True
            else:
                # 补齐本地为空的字段
                if not existing.get("name") and r.get("name"):
                    existing["name"] = str(r["name"])[:80]
                    account_changed = True
                if not existing.get("site") and r_site:
                    existing["site"] = r_site
                    account_changed = True
                if not existing.get("homeUrl") and r.get("homeUrl"):
                    existing["homeUrl"] = str(r["homeUrl"]).strip()
                    account_changed = True
                if not existing.get("proxy") and r.get("proxy"):
                    existing["proxy"] = str(r["proxy"]).strip()[:300]
                    account_changed = True
            if not existing.get("createdBy") and r.get("createdBy"):
                existing["createdBy"] = str(r["createdBy"]).strip()[:60]
                account_changed = True

            for field in ("password", "client_id", "refresh_token"):
                if r.get(field) and (remote_meta_newer or not existing.get(field)):
                    if existing.get(field) != str(r[field]):
                        existing[field] = str(r[field])
                        account_changed = True

            if rtype == "cookie" and r_cookies:
                cands = store.cookie_file_candidates(em, existing.get("secret") or "")
                l_cookie_ts = int(os.path.getmtime(cands[0])) if cands else 0
                l_cookies = _read_cookie_array_any(cands[0]) if cands else []
                if (not l_cookies) or (r_cookie_ts > l_cookie_ts + 2):
                    src_path = _safe_source_cookie_path(em)
                    rt_path = store.runtime_cookie_path(em)
                    _write_cookie_array(src_path, r_cookies)
                    _write_cookie_array(rt_path, r_cookies)
                    if r_cookie_ts > 0:
                        try:
                            os.utime(src_path, (r_cookie_ts, r_cookie_ts))
                            os.utime(rt_path, (r_cookie_ts, r_cookie_ts))
                        except Exception:
                            pass
                    existing["secret"] = src_path
                    account_changed = True

            if r_site == "muse" and r_ls:
                cur_ls = _load_local_storage_dict(em)
                merged_ls = dict(cur_ls)
                ls_changed = False
                for k, v in r_ls.items():
                    if k not in merged_ls or (remote_meta_newer and merged_ls[k] != v):
                        merged_ls[k] = v
                        ls_changed = True
                if ls_changed:
                    _save_local_storage_dict(em, merged_ls)
                    account_changed = True

            if r_quota and isinstance(r_quota.get("ts"), (int, float)):
                l_q = quotas.get(em) or {}
                if int(r_quota["ts"]) > int(l_q.get("ts") or 0):
                    quotas[em] = r_quota
                    account_changed = True

            if account_changed:
                updated += 1
                changed_emails.append(em)
            else:
                skipped += 1

    # 3. 合并账号顺序（按 orderUpdatedAt 新者胜出；旧包无时间戳时仅拉取模式采用远端顺序）
    order_changed = False
    apply_untracked = bool(args.get("applyRemoteOrderIfUntracked", False))
    r_order_raw = remote.get("order")
    if isinstance(r_order_raw, list) and r_order_raw:
        r_order = [str(e).strip() for e in r_order_raw if str(e).strip()]
    else:
        r_order = [str(r.get("email") or "").strip() for r in remote["accounts"]
                   if isinstance(r, dict) and str(r.get("email") or "").strip() and r.get("type") != "blank"]
    r_order_ts = int(remote.get("orderUpdatedAt") or 0) if isinstance(remote.get("orderUpdatedAt"), (int, float)) else 0
    l_order_ts = int(meta.get("orderUpdatedAt") or 0)
    should_apply_order = bool(r_order) and (
        (r_order_ts > l_order_ts) or (apply_untracked and r_order_ts == 0 and l_order_ts == 0)
    )
    if should_apply_order:
        before_emails = [a.get("email") for a in accs]
        rank = {em: i for i, em in enumerate(r_order)}
        non_blank = [a for a in accs if a.get("type") != "blank"]
        blanks = [a for a in accs if a.get("type") == "blank"]
        pos = {a["email"]: i for i, a in enumerate(non_blank)}
        new_non_blank = sorted(
            non_blank,
            key=lambda a: (0, rank[a["email"]]) if a["email"] in rank else (1, pos.get(a["email"], 0)),
        )
        accs = new_non_blank + blanks
        if [a.get("email") for a in accs] != before_emails:
            order_changed = True
        if r_order_ts > l_order_ts:
            meta["orderUpdatedAt"] = r_order_ts

    # 4. 合并 CookieDomains（去重并集）
    r_cfg = remote.get("config") if isinstance(remote.get("config"), dict) else {}
    if isinstance(r_cfg.get("CookieDomains"), list) and r_cfg["CookieDomains"]:
        merged_domains = list(cfg.get("CookieDomains") or [])
        for d in store.normalize_cookie_domains(r_cfg["CookieDomains"], fallback_default=False):
            if d not in merged_domains:
                merged_domains.append(d)
        if merged_domains:
            cfg["CookieDomains"] = merged_domains
            store.save_config(cfg)

    store.save_accounts(accs)
    quota.save_cached(quotas)
    meta["deleted"] = local_deleted
    meta["lastSyncAt"] = now
    store.save_sync_meta(meta)

    out({
        "ok": True,
        "accounts": accs,
        "config": cfg,
        "quotas": quotas,
        "added": added,
        "updated": updated,
        "removed": removed,
        "skipped": skipped,
        "orderChanged": order_changed,
        "changedEmails": changed_emails,
        "lastSyncAt": now,
    })


COMMANDS = {
    "load": cmd_load, "import": cmd_import, "delete": cmd_delete,
    "set_ka": cmd_set_ka, "set_cookie_domains": cmd_set_cookie_domains,
    "list_profiles": cmd_list_profiles,
    "sync_profiles": cmd_sync_profiles, "sync": cmd_sync,
    "export_profiles": cmd_export_profiles, "open": cmd_open,
    "close_all": cmd_close_all, "space_name": cmd_space_name, "touch": cmd_touch,
    "rename": cmd_rename, "rename_email": cmd_rename_email, "set_site": cmd_set_site,
    "set_created_by": cmd_set_created_by, "set_proxy": cmd_set_proxy, "backfill_created_by": cmd_backfill_created_by,
    "duplicate": cmd_duplicate,
    "promote_blank": cmd_promote_blank, "add_blank": cmd_add_blank,
    "quota": cmd_quota, "set_quota": cmd_set_quota, "refresh_quotas": cmd_refresh_quotas,
    "reorder": cmd_reorder,
    "sync_export": cmd_sync_export, "sync_merge": cmd_sync_merge,
}


def main():
    if len(sys.argv) < 2 or sys.argv[1] not in COMMANDS:
        out({"ok": False, "error": "unknown command: %s" % (sys.argv[1] if len(sys.argv) > 1 else "")})
        return
    try:
        args = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
    except Exception as e:
        out({"ok": False, "error": "bad json args: %s" % e})
        return
    try:
        COMMANDS[sys.argv[1]](args)
    except Exception as e:
        out({"ok": False, "error": str(e)})


if __name__ == "__main__":
    main()
