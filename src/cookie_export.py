#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从 ego lite 磁盘 cookie 库导出 profile 的指定域名 cookie（默认 muse.ai、meta.com，支持 '*' 导出全部）。

ego(Chromium) 在 macOS 上把 cookie 加密存进 SQLite：
  encrypted_value = b"v10" + AES-128-CBC(key=PBKDF2-HMAC-SHA1(SafeStorage, "saltysalt", 1003, 16), IV=b" "*16)
  明文格式 = SHA256(host_key)[32B] + 真实 value + PKCS7 padding
本模块反向解出明文 cookie，写成与导入 txt 相同格式的 JSON 数组。
"""
import hashlib, sqlite3, os, tempfile, shutil, subprocess, time, json

try:
    from Crypto.Cipher import AES
except ImportError:
    AES = None

EGO_ROOT = os.path.expanduser("~/Library/Application Support/Citro Labs/ego lite")
KEYCHAIN_SERVICE = "ego safe storage"


def aes_key():
    pw = subprocess.check_output(
        ["security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"],
        text=True, stderr=subprocess.DEVNULL).strip()
    return hashlib.pbkdf2_hmac("sha1", pw.encode(), b"saltysalt", 1003, 16)


def decrypt_value(ev, host_key, ak):
    if not ev:
        return ""
    if ev[:3] != b"v10":
        try:
            return ev.decode("utf-8")
        except Exception:
            return ""
    if AES is None:
        return ""
    p = AES.new(ak, AES.MODE_CBC, b" " * 16).decrypt(ev[3:])
    pad = p[-1]
    if 1 <= pad <= 16 and p[-pad:] == bytes([pad]) * pad:
        p = p[:-pad]
    dh = hashlib.sha256(host_key.encode()).digest()
    if len(p) >= 32 and p[:32] == dh:
        p = p[32:]
    return p.decode("utf-8", "replace")


def _build_domain_where(domains):
    try:
        import store
        norm = store.normalize_cookie_domains(domains, fallback_default=True)
    except Exception:
        raw = domains if isinstance(domains, (list, tuple)) else [str(domains or "")]
        norm = [str(x).strip().lower().lstrip(".") for x in raw if str(x).strip()] or ["muse.ai", "meta.com"]
    if "*" in norm:
        return "", ()
    clauses = []
    params = []
    for d in norm:
        if "." in d:
            clauses.append("(LOWER(host_key) = ? OR LOWER(host_key) LIKE ?)")
            params.extend([d, "%." + d])
        else:
            clauses.append("LOWER(host_key) LIKE ?")
            params.append("%" + d + "%")
    if not clauses:
        return "", ()
    return " where " + " or ".join(clauses), tuple(params)


def export_cookies(profile_id, ak=None, domains=None):
    """返回该 profile 匹配指定域名的 cookie 列表（明文，CDP setCookies 格式）。"""
    if AES is None:
        return []
    ak = ak or aes_key()
    db = os.path.join(EGO_ROOT, profile_id, "Cookies")
    if not os.path.exists(db):
        return []
    where_sql, params = _build_domain_where(domains)
    tmp = tempfile.mktemp(suffix=".db")
    try:
        shutil.copy(db, tmp)
        for ext in ("-wal", "-shm"):
            if os.path.exists(db + ext):
                shutil.copy(db + ext, tmp + ext)
        c = sqlite3.connect(tmp)
        rows = c.execute(
            "select host_key,name,encrypted_value,value,path,expires_utc,"
            "is_httponly,is_secure,samesite from cookies" + where_sql,
            params).fetchall()
        c.close()
    finally:
        for f in (tmp, tmp + "-wal", tmp + "-shm"):
            try:
                if os.path.exists(f):
                    os.remove(f)
            except Exception:
                pass
    out = []
    for host, name, ev, val, path, ex, httponly, secure, ss in rows:
        value = decrypt_value(ev, host, ak) if ev else (val or "")
        if not value or not (0x20 <= ord(value[0]) <= 0x7e):
            continue
        if ex and ex > 0:
            expires = int(ex / 1000000) - 11644473600
        else:
            expires = -1
        out.append({
            "name": name, "value": value, "domain": host,
            "path": path or "/", "expires": expires,
            "httpOnly": bool(httponly), "secure": bool(secure),
            "sameSite": {0: "None", 1: "Lax", 2: "Strict"}.get(ss, "Lax")
        })
    return out


def save_cookies_to_dir(name, cookies, target_dir):
    os.makedirs(target_dir, exist_ok=True)
    safe = "".join(ch if ch.isalnum() or ch in "@._-" else "_" for ch in name)
    path = os.path.join(target_dir, safe + ".txt")
    with open(path, "w", encoding="utf-8") as f:
        json.dump(cookies, f, ensure_ascii=False, indent=2)
    return path


def save_cookies(email, cookies, data_dir):
    return save_cookies_to_dir(email, cookies, os.path.join(data_dir, "cookies"))
