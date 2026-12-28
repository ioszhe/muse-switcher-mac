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
    print(json.dumps(obj, ensure_ascii=False))


def cmd_load(args):
    out({"ok": True, "accounts": store.load_accounts(),
         "config": store.load_config(), "quotas": quota.load_cached()})


def cmd_import(args):
    added = 0
    accs = store.load_accounts()
    for line in args.get("lines", []):
        a = store.parse_account_line(line)
        if not a:
            continue
        if any(x["email"] == a["email"] for x in accs):
            continue
        a["profileId"] = ""
        a["lastUsed"] = 0
        accs.append(a)
        added += 1
    store.save_accounts(accs)
    out({"ok": True, "accounts": accs, "added": added})


def cmd_delete(args):
    accs = [a for a in store.load_accounts() if a["email"] != args["email"]]
    ego_bridge.close_space(store.space_name(args["email"]))
    store.save_accounts(accs)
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
    """扫描 ego 已登录 muse 的 profile，导出真实 cookie 存 txt，合并进账号库（type=cookie）。
    同时同步 hatch:debug:device-id 到 data/webdata/<账号>/localStorage.json。
    传 profileIds（列表）或单个 profileId 时只同步指定 profile。"""
    ids = args.get("profileIds")
    if not ids and args.get("profileId"):
        ids = [args["profileId"]]
    r = ego_bridge.sync_profiles(ids or None)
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
        dev_id = (pr.get("deviceId") or "").strip()
        if dev_id:
            if _merge_device_id(email, dev_id):
                id_synced += 1
            synced_device_ids[email] = dev_id
        cookie_path = None
        if ak:
            try:
                cs = cookie_export.export_cookies(pid, ak)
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
                updated += 1
                synced_emails.append(email)
            continue
        accs.append({"email": email, "type": "cookie" if cookie_path else "profile",
                     "secret": cookie_path or pid, "profileId": pid, "lastUsed": 0})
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
    r["accounts"] = accs
    out(r)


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
    elif acc["type"] == "link":
        link = acc["secret"]
    elif acc["type"] == "oauth":
        link = MUSE_URL
    device_id = _read_device_id(email)
    r = ego_bridge.open_account(
        store.space_name(email), pid,
        cookies=cookies, link=link, keep=True,
        device_id=device_id, keep_mode="all"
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
    store.save_accounts(accs)
    out({"ok": True, "accounts": accs})


def cmd_promote_blank(args):
    """将空白隔离页绑定邮箱并转为普通持久化 cookie 账号（保留列表顺序）。"""
    old_email = (args.get("oldEmail") or "").strip()
    new_email = (args.get("newEmail") or "").strip()
    name = (args.get("name") or "").strip()[:80]
    secret_path = (args.get("secret") or "").strip()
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
    if name:
        target["name"] = name
    elif (target.get("name") or "").startswith("空白页 "):
        target.pop("name", None)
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
    if secret_path:
        target["secret"] = secret_path
    store.save_accounts(accs)
    cached = quota.load_cached()
    if old_email in cached and old_email != new_email:
        cached[new_email] = cached.pop(old_email)
        quota.save_cached(cached)
    out({"ok": True, "accounts": accs, "quotas": cached, "email": new_email})


def cmd_quota(args):
    """刷新单个账号额度并写缓存。"""
    email = args.get("email")
    accs = store.load_accounts()
    acc = next((a for a in accs if a["email"] == email and a.get("type") == "cookie"), None)
    if not acc:
        out({"ok": False, "error": "账号无 cookie 文件"})
        return
    cached = quota.load_cached()
    res = quota.fetch_quota_for_account(email, acc.get("secret", ""))
    if res.get("ok"):
        cached[email] = res
        quota.save_cached(cached)
    out({"ok": True, "quota": res, "quotas": cached})


def cmd_refresh_quotas(args):
    """并发刷新全部 cookie 账号额度并写缓存。"""
    out(quota.refresh_all())


def cmd_reorder(args):
    """按指定邮箱顺序持久化账号列表。"""
    accs = store.load_accounts()
    emails = args.get("emails") or []
    by_email = {a["email"]: a for a in accs}
    ordered = [by_email[e] for e in emails if e in by_email]
    seen = set(emails)
    ordered += [a for a in accs if a["email"] not in seen]
    store.save_accounts(ordered)
    out({"ok": True, "accounts": ordered})


COMMANDS = {
    "load": cmd_load, "import": cmd_import, "delete": cmd_delete,
    "set_ka": cmd_set_ka, "list_profiles": cmd_list_profiles,
    "sync_profiles": cmd_sync_profiles, "sync": cmd_sync, "open": cmd_open,
    "close_all": cmd_close_all, "space_name": cmd_space_name, "touch": cmd_touch,
    "rename": cmd_rename, "rename_email": cmd_rename_email, "promote_blank": cmd_promote_blank, "add_blank": cmd_add_blank,
    "quota": cmd_quota, "refresh_quotas": cmd_refresh_quotas,
    "reorder": cmd_reorder,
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
