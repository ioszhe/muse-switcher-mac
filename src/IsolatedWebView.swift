import Foundation
import AppKit
import SwiftUI
import WebKit
import CryptoKit

// MARK: - 应用数据目录（.app 同级的 data/，与 backend.py 共用）
enum AppPaths {
    static var dataDir: URL {
        let exe = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        var dir = exe.deletingLastPathComponent()
        if dir.lastPathComponent == "MacOS" {
            dir = dir.deletingLastPathComponent().deletingLastPathComponent()
        }
        return dir.deletingLastPathComponent().appendingPathComponent("data")
    }

    static func safeKey(_ email: String) -> String {
        email.map { ch in
            (ch.isLetter || ch.isNumber || ch == "." || ch == "-" || ch == "_") ? ch : "_"
        }.reduce("") { $0 + String($1) }
    }

    static func webDataDir(_ email: String) -> URL {
        dataDir.appendingPathComponent("webdata", isDirectory: true)
            .appendingPathComponent(safeKey(email), isDirectory: true)
    }

    // 隔离页运行态 cookie 单独存放，不回写导入的源文件
    static var runtimeCookieDir: URL {
        dataDir.appendingPathComponent("runtime_cookies", isDirectory: true)
    }

    static func runtimeCookiePath(_ email: String) -> URL {
        runtimeCookieDir.appendingPathComponent("\(safeKey(email)).txt")
    }

    @discardableResult
    static func ensureRuntimeCookie(email: String, sourcePath: String?) -> String? {
        let dest = runtimeCookiePath(email)
        let fm = FileManager.default
        if !fm.fileExists(atPath: dest.path) {
            guard let src = sourcePath, !src.isEmpty, fm.fileExists(atPath: src) else { return nil }
            try? fm.createDirectory(at: runtimeCookieDir, withIntermediateDirectories: true)
            try? String(contentsOfFile: src, encoding: .utf8).write(to: dest, atomically: true, encoding: .utf8)
            BrowserSession.log("\(email): init runtime cookie \(dest.path)")
        }
        return dest.path
    }
}

// MARK: - Cookie 文件解析（与 data/cookies/*.txt 同格式）
struct IsolatedCookie {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expires: Double
    let secure: Bool
    let httpOnly: Bool
    let sameSite: String?

    static func load(path: String) -> [IsolatedCookie] {
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        let ns = raw as NSString
        let loc = ns.range(of: "[").location
        guard loc != NSNotFound,
              let data = ns.substring(from: loc).data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        let now = Date().timeIntervalSince1970
        return arr.compactMap { d in
            guard let name = d["name"] as? String,
                  let value = d["value"] as? String else { return nil }
            let exp = (d["expires"] as? NSNumber)?.doubleValue ?? -1
            if exp > 0 && exp < now { return nil }
            let domain = ((d["domain"] as? String) ?? "muse.ai")
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return IsolatedCookie(
                name: name, value: value, domain: domain,
                path: (d["path"] as? String) ?? "/",
                expires: exp,
                secure: (d["secure"] as? Bool) ?? false,
                httpOnly: (d["httpOnly"] as? Bool) ?? false,
                sameSite: d["sameSite"] as? String
            )
        }
    }

    var asDict: [String: Any] {
        var d: [String: Any] = [
            "name": name,
            "value": value,
            "domain": domain,
            "path": path,
            "expires": expires,
            "httpOnly": httpOnly,
            "secure": secure
        ]
        if let ss = sameSite { d["sameSite"] = ss }
        return d
    }

    static func serialize(_ cookies: [IsolatedCookie]) -> String {
        let arr = cookies.map { $0.asDict }
        let data = (try? JSONSerialization.data(withJSONObject: arr, options: [.prettyPrinted, .sortedKeys])) ?? Data("[]".utf8)
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    // Cookie 文件里最早的未来过期时间（无过期时间的 session cookie 不计）
    static func earliestExpiry(path: String) -> Date? {
        let now = Date().timeIntervalSince1970
        return load(path: path)
            .compactMap { $0.expires > now ? Date(timeIntervalSince1970: $0.expires) : nil }
            .min()
    }

    // 决定设备绑定是否仍有效的凭证；界面按这些 cookie 中最早到期的一条显示
    static let deviceCredentialNames: Set<String> = [
        "__Host-hatch_one_tap", "hatch_native_auth_device", "hatch_gw", "datr"
    ]

    static func deviceExpiry(path: String) -> (date: Date, name: String)? {
        let now = Date().timeIntervalSince1970
        return load(path: path)
            .filter { deviceCredentialNames.contains($0.name) && $0.expires > now }
            .min { $0.expires < $1.expires }
            .map { (Date(timeIntervalSince1970: $0.expires), $0.name) }
    }
}

// MARK: - 单账号隔离会话：按账号 UUID 持久化 WKWebsiteDataStore + 自动落盘
final class BrowserSession: NSObject, WKNavigationDelegate {
    let email: String
    let cookiePath: String?
    let isBlank: Bool
    private let dataStore: WKWebsiteDataStore
    private let storeID: UUID
    private var loginCheckWork: DispatchWorkItem?

    var onLoginChecked: ((Bool) -> Void)?
    var onError: ((String) -> Void)?

    private(set) lazy var webView: WKWebView = {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = dataStore
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
        let saved = try? String(contentsOfFile: AppPaths.webDataDir(email)
            .appendingPathComponent("localStorage.json").path, encoding: .utf8)
        if let raw = saved, !raw.isEmpty,
           let escaped = raw.replacingOccurrences(of: "\\", with: "\\\\")
               .replacingOccurrences(of: "'", with: "\\'")
               .replacingOccurrences(of: "\n", with: "\\n").data(using: .utf8),
           let script = String(data: escaped, encoding: .utf8) {
            let restore = WKUserScript(
                source: "try{var d=JSON.parse('\(script)');Object.keys(d).forEach(function(k){localStorage.setItem(k,d[k]);});}catch(e){}",
                injectionTime: .atDocumentStart, forMainFrameOnly: true)
            cfg.userContentController.addUserScript(restore)
        }
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = self
        wv.autoresizingMask = [.width, .height]
        return wv
    }()

    // email -> 稳定 UUID，保证同一账号对应同一个持久化 WebKit 数据存储
    static func identifier(for email: String) -> UUID {
        let digest = SHA256.hash(data: Data(("shanghaoqi.webdata." + email).utf8))
        let b = Array(digest.prefix(16))
        return UUID(uuid: (
            b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
            b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]
        ))
    }

    init(email: String, cookiePath: String? = nil, isBlank: Bool = false) {
        self.email = email
        self.cookiePath = cookiePath
        self.isBlank = isBlank
        self.storeID = isBlank ? UUID() : Self.identifier(for: email)
        self.dataStore = WKWebsiteDataStore(forIdentifier: self.storeID)
        super.init()
    }

    func inject(_ cookies: [IsolatedCookie], completion: @escaping () -> Void) {
        let store = dataStore.httpCookieStore
        let group = DispatchGroup()
        for c in cookies {
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: c.name,
                .value: c.value,
                .domain: c.domain,
                .path: c.path,
                .secure: c.secure
            ]
            if c.expires > 0 {
                props[.expires] = Date(timeIntervalSince1970: c.expires)
            }
            if let ss = c.sameSite {
                props[.sameSitePolicy] = ss
            }
            guard let cookie = HTTPCookie(properties: props) else {
                Self.log("\(self.email): cookie 构造失败 \(c.name)")
                continue
            }
            group.enter()
            store.setCookie(cookie) {
                Self.log("\(self.email): setCookie \(c.name) domain=\(c.domain)")
                group.leave()
            }
        }
        group.notify(queue: .main) {
            Self.log("\(self.email): injected \(cookies.count) cookies")
            completion()
        }
    }

    func loadMuse() {
        guard let url = URL(string: "https://muse.ai/") else { return }
        Self.log("\(email): load \(url.absoluteString)")
        webView.load(URLRequest(url: url))
    }

    func navigate(_ input: String) {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text) else { return }
        Self.log("\(email): navigate \(url.absoluteString)")
        webView.load(URLRequest(url: url))
    }

    // 首次（store 无登录 cookie）从 txt 引导注入；之后直接用持久化 store，避免旧 txt 覆盖新登录态
    func prepare(completion: @escaping () -> Void) {
        dataStore.httpCookieStore.getAllCookies { [weak self] existing in
            guard let self = self else { return }
            let hasLogin = existing.contains { c in
                (c.name == "hatch_sess" || c.name == "hatch_gw" || c.name == "datr")
                    && (c.domain.contains("muse.ai") || c.domain.contains("hatch"))
            }
            if hasLogin {
                Self.log("\(self.email): reuse persisted store \(self.storeID) (\(existing.count) cookies)")
                DispatchQueue.main.async { completion() }
                return
            }
            let cookies = self.cookiePath.map { IsolatedCookie.load(path: $0) } ?? []
            if cookies.isEmpty {
                Self.log("\(self.email): no initial cookies, store \(self.storeID)")
                DispatchQueue.main.async { completion() }
            } else {
                self.inject(cookies) { completion() }
            }
        }
    }

    // 自动持久化：实时 cookie 写回 txt + localStorage 写回 data/webdata/<账号>/
    func autoPersist(completion: (() -> Void)? = nil) {
        guard !isBlank else { completion?(); return }
        exportCookies { [weak self] cookies in
            guard let self = self else { completion?(); return }
            if let path = self.cookiePath, !cookies.isEmpty {
                let text = IsolatedCookie.serialize(cookies)
                let old = try? String(contentsOfFile: path, encoding: .utf8)
                if old != text {
                    try? text.write(toFile: path, atomically: true, encoding: .utf8)
                    Self.log("\(self.email): auto-persist cookies=\(cookies.count) -> \(path)")
                }
            }
            self.webView.evaluateJavaScript("JSON.stringify(Object.fromEntries(Object.entries(localStorage)))") { res, _ in
                if let json = res as? String, !json.isEmpty, json != "{}" {
                    let dir = AppPaths.webDataDir(self.email)
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try? json.write(to: dir.appendingPathComponent("localStorage.json"),
                                    atomically: true, encoding: .utf8)
                    Self.log("\(self.email): auto-persist localStorage \(json.count) chars")
                }
                completion?()
            }
        }
    }

    // 导出当前隔离页实时 cookie 状态（含浏览期间服务端刷新的 token）
    func exportCookies(completion: @escaping ([IsolatedCookie]) -> Void) {
        dataStore.httpCookieStore.getAllCookies { all in
            let now = Date().timeIntervalSince1970
            let list: [IsolatedCookie] = all.compactMap { c in
                let exp = c.expiresDate?.timeIntervalSince1970 ?? -1
                if exp > 0 && exp < now { return nil }
                return IsolatedCookie(
                    name: c.name, value: c.value,
                    domain: c.domain.hasPrefix(".") ? c.domain : "." + c.domain,
                    path: c.path,
                    expires: exp, secure: c.isSecure, httpOnly: c.isHTTPOnly, sameSite: nil
                )
            }
            Self.log("\(self.email): exportCookies \(list.count)")
            DispatchQueue.main.async { completion(list) }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loginCheckWork?.cancel()
        autoPersist()
        let work = DispatchWorkItem { [weak self] in self?.checkLogin(attempt: 1) }
        loginCheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Self.log("\(email): didFail \(error.localizedDescription)")
        onError?(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Self.log("\(email): didFailProvisional \(error.localizedDescription)")
        onError?(error.localizedDescription)
    }

    private func checkLogin(attempt: Int) {
        webView.evaluateJavaScript("!!document.querySelector('textarea')") { [weak self] res, err in
            guard let self = self else { return }
            let ok = (res as? Bool) ?? false
            let url = self.webView.url?.absoluteString ?? ""
            if ok || attempt >= 3 {
                Self.log("\(self.email): loginOk=\(ok) attempt=\(attempt) url=\(url) err=\(err?.localizedDescription ?? "")")
                if ok { self.autoPersist() }
                self.onLoginChecked?(ok)
            } else {
                let retry = DispatchWorkItem { [weak self] in self?.checkLogin(attempt: attempt + 1) }
                self.loginCheckWork = retry
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: retry)
            }
        }
    }

    func stop() {
        loginCheckWork?.cancel()
        if !isBlank { autoPersist() }
        webView.stopLoading()
        webView.removeFromSuperview()
    }

    static func log(_ line: String) {
        let text = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
        let path = "/tmp/shanghaoqi_webview.log"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(text.data(using: .utf8) ?? Data())
            handle.closeFile()
        } else {
            try? text.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - 会话池（按邮箱隔离，按 KeepAlive 淘汰）
final class BrowserPool: ObservableObject {
    static let shared = BrowserPool()
    @Published private(set) var sessions: [String: BrowserSession] = [:]

    func session(for email: String?) -> BrowserSession? {
        guard let email = email else { return nil }
        return sessions[email]
    }

    func release(_ email: String) {
        sessions.removeValue(forKey: email)?.stop()
    }

    func releaseAll() {
        for s in sessions.values { s.stop() }
        sessions.removeAll()
    }

    @discardableResult
    func openBlank(named key: String? = nil) -> String {
        let id = key ?? ("__blank_" + UUID().uuidString.prefix(8))
        let s = BrowserSession(email: id, isBlank: true)
        sessions[id] = s
        BrowserSession.log("\(id): blank isolated page opened")
        return id
    }

    func open(email: String, cookiePath: String,
              onDone: @escaping (Bool) -> Void,
              onError: @escaping (String) -> Void) {
        let s = BrowserSession(email: email, cookiePath: cookiePath)
        sessions[email]?.stop()
        s.onLoginChecked = onDone
        s.onError = onError
        _ = s.webView
        sessions[email] = s
        s.prepare {
            if s.webView.url == nil { s.loadMuse() }
        }
    }
}

// MARK: - SwiftUI 承载 WKWebView
struct IsolatedBrowserView: NSViewRepresentable {
    let session: BrowserSession?

    func makeNSView(context: Context) -> NSView {
        guard let s = session else {
            let v = NSView()
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            return v
        }
        s.webView.removeFromSuperview()
        return s.webView
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        nsView.removeFromSuperview()
    }
}
