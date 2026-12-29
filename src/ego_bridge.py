#!/usr/bin/env python3
"""ego-browser nodejs 桥接：用独立 ego profile 上号、cookie 注入、保活管理。"""
import json, subprocess

EGO_BROWSER = ("/Applications/ego lite.app/Contents/Frameworks/ego Framework.framework/"
               "Versions/Current/Helpers/ego-browser")
MARK = "UPLOADER_RESULT="


def _j(v):
    return json.dumps(v, ensure_ascii=False)


def _normalize_cdp_cookies(cookies, default_domain="muse.ai"):
    """将导出的 Cookie 数组规范化为 CDP Network.setCookies 兼容参数。"""
    out = []
    same_site_map = {"lax": "Lax", "strict": "Strict", "none": "None"}
    fallback_dom = (default_domain or "muse.ai").strip().lstrip(".") or "muse.ai"
    for raw in (cookies or []):
        name = raw.get("name")
        value = raw.get("value")
        if not name or value is None:
            continue
        domain = str(raw.get("domain") or fallback_dom).strip()
        is_host = name.startswith("__Host-")
        is_secure_prefix = name.startswith("__Secure-")
        path = "/" if is_host else (str(raw.get("path") or "/") or "/")
        secure = True if (is_host or is_secure_prefix) else bool(raw.get("secure", False))
        item = {
            "name": str(name),
            "value": str(value),
            "path": path,
            "secure": secure,
            "httpOnly": bool(raw.get("httpOnly", False)),
        }
        if is_host:
            host = domain.lstrip(".") or fallback_dom
            item["url"] = "https://" + host + "/"
        else:
            item["domain"] = domain
        exp = raw.get("expires")
        if isinstance(exp, (int, float)) and exp > 0:
            item["expires"] = float(exp)
        ss = str(raw.get("sameSite") or "").strip().lower()
        if ss in same_site_map:
            item["sameSite"] = same_site_map[ss]
        out.append(item)
    return out


def _run(code, timeout=120):
    try:
        p = subprocess.run([EGO_BROWSER, "nodejs"], input=code,
                           capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "ego-browser 调用超时"}
    # ego-browser 的 console.log 走 stderr（bash 里 2>&1 才看到），两个流都扫
    for stream in (p.stderr, p.stdout):
        for line in (stream or "").splitlines():
            line = line.strip()
            if line.startswith(MARK):
                try:
                    return json.loads(line[len(MARK):])
                except Exception:
                    pass
    err = (p.stderr or p.stdout or "").strip()
    return {"ok": False, "error": (err[-600:] if err else "ego-browser 无输出")}


def list_profiles():
    code = ("var ps=await listProfiles(); "
            f"console.log({_j(MARK)}+JSON.stringify({{ok:true,profiles:ps.profiles}}));")
    return _run(code)


def ensure_profile(name):
    """确保同名的 ego profile 存在，返回 {id,name}。"""
    code = f"""
var NAME={_j(name)};
var ps=await listProfiles();
var found=null;
for (var p of ps.profiles) {{ if (p.name===NAME) {{ found=p; break; }} }}
if (!found) {{ found=await createProfile(NAME); }}
console.log({_j(MARK)}+JSON.stringify({{ok:true,profile:found}}));
"""
    return _run(code)


SITE_DEFAULT_URLS = {
    "muse": "https://muse.ai/",
    "google": "https://gemini.google.com/app",
    "gemini": "https://gemini.google.com/app",
    "antigravity": "https://antigravity.google.com/",
    "mail": "",
    "generic": "",
}


def open_account(space, profile_id, cookies=None, link=None, keep=False,
                 device_id="", keep_mode=None, site="muse"):
    """上号：复用或创建隔离 task space → 注入 cookie(可选) → 打开对应站点 → 交还用户控制。
    keep_mode="all" 时调用 task.finish({keep: "all"})，保留标签页并交给用户。
    """
    site_key = site if site in SITE_DEFAULT_URLS else "muse"
    default_url = SITE_DEFAULT_URLS[site_key] or "https://muse.ai/"
    default_dom = "google.com" if site_key in ("google", "gemini", "antigravity") else "muse.ai"
    cdp_cookies = _normalize_cdp_cookies(cookies, default_domain=default_dom)
    final_keep = keep_mode if keep_mode is not None else ("all" if keep else "none")
    code = f"""
var SPACE={_j(space)}, PROFILE={_j(profile_id)}, COOKIES={_j(cdp_cookies)}, LINK={_j(link or "")};
var DEVICE_ID={_j(device_id or "")}, KEEP_MODE={_j(final_keep)}, SITE={_j(site_key)};
var DEFAULT_URL={_j(default_url)};
var task=null, page=null;
async function safeGoto(p, targetUrl) {{
  try {{
    await p.goto(targetUrl, {{waitUntil: "domcontentloaded", timeout: 25000}});
  }} catch (e) {{
    // domcontentloaded 已提交或页面慢加载时继续，避免误判失败
  }}
}}
try {{
  var spaces = await listTaskSpaces();
  var entry = spaces.find(function(s) {{ return s.name === SPACE; }});
  if (!entry) {{
    task = await createTaskSpace(SPACE, {{profileId: PROFILE}});
  }} else if (entry.ownership === "user") {{
    task = await claimTaskSpace(SPACE);
  }} else if (entry.ownership === "agentDelegatedToUser") {{
    task = await takeOverTaskSpace(SPACE);
  }} else {{
    task = await useTaskSpace(SPACE);
  }}

  var pages = await task.pages();
  page = pages.length ? pages[0] : await task.newPage();
  if (COOKIES && COOKIES.length) {{
    await page.cdp("Network.setCookies", {{cookies: COOKIES}});
  }}
  var targetUrl = LINK || DEFAULT_URL;
  await safeGoto(page, targetUrl);
  await page.waitForTimeout(2000);
  if (SITE === "muse" && DEVICE_ID && (!LINK || LINK.indexOf("muse.ai") >= 0)) {{
    try {{
      var curOrigin = await page.evaluate(function() {{ return location.hostname || ""; }});
      if (curOrigin.indexOf("muse.ai") >= 0) {{
        var changed = await page.evaluate(function(args) {{
          var cur = localStorage.getItem("hatch:debug:device-id") || "";
          if (args.force || !cur) {{
            localStorage.setItem("hatch:debug:device-id", args.id);
            return true;
          }}
          return false;
        }}, {{id: DEVICE_ID, force: COOKIES && COOKIES.length > 0}});
        if (changed) {{
          await safeGoto(page, targetUrl);
          await page.waitForTimeout(1500);
        }}
      }}
    }} catch(_) {{}}
  }}
  var url = "";
  try {{ url = await page.url(); }} catch(_) {{}}
  var loginOk = false;
  if (SITE === "muse") {{
    try {{ await page.waitForSelector('loc=css:textarea', {{timeout: 6000}}); loginOk = true; }} catch(e) {{}}
  }} else if (SITE === "gemini") {{
    try {{
      loginOk = await page.evaluate(function() {{
        var h = (location.hostname || "").toLowerCase();
        if (h.indexOf("accounts.google.com") >= 0) return false;
        if (h.indexOf("gemini.google.com") < 0) return false;
        return !!document.querySelector('rich-textarea, [contenteditable="true"], textarea');
      }});
    }} catch(e) {{}}
  }} else if (SITE === "antigravity") {{
    try {{
      loginOk = await page.evaluate(function() {{
        var h = (location.hostname || "").toLowerCase();
        if (h.indexOf("accounts.google.com") >= 0) return false;
        return h.indexOf("antigravity.google") >= 0;
      }});
    }} catch(e) {{}}
  }} else if (SITE === "google") {{
    try {{
      loginOk = await page.evaluate(function() {{
        var h = (location.hostname || "").toLowerCase();
        var u = (location.href || "").toLowerCase();
        if (h.indexOf("accounts.google.com") >= 0 && u.indexOf("signin") >= 0) return false;
        return h.indexOf("google.com") >= 0 || h.indexOf("antigravity.google") >= 0;
      }});
    }} catch(e) {{}}
  }} else {{
    loginOk = !String(url).toLowerCase().includes("accounts.google.com/signin");
  }}
  console.log({_j(MARK)} + JSON.stringify({{ok: true, url: url, loginOk: loginOk, space: SPACE, site: SITE}}));
  if (KEEP_MODE === "all") {{
    await task.finish({{keep: "all"}});
  }} else if (KEEP_MODE === "none") {{
    await task.finish({{keep: []}});
  }}
}} catch(e) {{
  console.log({_j(MARK)} + JSON.stringify({{ok: false, error: e.message}}));
  if (task) {{ try {{ await task.finish({{keep: []}}); }} catch(_) {{}} }}
}}
"""
    return _run(code, timeout=150)


def close_space(name):
    code = f"""
var SPACE={_j(name)};
try {{
  var t=await claimTaskSpace(SPACE);
  await t.finish({{keep:[]}});
  console.log({_j(MARK)}+JSON.stringify({{ok:true}}));
}} catch(e) {{ console.log({_j(MARK)}+JSON.stringify({{ok:true,note:e.message}})); }}
"""
    return _run(code)


def sync_profiles(only_ids=None, site="muse"):
    """扫描 ego profile，检测哪些已登录指定站点（muse/gemini/antigravity），返回 [{id,name,loginOk}]。
    only_ids 不为空时只扫指定 profile；每个 profile 用临时 task space 打开目标站点探测，结束即关闭，不改动登录态。"""
    site_key = site if site in ("muse", "gemini", "antigravity") else "muse"
    probe_url = SITE_DEFAULT_URLS[site_key]
    ids_json = _j(list(only_ids)) if only_ids is not None else "null"
    code = f"""
var ps=await listProfiles();
var ONLY={ids_json};
var SITE={_j(site_key)};
var PROBE_URL={_j(probe_url)};
var list=ONLY ? ps.profiles.filter(function(p){{return ONLY.indexOf(p.id)>=0;}}) : ps.profiles;
var out=[];
for (var pr of list) {{
  var t=null;
  try {{
    t=await createTaskSpace("sync_probe_"+pr.id.replace(/ /g,"_"),{{profileId:pr.id}});
    var p=t.page("p1");
    await p.goto(PROBE_URL);
    await p.waitForTimeout(3000);
    var loginOk=false;
    var deviceId="";
    if (SITE === "muse") {{
      try {{ await p.waitForSelector("loc=css:textarea",{{timeout:8000}}); loginOk=true; }} catch(e){{}}
      if(loginOk){{
        try {{
          deviceId=await p.evaluate(function(){{ return localStorage.getItem("hatch:debug:device-id") || ""; }});
        }} catch(e){{}}
      }}
    }} else if (SITE === "gemini") {{
      try {{
        loginOk = await p.evaluate(function(){{
          var h = (location.hostname || "").toLowerCase();
          if (h.indexOf("accounts.google.com") >= 0) return false;
          if (h.indexOf("gemini.google.com") < 0) return false;
          return !!document.querySelector('rich-textarea, [contenteditable="true"], textarea');
        }});
      }} catch(e){{}}
    }} else if (SITE === "antigravity") {{
      try {{
        loginOk = await p.evaluate(function(){{
          var h = (location.hostname || "").toLowerCase();
          if (h.indexOf("accounts.google.com") >= 0) return false;
          return h.indexOf("antigravity.google") >= 0;
        }});
      }} catch(e){{}}
    }}
    out.push({{id:pr.id,name:pr.name,loginOk:loginOk,deviceId:deviceId}});
  }} catch(e) {{
    out.push({{id:pr.id,name:pr.name,loginOk:false,error:e.message}});
  }} finally {{
    if(t){{ try{{await t.finish({{keep:[]}});}}catch(_){{}} }}
  }}
}}
console.log({_j(MARK)}+JSON.stringify({{ok:true,site:SITE,profiles:out}}));
"""
    return _run(code, timeout=300)


def list_spaces():
    code = f"""
var ss=await listTaskSpaces();
var names=ss.map(function(s){{return s.name;}});
console.log({_j(MARK)}+JSON.stringify({{ok:true,spaces:names}}));
"""
    return _run(code)
