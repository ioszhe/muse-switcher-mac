import Foundation
import AppKit
import SwiftUI
import WebKit
import CryptoKit

// MARK: - 应用数据目录（遵循 macOS 规范：~/Library/Application Support/MuseSwitcher/data/，支持 MUSE_DATA_DIR 覆盖）
enum AppPaths {
    private static var migrationDone = false

    static var legacyDataDir: URL {
        let exe = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        var dir = exe.deletingLastPathComponent()
        if dir.lastPathComponent == "MacOS" {
            dir = dir.deletingLastPathComponent().deletingLastPathComponent()
        }
        return dir.deletingLastPathComponent().appendingPathComponent("data")
    }

    static var dataDir: URL {
        let fm = FileManager.default
        let target: URL
        let isEnvOverride: Bool
        if let env = ProcessInfo.processInfo.environment["MUSE_DATA_DIR"], !env.isEmpty {
            target = URL(fileURLWithPath: env, isDirectory: true)
            isEnvOverride = true
        } else {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            target = appSupport
                .appendingPathComponent("MuseSwitcher", isDirectory: true)
                .appendingPathComponent("data", isDirectory: true)
            isEnvOverride = false
        }
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        if !migrationDone {
            migrationDone = true
            if !isEnvOverride {
                migrateLegacyIfNeeded(from: legacyDataDir, to: target)
            }
        }
        return target
    }

    private static func migrateLegacyIfNeeded(from legacy: URL, to target: URL) {
        let fm = FileManager.default
        let legacyStd = legacy.standardizedFileURL.path
        let targetStd = target.standardizedFileURL.path
        guard legacyStd != targetStd else { return }
        let targetAccounts = target.appendingPathComponent("accounts.json").path
        guard !fm.fileExists(atPath: targetAccounts) else { return }
        guard fm.fileExists(atPath: legacy.appendingPathComponent("accounts.json").path) else { return }
        guard let items = try? fm.contentsOfDirectory(atPath: legacy.path) else { return }

        for item in items {
            let src = legacy.appendingPathComponent(item)
            let dst = target.appendingPathComponent(item)
            if !fm.fileExists(atPath: dst.path) {
                try? fm.copyItem(at: src, to: dst)
            }
        }

        // 将 accounts.json 中指向旧 data/ 目录的 secret 路径重写为新目录
        let accountsURL = target.appendingPathComponent("accounts.json")
        if let data = try? Data(contentsOf: accountsURL),
           var arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            let oldPrefix = legacyStd.hasSuffix("/") ? legacyStd : legacyStd + "/"
            let newPrefix = targetStd.hasSuffix("/") ? targetStd : targetStd + "/"
            var changed = false
            for i in arr.indices {
                if let sec = arr[i]["secret"] as? String, sec.hasPrefix(oldPrefix) {
                    arr[i]["secret"] = newPrefix + String(sec.dropFirst(oldPrefix.count))
                    changed = true
                }
            }
            if changed, let updated = try? JSONSerialization.data(withJSONObject: arr, options: [.prettyPrinted]) {
                try? updated.write(to: accountsURL, options: .atomic)
            }
        }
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

    // 从 ego 重新同步时，将最新导出的源文件覆盖同步到 runtime_cookies
    @discardableResult
    static func replaceRuntimeCookie(email: String, sourcePath: String?) -> String? {
        guard let src = sourcePath, !src.isEmpty,
              FileManager.default.fileExists(atPath: src) else { return nil }
        let dest = runtimeCookiePath(email)
        try? FileManager.default.createDirectory(at: runtimeCookieDir, withIntermediateDirectories: true)
        if let content = try? String(contentsOfFile: src, encoding: .utf8) {
            try? content.write(to: dest, atomically: true, encoding: .utf8)
            BrowserSession.log("\(email): replace runtime cookie from ego sync \(dest.path)")
            return dest.path
        }
        return nil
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
                .trimmingCharacters(in: .whitespacesAndNewlines)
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

// MARK: - 独立弹窗窗口（保留隔离 dataStore / window.opener，不刷新主网页）
final class PopupWindowController: NSObject, ObservableObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    let webView: WKWebView
    let accountLabel: String
    private weak var ownerSession: BrowserSession?
    private var window: NSWindow?
    private var urlObservation: NSKeyValueObservation?
    private var titleObservation: NSKeyValueObservation?
    private var backObservation: NSKeyValueObservation?
    private var forwardObservation: NSKeyValueObservation?
    private var onClose: ((UUID) -> Void)?

    @Published var currentURL: String = ""
    @Published var pageTitle: String = ""
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false

    init(configuration: WKWebViewConfiguration, initialURL: URL?, accountLabel: String,
         ownerSession: BrowserSession, onClose: @escaping (UUID) -> Void) {
        self.accountLabel = accountLabel
        self.ownerSession = ownerSession
        self.onClose = onClose
        self.currentURL = initialURL?.absoluteString ?? ""
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.autoresizingMask = [.width, .height]

        urlObservation = webView.observe(\.url, options: [.initial, .new]) { [weak self] w, _ in
            let str = w.url?.absoluteString ?? ""
            DispatchQueue.main.async {
                guard let self = self, !str.isEmpty, self.currentURL != str else { return }
                self.currentURL = str
            }
        }
        titleObservation = webView.observe(\.title, options: [.initial, .new]) { [weak self] w, _ in
            let t = w.title ?? ""
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.pageTitle = t
                if !t.isEmpty {
                    self.window?.title = "\(self.accountLabel) · \(t)"
                }
            }
        }
        backObservation = webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.canGoBack
            DispatchQueue.main.async { self?.canGoBack = v }
        }
        forwardObservation = webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.canGoForward
            DispatchQueue.main.async { self?.canGoForward = v }
        }
    }

    func show() {
        let content = PopupContentView(controller: self)
        let host = NSHostingView(rootView: content)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "\(accountLabel) · 弹窗"
        win.minSize = NSSize(width: 480, height: 360)
        win.contentView = host
        win.delegate = self
        win.isReleasedWhenClosed = false
        win.titlebarAppearsTransparent = false

        if let parent = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0 !== win }) {
            let pf = parent.frame
            let wf = win.frame
            let x = pf.midX - wf.width / 2
            let y = pf.midY - wf.height / 2
            win.setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            win.center()
        }
        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func navigate(_ input: String) {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if !text.contains("://") { text = "https://" + text }
        let parsed = URL(string: text)
            ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap { URL(string: $0) }
        guard let url = parsed, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return }
        currentURL = url.absoluteString
        BrowserSession.log("\(accountLabel): popup navigate \(url.absoluteString)")
        webView.load(URLRequest(url: url))
    }

    func reload() {
        if webView.url != nil {
            webView.reload()
        } else if !currentURL.isEmpty {
            navigate(currentURL)
        }
    }

    func close() {
        window?.close()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ownerSession?.autoPersistCookiesOnly()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        return ownerSession?.openPopup(configuration: configuration, initialURL: navigationAction.request.url)
    }

    func webViewDidClose(_ webView: WKWebView) {
        BrowserSession.log("\(accountLabel): popup window.close()")
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        urlObservation?.invalidate()
        titleObservation?.invalidate()
        backObservation?.invalidate()
        forwardObservation?.invalidate()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        ownerSession?.autoPersistCookiesOnly()
        let callback = onClose
        onClose = nil
        window = nil
        callback?(id)
    }
}

private struct PopupWebViewHost: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

private struct PopupContentView: View {
    @ObservedObject var controller: PopupWindowController
    @State private var addressDraft = ""
    @FocusState private var isEditingURL: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("隔离弹窗")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(Color(red: 0.00, green: 0.42, blue: 0.88))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.blue.opacity(0.08), in: Capsule())

                Button { if controller.webView.canGoBack { controller.webView.goBack() } } label: {
                    Image(systemName: "chevron.left").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(!controller.canGoBack)
                .opacity(controller.canGoBack ? 1 : 0.35)
                .help("后退")

                Button { if controller.webView.canGoForward { controller.webView.goForward() } } label: {
                    Image(systemName: "chevron.right").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(!controller.canGoForward)
                .opacity(controller.canGoForward ? 1 : 0.35)
                .help("前进")

                TextField("输入网址后回车", text: $addressDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 26)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.gray.opacity(0.22), lineWidth: 0.8))
                    .focused($isEditingURL)
                    .onSubmit {
                        controller.navigate(addressDraft)
                        isEditingURL = false
                    }
                    .help(controller.currentURL)

                Button("前往") {
                    controller.navigate(addressDraft)
                    isEditingURL = false
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Color(red: 0.00, green: 0.42, blue: 0.88))
                .buttonStyle(.plain)
                .padding(.horizontal, 6)

                Button {
                    guard !controller.currentURL.isEmpty else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(controller.currentURL, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .disabled(controller.currentURL.isEmpty)
                .help("复制当前链接")

                Button { controller.reload() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("刷新")

                Button("关闭") { controller.close() }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.secondary)
                    .buttonStyle(.plain)
                    .padding(.horizontal, 6)
            }
            .padding(.horizontal, 10)
            .frame(height: 42)
            .background(Color(NSColor.windowBackgroundColor))
            .overlay(Rectangle().fill(Color.gray.opacity(0.18)).frame(height: 0.8), alignment: .bottom)

            PopupWebViewHost(webView: controller.webView)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { addressDraft = controller.currentURL }
        .onChange(of: controller.currentURL) { newValue in
            if !isEditingURL { addressDraft = newValue }
        }
        .onChange(of: isEditingURL) { editing in
            if !editing && !controller.currentURL.isEmpty {
                addressDraft = controller.currentURL
            }
        }
    }
}

// MARK: - 单账号隔离会话：按账号 UUID 持久化 WKWebsiteDataStore + 自动落盘
final class BrowserSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let email: String
    let cookiePath: String?
    let isBlank: Bool
    private let dataStore: WKWebsiteDataStore
    private let storeID: UUID
    private var loginCheckWork: DispatchWorkItem?
    private var urlObservation: NSKeyValueObservation?
    private var backObservation: NSKeyValueObservation?
    private var forwardObservation: NSKeyValueObservation?
    private var popups: [UUID: PopupWindowController] = [:]

    @Published var currentURL: String = ""
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false

    var onLoginChecked: ((Bool) -> Void)?
    var onError: ((String) -> Void)?

    private(set) lazy var webView: WKWebView = {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = dataStore
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        let saved = try? String(contentsOfFile: AppPaths.webDataDir(email)
            .appendingPathComponent("localStorage.json").path, encoding: .utf8)
        if let raw = saved, !raw.isEmpty,
           let escaped = raw.replacingOccurrences(of: "\\", with: "\\\\")
               .replacingOccurrences(of: "'", with: "\\'")
               .replacingOccurrences(of: "\n", with: "\\n").data(using: .utf8),
           let script = String(data: escaped, encoding: .utf8) {
            let restore = WKUserScript(
                source: "try{if(location.hostname.indexOf('muse.ai')>=0){var d=JSON.parse('\(script)');Object.keys(d).forEach(function(k){localStorage.setItem(k,d[k]);});}}catch(e){}",
                injectionTime: .atDocumentStart, forMainFrameOnly: true)
            cfg.userContentController.addUserScript(restore)
        }
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.autoresizingMask = [.width, .height]
        urlObservation = wv.observe(\.url, options: [.initial, .new]) { [weak self] w, _ in
            let str = w.url?.absoluteString ?? ""
            DispatchQueue.main.async {
                guard let self = self, self.currentURL != str else { return }
                self.currentURL = str
            }
        }
        backObservation = wv.observe(\.canGoBack, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.canGoBack
            DispatchQueue.main.async { self?.canGoBack = v }
        }
        forwardObservation = wv.observe(\.canGoForward, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.canGoForward
            DispatchQueue.main.async { self?.canGoForward = v }
        }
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
            let domain = c.name.hasPrefix("__Host-")
                ? c.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                : c.domain
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: c.name,
                .value: c.value,
                .domain: domain,
                .path: c.name.hasPrefix("__Host-") ? "/" : c.path,
                .secure: c.name.hasPrefix("__Host-") ? true : c.secure
            ]
            if c.httpOnly {
                props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
            }
            if c.expires > 0 {
                props[.expires] = Date(timeIntervalSince1970: c.expires)
            }
            if let ss = c.sameSite?.lowercased() {
                if ss == "lax" {
                    props[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax
                } else if ss == "strict" {
                    props[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict
                }
            }
            guard let cookie = HTTPCookie(properties: props) else {
                Self.log("\(self.email): cookie 构造失败 \(c.name) domain=\(domain)")
                continue
            }
            group.enter()
            store.setCookie(cookie) {
                Self.log("\(self.email): setCookie \(c.name) domain=\(domain)")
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
        currentURL = url.absoluteString
        Self.log("\(email): load \(url.absoluteString)")
        webView.load(URLRequest(url: url))
    }

    @discardableResult
    func navigate(_ input: String) -> Bool {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if !text.contains("://") { text = "https://" + text }
        let parsed = URL(string: text)
            ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap { URL(string: $0) }
        guard let url = parsed, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            Self.log("\(email): invalid url input=\(input)")
            onError?("无效地址: \(input)")
            return false
        }
        currentURL = url.absoluteString
        Self.log("\(email): navigate \(url.absoluteString)")
        webView.load(URLRequest(url: url))
        return true
    }

    func reload() {
        if webView.url != nil {
            Self.log("\(email): reload \(webView.url?.absoluteString ?? "")")
            webView.reload()
        } else if !currentURL.isEmpty {
            _ = navigate(currentURL)
        } else if !isBlank {
            loadMuse()
        }
    }

    func goBack() {
        if webView.canGoBack { webView.goBack() }
    }

    func goForward() {
        if webView.canGoForward { webView.goForward() }
    }

    // 首次（store 无登录 cookie）从 txt 引导注入；之后直接用持久化 store，避免旧 txt 覆盖新登录态
    func prepare(completion: @escaping () -> Void) {
        dataStore.httpCookieStore.getAllCookies { [weak self] existing in
            guard let self = self else { return }
            let hasLogin = existing.contains { c in
                (c.name == "hatch_sess" || c.name == "hatch_gw" || c.name == "datr")
                    && (c.domain.contains("muse.ai") || c.domain.contains("hatch"))
            }
            let cookies = self.cookiePath.map { IsolatedCookie.load(path: $0) } ?? []
            if hasLogin {
                // 若持久化 store 已有 muse.ai 登录态，检查是否缺少 meta.com 的 fs 登录态；缺失时一并补注全部 meta.com SSO cookie（保证 datr 与 fs 成对有效）
                let existingHasMetaSession = existing.contains { c in
                    c.name == "fs" && c.domain.lowercased().contains("meta.com")
                }
                let fileMetaCookies = cookies.filter { $0.domain.lowercased().contains("meta.com") }
                let toInject: [IsolatedCookie]
                if !existingHasMetaSession && !fileMetaCookies.isEmpty {
                    toInject = fileMetaCookies
                } else {
                    let existingTrimmed = Set(existing.map { "\($0.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")))|\($0.name)" })
                    toInject = fileMetaCookies.filter { c in
                        let k = "\(c.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")))|\(c.name)"
                        return !existingTrimmed.contains(k)
                    }
                }
                if toInject.isEmpty {
                    Self.log("\(self.email): reuse persisted store \(self.storeID) (\(existing.count) cookies)")
                    DispatchQueue.main.async { completion() }
                } else {
                    Self.log("\(self.email): supplement \(toInject.count) meta.com cookies into store \(self.storeID)")
                    self.inject(toInject) { completion() }
                }
                return
            }
            if cookies.isEmpty {
                Self.log("\(self.email): no initial cookies, store \(self.storeID)")
                DispatchQueue.main.async { completion() }
            } else {
                self.inject(cookies) { completion() }
            }
        }
    }

    // 仅持久化共享 dataStore 的 cookie，不覆盖 muse.ai 的 localStorage.json
    func autoPersistCookiesOnly(completion: (() -> Void)? = nil) {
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
            completion?()
        }
    }

    // 自动持久化：实时 cookie 写回 txt + 仅在 muse.ai 域名下把 localStorage 写回 data/webdata/<账号>/
    func autoPersist(completion: (() -> Void)? = nil) {
        guard !isBlank else { completion?(); return }
        autoPersistCookiesOnly { [weak self] in
            guard let self = self else { completion?(); return }
            let host = self.webView.url?.host?.lowercased() ?? ""
            guard host.contains("muse.ai") else {
                completion?()
                return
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
                    domain: c.domain,
                    path: c.path,
                    expires: exp, secure: c.isSecure, httpOnly: c.isHTTPOnly,
                    sameSite: c.sameSitePolicy?.rawValue
                )
            }
            Self.log("\(self.email): exportCookies \(list.count)")
            DispatchQueue.main.async { completion(list) }
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if let u = webView.url?.absoluteString, !u.isEmpty {
            DispatchQueue.main.async { self.currentURL = u }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let u = webView.url?.absoluteString, !u.isEmpty {
            DispatchQueue.main.async { self.currentURL = u }
        }
    }

    @discardableResult
    func openPopup(configuration: WKWebViewConfiguration, initialURL: URL?) -> WKWebView {
        let popup = PopupWindowController(
            configuration: configuration,
            initialURL: initialURL,
            accountLabel: isBlank ? "空白页" : email,
            ownerSession: self
        ) { [weak self] id in
            self?.popups.removeValue(forKey: id)
        }
        popups[popup.id] = popup
        Self.log("\(email): open popup \(initialURL?.absoluteString ?? "(blank)")")
        popup.show()
        return popup.webView
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        return openPopup(configuration: configuration, initialURL: navigationAction.request.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let u = webView.url?.absoluteString, !u.isEmpty {
            DispatchQueue.main.async { self.currentURL = u }
        }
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

    func stop(persist: Bool = true) {
        loginCheckWork?.cancel()
        urlObservation?.invalidate()
        backObservation?.invalidate()
        forwardObservation?.invalidate()
        let activePopups = Array(popups.values)
        popups.removeAll()
        for p in activePopups { p.close() }
        if persist && !isBlank { autoPersist() }
        webView.stopLoading()
        webView.removeFromSuperview()
    }

    static func log(_ line: String) {
        let text = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
        let path = AppPaths.dataDir.appendingPathComponent("webview.log").path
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

    func release(_ email: String, persist: Bool = true) {
        sessions.removeValue(forKey: email)?.stop(persist: persist)
    }

    func resetStore(for email: String, sourceCookiePath: String?, completion: @escaping () -> Void) {
        // 先保留当前设备唯一标识 cookie（如 datr / hatch_native_auth_device / __Host-hatch_one_tap / ig_did）
        let deviceCookieNames: Set<String> = [
            "datr", "hatch_native_auth_device", "__Host-hatch_one_tap", "ig_did"
        ]
        let rtPath = AppPaths.runtimeCookiePath(email)
        let savedRuntime = IsolatedCookie.load(path: rtPath.path)
        let savedDeviceCookies = savedRuntime.filter { deviceCookieNames.contains($0.name) }

        // 关闭现有实例且不回写旧运行态，避免异步落盘覆盖刚清理的文件
        release(email, persist: false)
        // 删除 runtime_cookies；保留 data/webdata/<email>/localStorage.json（内含 hatch:debug:device-id）
        try? FileManager.default.removeItem(at: rtPath)

        // 生成新的 runtime_cookies：以源文件为准，若源文件缺失某些设备 ID cookie 则回填保留
        if let src = sourceCookiePath, !src.isEmpty, FileManager.default.fileExists(atPath: src) {
            var merged = IsolatedCookie.load(path: src)
            let srcKeys = Set(merged.map { "\($0.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")))|\($0.name)" })
            for dc in savedDeviceCookies {
                let k = "\(dc.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")))|\(dc.name)"
                if !srcKeys.contains(k) {
                    merged.append(dc)
                }
            }
            if !merged.isEmpty {
                try? FileManager.default.createDirectory(at: AppPaths.runtimeCookieDir, withIntermediateDirectories: true)
                try? IsolatedCookie.serialize(merged).write(to: rtPath, atomically: true, encoding: .utf8)
                BrowserSession.log("\(email): reset runtime cookie (preserved device IDs, total=\(merged.count))")
            }
        }

        let id = BrowserSession.identifier(for: email)
        let store = WKWebsiteDataStore(forIdentifier: id)
        // 仅清理 Cookie 和缓存，保留 localStorage 中的设备标识
        let clearTypes: Set<String> = [
            WKWebsiteDataTypeCookies,
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeOfflineWebApplicationCache,
            WKWebsiteDataTypeFetchCache,
            WKWebsiteDataTypeServiceWorkerRegistrations,
            WKWebsiteDataTypeSessionStorage
        ]
        store.removeData(ofTypes: clearTypes, modifiedSince: .distantPast) {
            BrowserSession.log("\(email): store \(id) cookies/cache cleared (localStorage & device-id preserved)")
            DispatchQueue.main.async { completion() }
        }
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
