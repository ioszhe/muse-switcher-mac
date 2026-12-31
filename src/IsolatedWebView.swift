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

    // 原始导出 cookie 目录（与 cookie_export.py 一致，保留 @._-）
    static var cookiesDir: URL {
        dataDir.appendingPathComponent("cookies", isDirectory: true)
    }

    static func sourceCookiePath(_ email: String) -> URL {
        let safe = email.map { ch in
            (ch.isLetter || ch.isNumber || ch == "@" || ch == "." || ch == "_" || ch == "-") ? ch : "_"
        }.reduce("") { $0 + String($1) }
        return cookiesDir.appendingPathComponent("\(safe).txt")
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
struct IsolatedCookie: Identifiable, Equatable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expires: Double
    let secure: Bool
    let httpOnly: Bool
    let sameSite: String?

    var id: String { "\(domain)|\(path)|\(name)" }

    var normalizedDomain: String {
        let d = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return d.hasPrefix(".") ? String(d.dropFirst()) : d
    }

    var isExpired: Bool {
        expires > 0 && expires < Date().timeIntervalSince1970
    }

    static func normalizeDomainPatterns(_ raw: String) -> [String] {
        let seps = CharacterSet(charactersIn: ",，;； \t\r\n")
        var result: [String] = []
        var seen = Set<String>()
        for piece in raw.components(separatedBy: seps) {
            var s = piece.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !s.isEmpty else { continue }
            if s == "*" || s == "all" || s == "全部" {
                return ["*"]
            }
            if s.contains("://"), let url = URL(string: s), let host = url.host?.lowercased() {
                s = host
            } else {
                if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
                if let q = s.firstIndex(of: "?") { s = String(s[..<q]) }
                if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
                if let colon = s.firstIndex(of: ":") { s = String(s[..<colon]) }
            }
            while s.hasPrefix(".") { s.removeFirst() }
            guard !s.isEmpty, !seen.contains(s) else { continue }
            seen.insert(s)
            result.append(s)
        }
        return result
    }

    static func matchesDomain(_ domain: String, patterns: [String]) -> Bool {
        if patterns.isEmpty || patterns.contains("*") { return true }
        var host = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while host.hasPrefix(".") { host.removeFirst() }
        for rawP in patterns {
            var p = rawP.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if p == "*" { return true }
            while p.hasPrefix(".") { p.removeFirst() }
            guard !p.isEmpty else { continue }
            if p.contains(".") {
                if host == p || host.hasSuffix("." + p) { return true }
            } else {
                if host.contains(p) { return true }
            }
        }
        return false
    }

    static func parseJSON(_ raw: String, defaultDomain: String = "muse.ai", skipExpired: Bool = true) -> [IsolatedCookie]? {
        let ns = raw as NSString
        let loc = ns.range(of: "[").location
        guard loc != NSNotFound,
              let data = ns.substring(from: loc).data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        let now = Date().timeIntervalSince1970
        let fallback = defaultDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        return arr.compactMap { d in
            guard let name = d["name"] as? String, !name.isEmpty else { return nil }
            let value = (d["value"] as? String) ?? String(describing: d["value"] ?? "")
            let expNum = (d["expires"] as? NSNumber) ?? (d["expirationDate"] as? NSNumber)
            let exp = expNum?.doubleValue ?? -1
            if skipExpired && exp > 0 && exp < now { return nil }
            let rawDomain = ((d["domain"] as? String) ?? fallback)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let domain = rawDomain.isEmpty ? "muse.ai" : rawDomain
            let sameSiteRaw = (d["sameSite"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedSS: String?
            switch sameSiteRaw?.lowercased() {
            case "lax": normalizedSS = "Lax"
            case "strict": normalizedSS = "Strict"
            case "none", "no_restriction": normalizedSS = "None"
            case "": normalizedSS = nil
            default: normalizedSS = sameSiteRaw
            }
            return IsolatedCookie(
                name: name, value: value, domain: domain,
                path: (d["path"] as? String) ?? "/",
                expires: exp,
                secure: (d["secure"] as? Bool) ?? false,
                httpOnly: (d["httpOnly"] as? Bool) ?? false,
                sameSite: normalizedSS
            )
        }
    }

    static func load(path: String) -> [IsolatedCookie] {
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return parseJSON(raw) ?? []
    }

    func makeHTTPCookie() -> HTTPCookie? {
        let isHost = name.hasPrefix("__Host-")
        let isSecurePrefix = name.hasPrefix("__Secure-")
        let targetDomain = isHost
            ? domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            : domain
        var props: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: targetDomain,
            .path: isHost ? "/" : (path.isEmpty ? "/" : path),
            .secure: (isHost || isSecurePrefix) ? true : secure
        ]
        if httpOnly {
            props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
        }
        if expires > 0 {
            props[.expires] = Date(timeIntervalSince1970: expires)
        }
        if let ss = sameSite?.lowercased() {
            if ss == "lax" {
                props[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax
            } else if ss == "strict" {
                props[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict
            }
        }
        return HTTPCookie(properties: props)
    }

    init(name: String, value: String, domain: String, path: String,
         expires: Double, secure: Bool, httpOnly: Bool, sameSite: String?) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expires = expires
        self.secure = secure
        self.httpOnly = httpOnly
        self.sameSite = sameSite
    }

    init(httpCookie c: HTTPCookie) {
        self.name = c.name
        self.value = c.value
        self.domain = c.domain
        self.path = c.path
        self.expires = c.expiresDate?.timeIntervalSince1970 ?? -1
        self.secure = c.isSecure
        self.httpOnly = c.isHTTPOnly
        self.sameSite = c.sameSitePolicy?.rawValue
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

    // Google / 通用邮箱登录态核心凭证
    static let googleCredentialNames: Set<String> = [
        "__Secure-1PSID", "__Secure-3PSID", "SID", "SAPISID", "__Secure-1PAPISID", "OSID", "__Secure-OSID", "LSID"
    ]

    static func googleLoginExpiry(path: String) -> (date: Date, name: String)? {
        let now = Date().timeIntervalSince1970
        return load(path: path)
            .filter { googleCredentialNames.contains($0.name) && $0.expires > now }
            .min { $0.expires < $1.expires }
            .map { (Date(timeIntervalSince1970: $0.expires), $0.name) }
    }
}

// MARK: - 下载管理器（支持 WKDownload、Content-Disposition、blob:/data: 分块下载与右键保存视频）
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) {
        self.target = target
        super.init()
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

final class DownloadableWKWebView: WKWebView {
    weak var downloadManager: WebDownloadManager?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let dm = downloadManager else { return }
        let isMediaMenu = menu.items.contains { item in
            let id = item.identifier?.rawValue.lowercased() ?? ""
            let title = item.title.lowercased()
            return id.contains("video") || id.contains("media")
                || title.contains("视频") || title.contains("video")
                || title.contains("画中画") || title.contains("picture in picture")
        }
        if isMediaMenu {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "保存视频…", action: #selector(saveContextVideo(_:)), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
            _ = dm
        }
    }

    @objc private func saveContextVideo(_ sender: Any?) {
        downloadManager?.downloadContextVideo(from: self)
    }
}

final class WebDownloadManager: NSObject, WKDownloadDelegate, WKScriptMessageHandler {
    static let handlerName = "museDownload"

    private final class DownloadTask {
        let download: WKDownload
        let suggestedFilename: String
        var destinationURL: URL?
        var completed = false
        weak var emptyPopup: PopupWindowController?
        init(download: WKDownload, suggestedFilename: String, emptyPopup: PopupWindowController? = nil) {
            self.download = download
            self.suggestedFilename = suggestedFilename
            self.emptyPopup = emptyPopup
        }
    }

    private final class StreamedDownload {
        let id: String
        var filename: String
        let mimeType: String
        let tempURL: URL
        var handle: FileHandle?
        var receivedBytes: Int64 = 0
        init(id: String, filename: String, mimeType: String, tempURL: URL, handle: FileHandle?) {
            self.id = id
            self.filename = filename
            self.mimeType = mimeType
            self.tempURL = tempURL
            self.handle = handle
        }
    }

    static let injectedScript: String = #"""
(function() {
  var __museLocHref = '';
  var __museLocHost = '';
  try {
    __museLocHref = String((window.location && window.location.href) || '');
    __museLocHost = String((window.location && window.location.hostname) || '');
  } catch (e) {}
  if (/^(blob:|data:|about:)/i.test(__museLocHref)) return;
  if (/(^|\.)(accounts|myaccount|gds|consent)\.google\.com$/i.test(__museLocHost)) return;
  if (window.__museDownloadHookInstalled) return;
  window.__museDownloadHookInstalled = true;

  var activeBlobURLs = new Set();
  var origCreateObjectURL = URL.createObjectURL ? URL.createObjectURL.bind(URL) : null;
  var origRevokeObjectURL = URL.revokeObjectURL ? URL.revokeObjectURL.bind(URL) : null;
  var pendingRevokes = new Set();

  if (origRevokeObjectURL) {
    URL.revokeObjectURL = function(url) {
      if (typeof url === 'string' && activeBlobURLs.has(url)) {
        pendingRevokes.add(url);
        return;
      }
      return origRevokeObjectURL(url);
    };
  }

  function post(msg) {
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.museDownload) {
        window.webkit.messageHandlers.museDownload.postMessage(msg);
        return true;
      }
    } catch (e) {}
    return false;
  }

  function finishBlobUse(url) {
    activeBlobURLs.delete(url);
    if (pendingRevokes.has(url)) {
      pendingRevokes.delete(url);
      if (origRevokeObjectURL) {
        try { origRevokeObjectURL(url); } catch (e) {}
      }
    }
  }

  function readChunkAsBase64(blobSlice) {
    return new Promise(function(resolve, reject) {
      var reader = new FileReader();
      reader.onload = function() {
        var r = String(reader.result || '');
        var idx = r.indexOf(',');
        resolve(idx >= 0 ? r.slice(idx + 1) : r);
      };
      reader.onerror = function() {
        reject(reader.error || new Error('FileReader error'));
      };
      reader.readAsDataURL(blobSlice);
    });
  }

  function guessFilename(rawName, href, mime) {
    var name = (rawName || '').trim();
    if (!name && href && /^https?:/i.test(href)) {
      try {
        var u = new URL(href);
        var seg = u.pathname.split('/').pop() || '';
        if (seg) name = decodeURIComponent(seg);
      } catch (e) {}
    }
    if (!name) {
      if (mime && mime.indexOf('video/webm') === 0) name = 'muse-video.webm';
      else if (mime && mime.indexOf('video/quicktime') === 0) name = 'muse-video.mov';
      else if (mime && mime.indexOf('video/') === 0) name = 'muse-video.mp4';
      else if (mime && mime.indexOf('image/png') === 0) name = 'muse-image.png';
      else if (mime && mime.indexOf('image/jpeg') === 0) name = 'muse-image.jpg';
      else if (mime && mime.indexOf('image/webp') === 0) name = 'muse-image.webp';
      else name = 'download';
    }
    return name;
  }

  function streamUrlToNative(href, filename) {
    var id = 'dl_' + Date.now() + '_' + Math.random().toString(36).slice(2, 10);
    var isBlob = typeof href === 'string' && href.indexOf('blob:') === 0;
    if (isBlob) activeBlobURLs.add(href);

    fetch(href).then(function(resp) {
      if (!resp.ok) throw new Error('HTTP ' + resp.status);
      return resp.blob();
    }).then(async function(blob) {
      var mime = blob.type || '';
      var finalName = guessFilename(filename, href, mime);
      post({ action: 'start', id: id, filename: finalName, mime: mime, size: blob.size });
      var chunkSize = 1024 * 1024;
      for (var offset = 0; offset < blob.size; offset += chunkSize) {
        var b64 = await readChunkAsBase64(blob.slice(offset, offset + chunkSize));
        post({ action: 'chunk', id: id, data: b64 });
      }
      post({ action: 'finish', id: id });
    }).catch(function(err) {
      post({ action: 'error', id: id, message: String(err && err.message ? err.message : err) });
    }).finally(function() {
      if (isBlob) finishBlobUse(href);
    });
  }

  window.__museStreamDownload = streamUrlToNative;

  function maybeHandleAnchor(a) {
    if (!a || !a.href) return false;
    var rawHref = a.getAttribute('href') || a.href;
    if (!rawHref) return false;
    var hasDownload = a.hasAttribute('download');
    var downloadName = hasDownload ? (a.getAttribute('download') || '') : '';

    if (hasDownload && (rawHref.indexOf('blob:') === 0 || rawHref.indexOf('data:') === 0)) {
      streamUrlToNative(rawHref, downloadName);
      return true;
    }

    if (hasDownload && /^https?:/i.test(a.href)) {
      try {
        var u = new URL(a.href, location.href);
        if (u.origin !== location.origin) {
          post({ action: 'url', url: u.href, filename: guessFilename(downloadName, u.href, '') });
          return true;
        }
      } catch (e) {}
    }
    return false;
  }

  var origClick = HTMLAnchorElement.prototype.click;
  HTMLAnchorElement.prototype.click = function() {
    if (maybeHandleAnchor(this)) return;
    return origClick.apply(this, arguments);
  };

  document.addEventListener('click', function(e) {
    if (!e || !e.target || typeof e.target.closest !== 'function') return;
    var a = e.target.closest('a');
    if (!a) return;
    if (maybeHandleAnchor(a)) {
      e.preventDefault();
      e.stopPropagation();
    }
  }, true);

  function extractVideoSrc(video) {
    if (!video) return '';
    if (video.currentSrc) return video.currentSrc;
    if (video.src) return video.src;
    var source = video.querySelector('source[src]');
    return source ? (source.src || source.getAttribute('src') || '') : '';
  }

  window.__museLastVideoSrc = '';
  document.addEventListener('contextmenu', function(e) {
    var src = '';
    try {
      var el = e.target;
      var video = (el && el.tagName === 'VIDEO') ? el : (el && typeof el.closest === 'function' ? el.closest('video') : null);
      if (!video && el && typeof el.getBoundingClientRect === 'function') {
        var videos = document.querySelectorAll('video');
        var x = e.clientX, y = e.clientY;
        for (var i = 0; i < videos.length; i++) {
          var r = videos[i].getBoundingClientRect();
          if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) {
            video = videos[i];
            break;
          }
        }
      }
      src = extractVideoSrc(video);
    } catch (err) {}
    window.__museLastVideoSrc = src || '';
  }, true);

  window.__museGetContextVideoSrc = function() {
    if (window.__museLastVideoSrc) return window.__museLastVideoSrc;
    var videos = document.querySelectorAll('video');
    for (var i = videos.length - 1; i >= 0; i--) {
      var s = extractVideoSrc(videos[i]);
      if (s) return s;
    }
    return '';
  };

  // Preserve reference just in case
  window.__museOrigCreateObjectURL = origCreateObjectURL;
})();
"""#

    weak var ownerSession: BrowserSession?
    private var lastSaveDirectory: URL?
    private var activeDownloads: [ObjectIdentifier: DownloadTask] = [:]
    private var streamedDownloads: [String: StreamedDownload] = [:]
    private var suggestedFilenameByURL: [String: String] = [:]

    var accountLabel: String {
        guard let s = ownerSession else { return "隔离页" }
        return s.isBlank ? "空白页" : s.email
    }

    init(ownerSession: BrowserSession) {
        self.ownerSession = ownerSession
        super.init()
    }

    private func emitStatus(_ message: String) {
        BrowserSession.log("\(accountLabel): \(message)")
        DispatchQueue.main.async { [weak self] in
            self?.ownerSession?.onStatus?(message)
        }
    }

    func handleNavigationAction(_ navigationAction: WKNavigationAction,
                                decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func handleNavigationResponse(_ navigationResponse: WKNavigationResponse,
                                  decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let isAttachment: Bool
        if let http = navigationResponse.response as? HTTPURLResponse {
            let disp = (http.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased()
            isAttachment = disp.contains("attachment")
        } else {
            isAttachment = false
        }
        if isAttachment || (navigationResponse.isForMainFrame && !navigationResponse.canShowMIMEType) {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func attach(download: WKDownload, from popup: PopupWindowController? = nil) {
        download.delegate = self
        let urlStr = download.originalRequest?.url?.absoluteString ?? ""
        let hint = suggestedFilenameByURL.removeValue(forKey: urlStr) ?? ""
        let blankPopup = (popup?.webView.url == nil) ? popup : nil
        activeDownloads[ObjectIdentifier(download)] = DownloadTask(
            download: download,
            suggestedFilename: hint,
            emptyPopup: blankPopup
        )
        emitStatus("准备下载: \(hint.isEmpty ? (download.originalRequest?.url?.lastPathComponent ?? "文件") : hint)")
    }

    func startDownload(urlString: String, suggestedFilename: String = "", in webView: WKWebView) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            emitStatus("未找到可下载的视频地址")
            return
        }
        if trimmed.hasPrefix("blob:") || trimmed.hasPrefix("data:") {
            guard let urlJSON = jsonStringLiteral(trimmed),
                  let nameJSON = jsonStringLiteral(suggestedFilename) else { return }
            webView.evaluateJavaScript("window.__museStreamDownload && window.__museStreamDownload(\(urlJSON), \(nameJSON));") { [weak self] _, err in
                if let err = err {
                    self?.emitStatus("下载启动失败: \(err.localizedDescription)")
                }
            }
            return
        }
        guard let url = URL(string: trimmed) else {
            emitStatus("无效下载地址: \(trimmed)")
            return
        }
        if !suggestedFilename.isEmpty {
            suggestedFilenameByURL[url.absoluteString] = suggestedFilename
        }
        var request = URLRequest(url: url)
        if let referer = webView.url?.absoluteString, !referer.isEmpty {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        webView.startDownload(using: request) { [weak self] download in
            self?.attach(download: download)
        }
    }

    func downloadContextVideo(from webView: WKWebView) {
        webView.evaluateJavaScript("window.__museGetContextVideoSrc ? window.__museGetContextVideoSrc() : ''") { [weak self] res, err in
            guard let self = self else { return }
            if let err = err {
                self.emitStatus("获取视频地址失败: \(err.localizedDescription)")
                return
            }
            let src = (res as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if src.isEmpty {
                self.emitStatus("未检测到可保存的视频")
                return
            }
            self.startDownload(urlString: src, suggestedFilename: "", in: webView)
        }
    }

    private func jsonStringLiteral(_ value: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let arr = String(data: data, encoding: .utf8) else { return nil }
        return "(\(arr)[0])"
    }

    // MARK: WKScriptMessageHandler
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.handlerName,
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }

        switch action {
        case "url":
            guard let urlStr = body["url"] as? String else { return }
            let filename = body["filename"] as? String ?? ""
            guard let wv = message.webView ?? ownerSession?.webView else { return }
            startDownload(urlString: urlStr, suggestedFilename: filename, in: wv)

        case "start":
            guard let id = body["id"] as? String else { return }
            let filename = body["filename"] as? String ?? "download"
            let mime = body["mime"] as? String ?? ""
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("muse_dl_\(UUID().uuidString).tmp")
            FileManager.default.createFile(atPath: tempURL.path, contents: nil)
            let handle = try? FileHandle(forWritingTo: tempURL)
            streamedDownloads[id] = StreamedDownload(
                id: id, filename: filename, mimeType: mime, tempURL: tempURL, handle: handle
            )
            emitStatus("正在读取下载数据: \(sanitizeFilename(filename, mimeType: mime, url: nil))")

        case "chunk":
            guard let id = body["id"] as? String,
                  let b64 = body["data"] as? String,
                  let dl = streamedDownloads[id],
                  let data = Data(base64Encoded: b64) else { return }
            dl.handle?.write(data)
            dl.receivedBytes += Int64(data.count)

        case "finish":
            guard let id = body["id"] as? String,
                  let dl = streamedDownloads.removeValue(forKey: id) else { return }
            try? dl.handle?.close()
            dl.handle = nil
            let suggested = sanitizeFilename(dl.filename, mimeType: dl.mimeType, url: nil)
            let tempURL = dl.tempURL
            promptSavePanel(suggestedFilename: suggested) { [weak self] dest in
                guard let self = self else {
                    try? FileManager.default.removeItem(at: tempURL)
                    return
                }
                guard let dest = dest else {
                    try? FileManager.default.removeItem(at: tempURL)
                    self.emitStatus("已取消保存: \(suggested)")
                    return
                }
                do {
                    if FileManager.default.fileExists(atPath: dest.path) {
                        try FileManager.default.removeItem(at: dest)
                    }
                    try FileManager.default.moveItem(at: tempURL, to: dest)
                    self.lastSaveDirectory = dest.deletingLastPathComponent()
                    self.emitStatus("已保存: \(dest.lastPathComponent)")
                } catch {
                    try? FileManager.default.removeItem(at: tempURL)
                    self.emitStatus("保存失败: \(error.localizedDescription)")
                }
            }

        case "error":
            let id = body["id"] as? String ?? ""
            if let dl = streamedDownloads.removeValue(forKey: id) {
                try? dl.handle?.close()
                try? FileManager.default.removeItem(at: dl.tempURL)
            }
            let errMsg = body["message"] as? String ?? "未知错误"
            emitStatus("下载失败: \(errMsg)")

        default:
            break
        }
    }

    // MARK: WKDownloadDelegate
    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let task = activeDownloads[ObjectIdentifier(download)]
        let rawName: String
        if let hint = task?.suggestedFilename, !hint.isEmpty {
            rawName = hint
        } else {
            rawName = suggestedFilename
        }
        let finalName = sanitizeFilename(rawName, mimeType: response.mimeType, url: response.url)
        promptSavePanel(suggestedFilename: finalName) { [weak self] dest in
            guard let self = self else {
                completionHandler(nil)
                return
            }
            guard let dest = dest else {
                self.emitStatus("已取消保存: \(finalName)")
                if let p = task?.emptyPopup, p.webView.url == nil {
                    DispatchQueue.main.async { if p.webView.url == nil { p.close() } }
                }
                completionHandler(nil)
                return
            }
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            self.lastSaveDirectory = dest.deletingLastPathComponent()
            task?.destinationURL = dest
            self.emitStatus("正在下载: \(dest.lastPathComponent)")
            if let p = task?.emptyPopup, p.webView.url == nil {
                DispatchQueue.main.async { if p.webView.url == nil { p.close() } }
            }
            completionHandler(dest)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        let task = activeDownloads.removeValue(forKey: ObjectIdentifier(download))
        task?.completed = true
        let name = task?.destinationURL?.lastPathComponent ?? task?.suggestedFilename ?? "文件"
        emitStatus("已保存: \(name)")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        activeDownloads.removeValue(forKey: ObjectIdentifier(download))
        emitStatus("下载失败: \(error.localizedDescription)")
    }

    private func sanitizeFilename(_ raw: String, mimeType: String?, url: URL?) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let badChars = CharacterSet(charactersIn: "/:\\\0")
        name = name.components(separatedBy: badChars).joined(separator: "_")
        if name.isEmpty || name == "blob" || name == "download" || name == "Unknown" {
            if let last = url?.lastPathComponent, !last.isEmpty, last != "/", last != "blob" {
                name = last.components(separatedBy: badChars).joined(separator: "_")
            } else {
                name = (mimeType?.lowercased().hasPrefix("video/") == true) ? "muse-video" : "download"
            }
        }
        let ext = (name as NSString).pathExtension.lowercased()
        if ext.isEmpty, let mime = mimeType?.lowercased() {
            let mapped: String?
            if mime.hasPrefix("video/mp4") { mapped = "mp4" }
            else if mime.hasPrefix("video/webm") { mapped = "webm" }
            else if mime.hasPrefix("video/quicktime") { mapped = "mov" }
            else if mime.hasPrefix("video/x-m4v") { mapped = "m4v" }
            else if mime.hasPrefix("image/png") { mapped = "png" }
            else if mime.hasPrefix("image/jpeg") { mapped = "jpg" }
            else if mime.hasPrefix("image/webp") { mapped = "webp" }
            else if mime.hasPrefix("image/gif") { mapped = "gif" }
            else if mime.hasPrefix("audio/mpeg") { mapped = "mp3" }
            else if mime.hasPrefix("audio/mp4") { mapped = "m4a" }
            else if mime.hasPrefix("audio/wav") { mapped = "wav" }
            else { mapped = nil }
            if let m = mapped {
                name += ".\(m)"
            }
        }
        return name
    }

    private func promptSavePanel(suggestedFilename: String, completion: @escaping (URL?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            let panel = NSSavePanel()
            panel.title = "保存文件"
            panel.prompt = "保存"
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = suggestedFilename
            panel.directoryURL = self?.lastSaveDirectory
                ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            if let win = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) {
                panel.beginSheetModal(for: win) { resp in
                    completion(resp == .OK ? panel.url : nil)
                }
            } else {
                panel.begin { resp in
                    completion(resp == .OK ? panel.url : nil)
                }
            }
        }
    }

    static func isLikelyDirectMediaURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" || scheme == "blob" else { return false }
        let ext = url.pathExtension.lowercased()
        return ["mp4", "mov", "webm", "m4v", "mkv", "avi"].contains(ext)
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
    @Published var isVideoDocument: Bool = false

    init(configuration: WKWebViewConfiguration, initialURL: URL?, accountLabel: String,
         ownerSession: BrowserSession, onClose: @escaping (UUID) -> Void) {
        self.accountLabel = accountLabel
        self.ownerSession = ownerSession
        self.onClose = onClose
        self.currentURL = initialURL?.absoluteString ?? ""
        let wv = DownloadableWKWebView(frame: .zero, configuration: configuration)
        wv.downloadManager = ownerSession.downloadManager
        if let ua = ownerSession.webView.customUserAgent, !ua.isEmpty {
            wv.customUserAgent = ua
        } else {
            wv.customUserAgent = BrowserSession.safariDesktopUA
        }
        self.webView = wv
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

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let dm = ownerSession?.downloadManager {
            dm.handleNavigationAction(navigationAction, decisionHandler: decisionHandler)
        } else {
            decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let isVideo = navigationResponse.response.mimeType?.lowercased().hasPrefix("video/") == true
        if navigationResponse.isForMainFrame {
            DispatchQueue.main.async { self.isVideoDocument = isVideo }
        }
        if let dm = ownerSession?.downloadManager {
            dm.handleNavigationResponse(navigationResponse, decisionHandler: decisionHandler)
        } else {
            decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        ownerSession?.downloadManager.attach(download: download, from: self)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        ownerSession?.downloadManager.attach(download: download, from: self)
    }

    func downloadCurrentMedia() {
        guard let dm = ownerSession?.downloadManager else { return }
        if controllerHasDirectMedia {
            dm.startDownload(urlString: currentURL, in: webView)
        } else {
            dm.downloadContextVideo(from: webView)
        }
    }

    var controllerHasDirectMedia: Bool {
        isVideoDocument || WebDownloadManager.isLikelyDirectMediaURL(currentURL)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        return ownerSession?.openPopup(configuration: configuration, initialURL: navigationAction.request.url)
    }

    func webView(_ webView: WKWebView,
                 runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping ([URL]?) -> Void) {
        BrowserSession.presentOpenPanel(
            for: webView,
            parameters: parameters,
            accountLabel: accountLabel,
            completionHandler: completionHandler
        )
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

                if controller.controllerHasDirectMedia {
                    Button {
                        controller.downloadCurrentMedia()
                    } label: {
                        Image(systemName: "arrow.down.circle").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("保存当前视频")
                }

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
    static let safariDesktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15"

    let email: String
    let cookiePath: String?
    let isBlank: Bool
    let site: String
    let defaultURL: String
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
    var onStatus: ((String) -> Void)?
    var onGoogleUsageExtracted: (([String: Any]) -> Void)?

    lazy var downloadManager = WebDownloadManager(ownerSession: self)

    private(set) lazy var webView: WKWebView = {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = dataStore
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        cfg.userContentController.addUserScript(WKUserScript(
            source: WebDownloadManager.injectedScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        cfg.userContentController.add(WeakScriptMessageHandler(downloadManager), name: WebDownloadManager.handlerName)
        if site == "muse" {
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
        }
        let wv = DownloadableWKWebView(frame: .zero, configuration: cfg)
        if site != "muse" {
            wv.customUserAgent = Self.safariDesktopUA
        }
        wv.downloadManager = downloadManager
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

    init(email: String, cookiePath: String? = nil, isBlank: Bool = false,
         site: String = "muse", defaultURL: String? = nil) {
        self.email = email
        self.cookiePath = cookiePath
        self.isBlank = isBlank
        self.site = isBlank ? "blank" : site
        if let u = defaultURL, !u.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.defaultURL = u.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            switch self.site {
            case "google": self.defaultURL = "https://gemini.google.com/app"
            case "gemini": self.defaultURL = "https://gemini.google.com/app"
            case "antigravity": self.defaultURL = "https://antigravity.google.com/"
            case "mail", "generic", "blank": self.defaultURL = ""
            default: self.defaultURL = "https://muse.ai/"
            }
        }
        self.storeID = isBlank ? UUID() : Self.identifier(for: email)
        self.dataStore = WKWebsiteDataStore(forIdentifier: self.storeID)
        super.init()
    }

    func inject(_ cookies: [IsolatedCookie], completion: @escaping () -> Void) {
        injectCookies(cookies) { _, _ in completion() }
    }

    func injectCookies(_ cookies: [IsolatedCookie], completion: @escaping (_ ok: Int, _ failed: Int) -> Void) {
        let store = dataStore.httpCookieStore
        let group = DispatchGroup()
        var okCount = 0
        var failCount = 0
        for c in cookies {
            guard let cookie = c.makeHTTPCookie() else {
                failCount += 1
                Self.log("\(self.email): cookie 构造失败 \(c.name) domain=\(c.domain)")
                continue
            }
            okCount += 1
            group.enter()
            store.setCookie(cookie) {
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self = self else {
                completion(okCount, failCount)
                return
            }
            Self.log("\(self.email): injected \(okCount) cookies (failed=\(failCount))")
            if !self.isBlank && okCount > 0 {
                self.autoPersistCookiesOnly()
            }
            completion(okCount, failCount)
        }
    }

    func deleteCookie(_ target: IsolatedCookie, completion: @escaping () -> Void) {
        deleteCookies(matching: {
            $0.name == target.name && $0.domain == target.domain && $0.path == target.path
        }) { _ in completion() }
    }

    func deleteCookies(matching predicate: @escaping (IsolatedCookie) -> Bool,
                       completion: @escaping (Int) -> Void) {
        let store = dataStore.httpCookieStore
        store.getAllCookies { [weak self] all in
            let targets = all.filter { predicate(IsolatedCookie(httpCookie: $0)) }
            guard !targets.isEmpty else {
                DispatchQueue.main.async { completion(0) }
                return
            }
            let group = DispatchGroup()
            for hc in targets {
                group.enter()
                store.delete(hc) { group.leave() }
            }
            group.notify(queue: .main) {
                if let self = self {
                    Self.log("\(self.email): deleted \(targets.count) cookie(s)")
                    if !self.isBlank {
                        self.autoPersistCookiesOnly()
                    }
                }
                completion(targets.count)
            }
        }
    }

    func loadMuse() {
        guard let url = URL(string: "https://muse.ai/") else { return }
        currentURL = url.absoluteString
        Self.log("\(email): load \(url.absoluteString)")
        webView.load(URLRequest(url: url))
    }

    func loadDefault() {
        let target = defaultURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else {
            Self.log("\(email): no defaultURL for site=\(site), stay blank")
            return
        }
        if !navigate(target) && site == "muse" {
            loadMuse()
        }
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
            loadDefault()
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
            let cookies = self.cookiePath.map { IsolatedCookie.load(path: $0) } ?? []
            if self.site == "muse" {
                let hasLogin = existing.contains { c in
                    (c.name == "hatch_sess" || c.name == "hatch_gw" || c.name == "datr")
                        && (c.domain.contains("muse.ai") || c.domain.contains("hatch"))
                }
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
            } else if self.site == "google" || self.site == "gemini" || self.site == "antigravity" {
                let hasGoogleLogin = existing.contains { c in
                    IsolatedCookie.googleCredentialNames.contains(c.name)
                        && (c.domain.lowercased().contains("google.com") || c.domain.lowercased().contains("antigravity.google"))
                }
                if hasGoogleLogin {
                    let existingTrimmed = Set(existing.map { "\($0.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")))|\($0.name)" })
                    let toInject = cookies.filter { c in
                        let d = c.domain.lowercased()
                        let isAppCookie = d.contains("gemini.google.com") || d.contains("antigravity.google")
                        let k = "\(d.trimmingCharacters(in: CharacterSet(charactersIn: ".")))|\(c.name)"
                        return isAppCookie && !existingTrimmed.contains(k)
                    }
                    if toInject.isEmpty {
                        Self.log("\(self.email): reuse persisted Google store \(self.storeID) (\(existing.count) cookies)")
                        DispatchQueue.main.async { completion() }
                    } else {
                        Self.log("\(self.email): supplement \(toInject.count) Google app cookies into store \(self.storeID)")
                        self.inject(toInject) { completion() }
                    }
                    return
                }
            } else {
                let now = Date().timeIntervalSince1970
                let hasPersisted = existing.contains { c in
                    let exp = c.expiresDate?.timeIntervalSince1970 ?? -1
                    return exp <= 0 || exp > now
                }
                if hasPersisted {
                    Self.log("\(self.email): reuse persisted generic store \(self.storeID) (\(existing.count) cookies)")
                    DispatchQueue.main.async { completion() }
                    return
                }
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
                return IsolatedCookie(httpCookie: c)
            }
            Self.log("\(self.email): exportCookies \(list.count)")
            DispatchQueue.main.async { completion(list) }
        }
    }

    func captureLocalStorageIfMuse(completion: @escaping (String?) -> Void) {
        let host = webView.url?.host?.lowercased() ?? ""
        guard host.contains("muse.ai") else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        webView.evaluateJavaScript("JSON.stringify(Object.fromEntries(Object.entries(localStorage)))") { res, _ in
            let valid: String?
            if let json = res as? String, !json.isEmpty, json != "{}" {
                valid = json
            } else {
                valid = nil
            }
            DispatchQueue.main.async { completion(valid) }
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

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        downloadManager.handleNavigationAction(navigationAction, decisionHandler: decisionHandler)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        downloadManager.handleNavigationResponse(navigationResponse, decisionHandler: decisionHandler)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        downloadManager.attach(download: download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        downloadManager.attach(download: download)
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

    func webView(_ webView: WKWebView,
                 runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping ([URL]?) -> Void) {
        Self.presentOpenPanel(
            for: webView,
            parameters: parameters,
            accountLabel: isBlank ? "空白页" : email,
            completionHandler: completionHandler
        )
    }

    static func presentOpenPanel(for webView: WKWebView,
                                 parameters: WKOpenPanelParameters,
                                 accountLabel: String,
                                 completionHandler: @escaping ([URL]?) -> Void) {
        DispatchQueue.main.async {
            let panel = NSOpenPanel()
            panel.title = "选择文件"
            panel.prompt = "选择"
            panel.canChooseFiles = !parameters.allowsDirectories
            panel.canChooseDirectories = parameters.allowsDirectories
            panel.allowsMultipleSelection = parameters.allowsMultipleSelection
            panel.canCreateDirectories = false
            panel.resolvesAliases = true

            var didComplete = false
            let finish: ([URL]?) -> Void = { urls in
                guard !didComplete else { return }
                didComplete = true
                if let urls = urls, !urls.isEmpty {
                    Self.log("\(accountLabel): openPanel selected \(urls.count) file(s)")
                    completionHandler(urls)
                } else {
                    Self.log("\(accountLabel): openPanel cancelled")
                    completionHandler(nil)
                }
            }

            Self.log("\(accountLabel): openPanel requested (multi=\(parameters.allowsMultipleSelection), dir=\(parameters.allowsDirectories))")
            let handler: (NSApplication.ModalResponse) -> Void = { resp in
                finish(resp == .OK ? panel.urls : nil)
            }
            if let win = webView.window ?? NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) {
                panel.beginSheetModal(for: win, completionHandler: handler)
            } else {
                panel.begin(completionHandler: handler)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let u = webView.url?.absoluteString, !u.isEmpty {
            DispatchQueue.main.async { self.currentURL = u }
            if !isBlank && site == "google" && u.lowercased().contains("gemini.google.com/usage") {
                scheduleUsageCapture(attempt: 1)
            }
        }
        loginCheckWork?.cancel()
        autoPersist()
        let work = DispatchWorkItem { [weak self] in self?.checkLogin(attempt: 1) }
        loginCheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    private func scheduleUsageCapture(attempt: Int) {
        guard attempt <= 8 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 1 ? 1.8 : 1.0)) { [weak self] in
            guard let self = self else { return }
            let cur = self.webView.url?.absoluteString.lowercased() ?? ""
            guard cur.contains("gemini.google.com/usage") else { return }
            GeminiUsageProbe.extractFromWebView(self.webView) { [weak self] parsed in
                guard let self = self else { return }
                if let parsed = parsed {
                    self.onGoogleUsageExtracted?(parsed)
                } else {
                    self.scheduleUsageCapture(attempt: attempt + 1)
                }
            }
        }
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
        let js: String
        switch site {
        case "muse":
            js = "!!document.querySelector('textarea')"
        case "google":
            js = "(function(){var h=(location.hostname||'').toLowerCase();var u=(location.href||'').toLowerCase();if(h.indexOf('accounts.google.com')>=0&&(u.indexOf('/signin')>=0||u.indexOf('/v3/signin')>=0))return false;if(h.indexOf('gemini.google.com')>=0)return !!document.querySelector('rich-textarea,[contenteditable=\"true\"],textarea');if(h.indexOf('antigravity.google')>=0)return true;return h.indexOf('google.com')>=0;})()"
        case "gemini":
            js = "(function(){var h=(location.hostname||'').toLowerCase();if(h.indexOf('accounts.google.com')>=0)return false;if(h.indexOf('gemini.google.com')<0)return false;return !!document.querySelector('rich-textarea,[contenteditable=\"true\"],textarea');})()"
        case "antigravity":
            js = "(function(){var h=(location.hostname||'').toLowerCase();if(h.indexOf('accounts.google.com')>=0)return false;return h.indexOf('antigravity.google')>=0;})()"
        default:
            js = "(function(){var u=(location.href||'').toLowerCase();if(u.indexOf('accounts.google.com/signin')>=0||u.indexOf('accounts.google.com/v3/signin')>=0)return false;return true;})()"
        }
        webView.evaluateJavaScript(js) { [weak self] res, err in
            guard let self = self else { return }
            let ok = (res as? Bool) ?? false
            let url = self.webView.url?.absoluteString ?? ""
            if ok || attempt >= 3 {
                Self.log("\(self.email): loginOk=\(ok) site=\(self.site) attempt=\(attempt) url=\(url) err=\(err?.localizedDescription ?? "")")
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
        webView.configuration.userContentController.removeScriptMessageHandler(forName: WebDownloadManager.handlerName)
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

    // 避免调用 WKWebsiteDataStore.remove(forIdentifier:)（macOS 15 WebKit 20621 下会在 WebsiteDataStoreIO 触发 WTF::RunLoop::dispatch 空指针崩溃）
    static func removeStoreData(for email: String) {
        DispatchQueue.main.async {
            let id = BrowserSession.identifier(for: email)
            let store = WKWebsiteDataStore(forIdentifier: id)
            let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
            store.removeData(ofTypes: allTypes, modifiedSince: .distantPast) {
                BrowserSession.log("\(email): cleared old store data \(id)")
            }
        }
    }

    func resetStore(for email: String, sourceCookiePath: String?, site: String = "muse",
                    completion: @escaping () -> Void) {
        let isMuse = (site == "muse")
        // Muse 保留当前设备唯一标识 cookie（如 datr / hatch_native_auth_device / __Host-hatch_one_tap / ig_did）
        let deviceCookieNames: Set<String> = [
            "datr", "hatch_native_auth_device", "__Host-hatch_one_tap", "ig_did"
        ]
        let rtPath = AppPaths.runtimeCookiePath(email)
        let savedDeviceCookies = isMuse
            ? IsolatedCookie.load(path: rtPath.path).filter { deviceCookieNames.contains($0.name) }
            : []

        // 关闭现有实例且不回写旧运行态，避免异步落盘覆盖刚清理的文件
        release(email, persist: false)
        // 删除 runtime_cookies；Muse 保留 data/webdata/<email>/localStorage.json（内含 hatch:debug:device-id）
        try? FileManager.default.removeItem(at: rtPath)

        // 生成新的 runtime_cookies：以源文件为准，若 Muse 源文件缺失某些设备 ID cookie 则回填保留
        if let src = sourceCookiePath, !src.isEmpty, FileManager.default.fileExists(atPath: src) {
            var merged = IsolatedCookie.load(path: src)
            if isMuse && !savedDeviceCookies.isEmpty {
                let srcKeys = Set(merged.map { "\($0.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")))|\($0.name)" })
                for dc in savedDeviceCookies {
                    let k = "\(dc.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")))|\(dc.name)"
                    if !srcKeys.contains(k) {
                        merged.append(dc)
                    }
                }
            }
            if !merged.isEmpty {
                try? FileManager.default.createDirectory(at: AppPaths.runtimeCookieDir, withIntermediateDirectories: true)
                try? IsolatedCookie.serialize(merged).write(to: rtPath, atomically: true, encoding: .utf8)
                BrowserSession.log("\(email): reset runtime cookie (site=\(site), total=\(merged.count))")
            }
        }

        let id = BrowserSession.identifier(for: email)
        let store = WKWebsiteDataStore(forIdentifier: id)
        // 清理 Cookie 和缓存；Muse 保留 localStorage 中的设备标识
        var clearTypes: Set<String> = [
            WKWebsiteDataTypeCookies,
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeOfflineWebApplicationCache,
            WKWebsiteDataTypeFetchCache,
            WKWebsiteDataTypeServiceWorkerRegistrations,
            WKWebsiteDataTypeSessionStorage
        ]
        if !isMuse {
            clearTypes.insert(WKWebsiteDataTypeLocalStorage)
            clearTypes.insert(WKWebsiteDataTypeIndexedDBDatabases)
        }
        store.removeData(ofTypes: clearTypes, modifiedSince: .distantPast) {
            BrowserSession.log("\(email): store \(id) cleared (site=\(site))")
            DispatchQueue.main.async { completion() }
        }
    }

    func releaseAll() {
        for s in sessions.values { s.stop() }
        sessions.removeAll()
    }

    @discardableResult
    func openBlank(named key: String? = nil, onStatus: ((String) -> Void)? = nil) -> String {
        let id = key ?? ("__blank_" + UUID().uuidString.prefix(8))
        let s = BrowserSession(email: id, isBlank: true)
        s.onStatus = onStatus
        sessions[id] = s
        BrowserSession.log("\(id): blank isolated page opened")
        return id
    }

    func open(email: String, cookiePath: String,
              site: String = "muse",
              defaultURL: String? = nil,
              initialURL: String? = nil,
              onDone: @escaping (Bool) -> Void,
              onError: @escaping (String) -> Void,
              onStatus: ((String) -> Void)? = nil,
              onGoogleUsageExtracted: (([String: Any]) -> Void)? = nil) {
        let s = BrowserSession(email: email, cookiePath: cookiePath, site: site, defaultURL: defaultURL)
        sessions[email]?.stop()
        s.onLoginChecked = onDone
        s.onError = onError
        s.onStatus = onStatus
        s.onGoogleUsageExtracted = onGoogleUsageExtracted
        _ = s.webView
        sessions[email] = s
        s.prepare {
            if s.webView.url == nil {
                if let u = initialURL, u.hasPrefix("http://") || u.hasPrefix("https://") {
                    if !s.navigate(u) { s.loadDefault() }
                } else {
                    s.loadDefault()
                }
            }
        }
    }
}

// MARK: - Gemini 实时用量读取器（从渲染后的 gemini.google.com/usage 可见文本精准提取「当前用量 / 每周限额」）
final class GeminiUsageProbe: NSObject, WKNavigationDelegate {
    static let extractJS = #"""
    (function(){
      var host = (location.hostname || '').toLowerCase();
      var href = (location.href || '').toLowerCase();
      if (host.indexOf('accounts.google.com') >= 0 && (href.indexOf('signin') >= 0 || href.indexOf('servicelogin') >= 0)) {
        return JSON.stringify({ loginExpired: true, host: host });
      }
      var txt = (document.body && document.body.innerText) ? document.body.innerText : '';
      if (!txt || txt.length < 10) return JSON.stringify({ ready: false, host: host });

      var curUsed = null, curReset = '', weekUsed = null, weekReset = '';
      var mCurZh = txt.match(/当前用量[\s\S]{0,80}?已使用\s*(\d{1,3})\s*%/);
      if (mCurZh) curUsed = parseInt(mCurZh[1], 10);
      else {
        var mCurEn = txt.match(/Current\s+usage[\s\S]{0,80}?(\d{1,3})\s*%\s*used/i);
        if (mCurEn) curUsed = parseInt(mCurEn[1], 10);
      }
      var mCurR = txt.match(/当前用量[\s\S]{0,140}?重置时间[：:]\s*([^\n]+)/);
      if (!mCurR) mCurR = txt.match(/Current\s+usage[\s\S]{0,140}?Resets?(?:\s+at)?[：:\s]+([^\n]+)/i);
      if (mCurR) curReset = mCurR[1].trim().slice(0, 40);

      var mWkZh = txt.match(/每周限额[\s\S]{0,80}?已使用\s*(\d{1,3})\s*%/);
      if (mWkZh) weekUsed = parseInt(mWkZh[1], 10);
      else {
        var mWkEn = txt.match(/Weekly\s+limit[\s\S]{0,80}?(\d{1,3})\s*%\s*used/i);
        if (mWkEn) weekUsed = parseInt(mWkEn[1], 10);
      }
      var mWkR = txt.match(/每周限额[\s\S]{0,140}?重置时间[：:]\s*([^\n]+)/);
      if (!mWkR) mWkR = txt.match(/Weekly\s+limit[\s\S]{0,140}?Resets?(?:\s+at)?[：:\s]+([^\n]+)/i);
      if (mWkR) weekReset = mWkR[1].trim().slice(0, 40);

      var tierM = txt.match(/Google AI Ultra|Google AI Pro|Google AI Plus|Gemini Advanced|Team Premium|Team Standard|Workspace AI Credits/i);
      var credM = txt.match(/([\d,]+)\s*(?:AI\s*)?(?:credits|积分)/i);

      if (curUsed === null && weekUsed === null && !credM) {
        return JSON.stringify({ ready: false, host: host, plan: tierM ? tierM[0] : '' });
      }
      return JSON.stringify({
        ready: true,
        host: host,
        plan: tierM ? tierM[0] : '',
        curUsed: curUsed,
        curReset: curReset,
        weekUsed: weekUsed,
        weekReset: weekReset,
        credits: credM ? (credM[1] + ' AI 积分') : ''
      });
    })()
    """#

    private static var activeProbes: [UUID: GeminiUsageProbe] = [:]

    static func buildQuotaDict(from obj: [String: Any], defaultPlan: String) -> [String: Any]? {
        if obj["ready"] as? Bool != true { return nil }
        let plan = (obj["plan"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let curUsed = obj["curUsed"] as? Int
        let weekUsed = obj["weekUsed"] as? Int
        let curReset = (obj["curReset"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let weekReset = (obj["weekReset"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let credits = (obj["credits"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if let cur = curUsed {
            let clampedCur = max(0, min(100, cur))
            let rem = max(0, 100 - clampedCur)
            var lines: [String] = []
            lines.append(curReset.isEmpty ? "当前已用 \(clampedCur)%" : "当前已用 \(clampedCur)%（重置 \(curReset)）")
            var extra = ""
            if let wk = weekUsed {
                let clampedWk = max(0, min(100, wk))
                lines.append(weekReset.isEmpty ? "每周已用 \(clampedWk)%" : "每周已用 \(clampedWk)%（重置 \(weekReset)）")
                extra = "周剩 \(max(0, 100 - clampedWk))%"
            } else if !credits.isEmpty {
                extra = credits
            }
            return [
                "source": "google_dom",
                "plan": plan.isEmpty ? defaultPlan : plan,
                "text": "剩 \(rem)%",
                "percent": rem,
                "detail": lines.joined(separator: "\n"),
                "extra": extra
            ]
        } else if let wk = weekUsed {
            let clampedWk = max(0, min(100, wk))
            let rem = max(0, 100 - clampedWk)
            let line = weekReset.isEmpty ? "每周已用 \(clampedWk)%" : "每周已用 \(clampedWk)%（重置 \(weekReset)）"
            return [
                "source": "google_dom",
                "plan": plan.isEmpty ? defaultPlan : plan,
                "text": "周剩 \(rem)%",
                "percent": rem,
                "detail": line,
                "extra": credits
            ]
        } else if !credits.isEmpty {
            return [
                "source": "google_dom",
                "plan": plan.isEmpty ? defaultPlan : plan,
                "text": credits,
                "detail": "来自当前打开页面（\((obj["host"] as? String) ?? "Google")）",
                "extra": ""
            ]
        }
        return nil
    }

    static func extractFromWebView(_ webView: WKWebView, completion: @escaping ([String: Any]?) -> Void) {
        webView.evaluateJavaScript(extractJS) { val, _ in
            guard let raw = val as? String,
                  let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                completion(nil)
                return
            }
            if obj["loginExpired"] as? Bool == true {
                completion(["loginExpired": true])
                return
            }
            completion(obj["ready"] as? Bool == true ? obj : nil)
        }
    }

    private let id = UUID()
    private let email: String
    private let cookiePath: String?
    private let defaultPlan: String
    private var webView: WKWebView?
    private var finished = false
    private var pollCount = 0
    private var completion: (([String: Any]?, String?) -> Void)?

    private init(email: String, cookiePath: String?, defaultPlan: String,
                 completion: @escaping ([String: Any]?, String?) -> Void) {
        self.email = email
        self.cookiePath = cookiePath
        self.defaultPlan = defaultPlan
        self.completion = completion
        super.init()
    }

    static func fetch(email: String, cookiePath: String?, defaultPlan: String,
                      completion: @escaping ([String: Any]?, String?) -> Void) {
        let probe = GeminiUsageProbe(email: email, cookiePath: cookiePath,
                                     defaultPlan: defaultPlan, completion: completion)
        activeProbes[probe.id] = probe
        probe.start()
    }

    private func start() {
        let storeID = BrowserSession.identifier(for: email)
        let dataStore = WKWebsiteDataStore(forIdentifier: storeID)
        let runLoad = { [weak self] in
            guard let self = self, !self.finished else { return }
            let cfg = WKWebViewConfiguration()
            cfg.websiteDataStore = dataStore
            let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: cfg)
            wv.customUserAgent = BrowserSession.safariDesktopUA
            wv.navigationDelegate = self
            self.webView = wv
            if let url = URL(string: "https://gemini.google.com/usage") {
                wv.load(URLRequest(url: url))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 18.0) { [weak self] in
                self?.finish(nil, error: "读取超时，请打开「Gemini用量」页后再点「刷额度」")
            }
        }

        dataStore.httpCookieStore.getAllCookies { [weak self] existing in
            guard let self = self, !self.finished else { return }
            let hasGoogle = existing.contains { c in
                IsolatedCookie.googleCredentialNames.contains(c.name)
                    && c.domain.lowercased().contains("google.com")
            }
            if hasGoogle {
                DispatchQueue.main.async { runLoad() }
                return
            }
            let cookies = self.cookiePath.map { IsolatedCookie.load(path: $0) } ?? []
            guard !cookies.isEmpty else {
                DispatchQueue.main.async { self.finish(nil, error: "无有效 Google Cookie") }
                return
            }
            let group = DispatchGroup()
            for c in cookies {
                if let hc = c.makeHTTPCookie() {
                    group.enter()
                    dataStore.httpCookieStore.setCookie(hc) { group.leave() }
                }
            }
            group.notify(queue: .main) { runLoad() }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        poll()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(nil, error: error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(nil, error: error.localizedDescription)
    }

    private func poll() {
        guard !finished, let wv = webView else { return }
        pollCount += 1
        let delay: TimeInterval = (pollCount == 1) ? 1.5 : 0.9
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, !self.finished, let wv = self.webView else { return }
            Self.extractFromWebView(wv) { [weak self] parsed in
                guard let self = self, !self.finished else { return }
                if let parsed = parsed {
                    if parsed["loginExpired"] as? Bool == true {
                        self.finish(nil, error: "Google 登录态已失效")
                        return
                    }
                    if let qDict = Self.buildQuotaDict(from: parsed, defaultPlan: self.defaultPlan) {
                        self.finish(qDict, error: nil)
                        return
                    }
                }
                if self.pollCount >= 12 {
                    self.finish(nil, error: "未识别到用量百分比，请打开「Gemini用量」页查看")
                } else {
                    self.poll()
                }
            }
        }
    }

    private func finish(_ data: [String: Any]?, error: String?) {
        guard !finished else { return }
        finished = true
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
        let cb = completion
        completion = nil
        Self.activeProbes.removeValue(forKey: id)
        DispatchQueue.main.async { cb?(data, error) }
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
