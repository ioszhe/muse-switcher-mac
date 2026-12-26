#!/usr/bin/env python3
"""ego-browser nodejs 桥接：用独立 ego profile 上号、cookie 注入、保活淘汰。"""
import json, subprocess

EGO_BROWSER = ("/Applications/ego lite.app/Contents/Frameworks/ego Framework.framework/"
               "Versions/Current/Helpers/ego-browser")
MARK = "UPLOADER_RESULT="


def _j(v):
    return json.dumps(v, ensure_ascii=False)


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


def open_account(space, profile_id, cookies=None, link=None, keep=False):
    """上号：claim/create task space → 注入 cookie(可选) → 打开 muse.ai → 验证。
    keep=True 时保留 space 跨进程存活（保活），否则关闭。"""
    cookies = cookies or []
    code = f"""
var SPACE={_j(space)}, PROFILE={_j(profile_id)}, COOKIES={_j(cookies)}, LINK={_j(link or "")}, KEEP={_j(bool(keep))};
var task=null, page=null;
try {{
  try {{ task=await claimTaskSpace(SPACE); }}
  catch(e) {{ task=await createTaskSpace(SPACE, {{profileId:PROFILE}}); }}
  page=task.page("p1");
  if (COOKIES && COOKIES.length) {{
    await page.cdp("Network.setCookies", {{cookies:COOKIES}});
  }}
  if (LINK) {{ await page.goto(LINK); }}
  else {{ await page.goto("https://muse.ai/"); }}
  await page.waitForTimeout(2500);
  var url=await page.url();
  var loginOk=false;
  try {{ await page.waitForSelector('loc=css:textarea', {{timeout:8000}}); loginOk=true; }} catch(e) {{}}
  console.log({_j(MARK)}+JSON.stringify({{ok:true,url:url,loginOk:loginOk,space:SPACE}}));
  if (!KEEP) {{ await task.finish({{keep:[]}}); }}
}} catch(e) {{
  console.log({_j(MARK)}+JSON.stringify({{ok:false,error:e.message}}));
  if (task) {{ try {{ await task.finish({{keep:[]}}); }} catch(_) {{}} }}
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


def sync_profiles(only_ids=None):
    """扫描 ego profile，检测哪些已登录 muse，返回 [{id,name,loginOk}]。
    only_ids 不为空时只扫指定 profile；每个 profile 用临时 task space 打开 muse.ai 探测，结束即关闭，不改动登录态。"""
    ids_json = _j(list(only_ids)) if only_ids is not None else "null"
    code = f"""
var ps=await listProfiles();
var ONLY={ids_json};
var list=ONLY ? ps.profiles.filter(function(p){{return ONLY.indexOf(p.id)>=0;}}) : ps.profiles;
var out=[];
for (var pr of list) {{
  var t=null;
  try {{
    t=await createTaskSpace("sync_probe_"+pr.id.replace(/ /g,"_"),{{profileId:pr.id}});
    var p=t.page("p1");
    await p.goto("https://muse.ai/");
    await p.waitForTimeout(2500);
    var loginOk=false;
    try {{ await p.waitForSelector("loc=css:textarea",{{timeout:8000}}); loginOk=true; }} catch(e){{}}
    var deviceId="";
    if(loginOk){{
      try {{
        deviceId=await p.evaluate(function(){{ return localStorage.getItem("hatch:debug:device-id") || ""; }});
      }} catch(e){{}}
    }}
    out.push({{id:pr.id,name:pr.name,loginOk:loginOk,deviceId:deviceId}});
  }} catch(e) {{
    out.push({{id:pr.id,name:pr.name,loginOk:false,error:e.message}});
  }} finally {{
    if(t){{ try{{await t.finish({{keep:[]}});}}catch(_){{}} }}
  }}
}}
console.log({_j(MARK)}+JSON.stringify({{ok:true,profiles:out}}));
"""
    return _run(code, timeout=300)


def list_spaces():
    code = f"""
var ss=await listTaskSpaces();
var names=ss.map(function(s){{return s.name;}});
console.log({_j(MARK)}+JSON.stringify({{ok:true,spaces:names}}));
"""
    return _run(code)
