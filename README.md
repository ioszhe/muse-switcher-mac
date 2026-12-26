<div align="center">

<img src="assets/AppIcon.png" width="128" height="128" alt="上号器 2.0 图标" />

# 上号器 2.0 (macOS)

轻量级 macOS 原生 **Muse 多账号 Cookie / Profile 管理与秒切工具**

基于 **SwiftUI + WKWebView 隔离会话 + Python CLI 后端** 构建，支持独立隔离网页、ego lite Profile 同步与注入、以及订阅额度并发查询。

</div>

---

## ✨ 功能特性

- **多账号隔离会话（Built-in Isolated WebView）**  
  为每个账号维护独立的 `webdata` 与 `runtime_cookies` 目录，运行态 Cookie 不回写原始导入文件，多账号互不串号。
- **多种账号导入格式**  
  支持直接导入 Cookie 文件路径、取码链接、OAuth 凭据，或新建「空白隔离页」。
- **ego lite 桥接与同步**  
  - 扫描本地 `ego lite` 中已登录 `muse.ai` 的 Profile，解密并导出 Cookie 入库（支持指定单个/多个 Profile 同步）。
  - 支持将 Cookie 注入指定 `ego lite` Profile 并通过 Task Space 一键打开，按 `KeepAlive` 策略自动淘汰旧会话。
- **订阅额度查询与缓存**  
  通过 Muse Next.js Server Action 读取账号订阅方案与剩余额度，支持单账号刷新与并发批量刷新，结果缓存于 `data/quotas.json`。
- **账号库管理**  
  支持自定义备注名、拖拽/指令调整排序、一键关闭全部保活会话。
- **全新 macOS 风格图标**  
  内置 1024×1024 PNG 与多分辨率 `AppIcon.icns`（位于 `assets/`）。

---

## 📋 更新日志

### v2.0.1
- **内置页顶部工具栏升级**：实时显示当前具体链接（KVO 监听重定向与 SPA 路由），新增后退/前进、显式「前往」按钮及复制链接按钮，修复打开新地址无响应问题。
- **独立隔离弹窗窗口**：点击 `target="_blank"` / `window.open()`（如 Meta 账户中心）改为弹出独立隔离窗口，共享当前账号的 `WKWebsiteDataStore` 与 `window.opener`，不跳转、不刷新主页面；仅在 `muse.ai` 域名下读写 `localStorage.json`。
- **Meta SSO & 设备 ID 同步**：
  - `cookie_export.py` 扩展为同时导出 `muse.ai` 与 `meta.com` Cookie（含 `fs` / `datr`），修复 WebKit Cookie 注入时的前导点、`__Host-`、`HttpOnly` 与 `SameSite` 处理。
  - `ego_bridge.py` + `backend.py` 同步 `hatch:debug:device-id` 到 `data/webdata/<账号>/localStorage.json`，并在同步完成时自动更新 `runtime_cookies` 与已打开实例。
  - `quota.py` 查询额度时过滤仅发送 `muse.ai` 域名 Cookie。
- **「清空重登」功能**：原「更新 Cookie」改为带二次确认的「清空重登」，仅清理会话 Cookie 与缓存，严格保留 `WKWebsiteDataStore` UUID、`hatch:debug:device-id` 与设备凭证 Cookie（`datr`、`hatch_native_auth_device`、`__Host-hatch_one_tap`、`ig_did`）。

### v2.0.0
- 初始开源版本，内置全新玻璃感 M 图标与完整 macOS 应用包。

---

## 📁 目录结构

```text
cookie上号器Mac/
├── assets/
│   ├── AppIcon.png          # 1024×1024 应用图标源文件
│   └── AppIcon.icns         # 多尺寸 macOS 图标包
├── src/
│   ├── main.swift           # SwiftUI 主界面、视图模型与 Python 后端桥接
│   ├── IsolatedWebView.swift# 隔离 WKWebView 会话池与 Cookie 读写
│   ├── backend.py           # CLI 调度入口（JSON 进 / JSON 出）
│   ├── store.py             # 账号库、配置持久化与导入行解析
│   ├── ego_bridge.py        # ego lite Node.js 桥接（Profile / Task Space）
│   ├── cookie_export.py     # ego lite (Chromium) Cookie AES 解密导出
│   ├── quota.py             # Muse 订阅额度并发查询与缓存
│   └── app.py               # 历史 Python 入口
├── .gitignore               # 严格忽略 data/、Cookie、accounts.json 与 .app 产物
└── README.md
```

> **数据目录与隐私说明**：所有账号、Cookie、运行态会话及额度缓存均遵循 macOS 规范保存在 `~/Library/Application Support/MuseSwitcher/data/`（可通过 `MUSE_DATA_DIR` 覆盖），旧版 `.app` 同级 `data/` 会在首次启动时自动复制迁移且不删除原目录；仓库通过 `.gitignore` 排除一切隐私数据。

---

## 🛠 环境要求

- **macOS** 10.15 及以上（推荐 macOS 13+ / Apple Silicon 或 Intel）
- **Python 3**（`/usr/bin/python3`）
- **Xcode Command Line Tools**（用于 `swiftc` 编译原生前端）
- *可选*：`pycryptodome`（`cookie_export.py` 解密 `ego lite` 磁盘 Cookie 需要）
- *可选*：[ego lite](file:///Applications/ego%20lite.app)（仅在需要使用 Profile 同步/外部打开功能时依赖）

---

## 📝 账号导入格式

每行一条记录，支持以下 4 种格式：

1. **纯 Cookie 文件路径**（自动以文件名去掉扩展名作为账号名）：
   ```text
   /path/to/user@example.com.txt
   ```
2. **邮箱 + Cookie 文件路径**：
   ```text
   user@example.com----/path/to/cookie.txt
   ```
3. **邮箱 + 取码链接**：
   ```text
   user@example.com----https://example.com/code-link
   ```
4. **邮箱 + OAuth 凭据**：
   ```text
   user@example.com----password----client_id----refresh_token
   ```

Cookie 文件内容需包含 CDP / JSON 数组格式（例如 `[{"name": "...", "value": "...", "domain": "muse.ai", ...}]`），程序会自动过滤已过期条目。

---

## 🔨 后端 CLI 说明

SwiftUI 前端通过 `Process` 调用 `backend.py`，也可以在终端直接调试：

```bash
python3 src/backend.py <command> '<json-args>'
```

常用命令：

| 命令 | 说明 |
| --- | --- |
| `load` | 加载账号列表、配置与缓存额度 |
| `import` | 批量导入账号（参数：`{"lines": [...]}`） |
| `delete` | 删除账号并关闭对应 ego task space |
| `add_blank` | 新增空白隔离页条目 |
| `rename` | 修改账号备注名 |
| `reorder` | 按给定邮箱顺序持久化排列 |
| `set_ka` | 设置 `KeepAlive` 保活数量（`0` 为不限） |
| `sync` | 扫描 `ego lite` 已登录 Profile 并导出 Cookie 入库 |
| `open` | 通过 `ego lite` 打开指定账号 |
| `touch` | 记录内部 WebView 上号时间并执行保活淘汰 |
| `close_all` | 关闭全部已打开的 ego task space |
| `quota` | 刷新单个 Cookie 账号额度 |
| `refresh_quotas` | 并发刷新全部 Cookie 账号额度 |

---

## 📦 打包与图标更新

如需从源码重新生成 `.icns` 图标包：

```bash
ICONSET=/tmp/AppIcon.iconset
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s assets/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) assets/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o assets/AppIcon.icns
```

将 `assets/AppIcon.icns` 复制到 `上号器2.0.app/Contents/Resources/AppIcon.icns`，并执行 `touch 上号器2.0.app` 即可刷新 Finder / Dock 图标缓存。

使用 `swiftc` 编译原生前端时，将 `src/main.swift` 与 `src/IsolatedWebView.swift` 编译为 `Contents/MacOS/launcher`，并将 `src/*.py` 复制到 `Contents/Resources/`。

---

## 🔒 安全与合规提醒

- 请勿将 `data/`、`accounts.json`、`runtime_cookies/` 或任何包含真实会话 Cookie / OAuth Token 的文件提交到公开或多人仓库。
- `cookie_export.py` 会通过 macOS Keychain 读取本地 `ego safe storage` 密钥用于解密本机 `ego lite` Cookie，仅在本地执行，不会上传任何凭据。
