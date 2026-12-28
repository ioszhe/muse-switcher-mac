import SwiftUI
import Foundation
import UniformTypeIdentifiers

// MARK: - 数据模型
struct Account: Identifiable, Equatable {
    let email: String
    let type: String
    let secret: String
    var profileId: String
    var lastUsed: Int
    var name: String
    var id: String { email }
}

struct QuotaInfo: Codable, Equatable {
    var plan: String = ""
    var text: String = ""
    var percent: Int?
    var detail: String = ""
    var extra: String = ""
    var status: String = ""
    var ts: Int = 0

    var remainingTokensLabel: String? {
        let raw = extra.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if let regex = try? NSRegularExpression(pattern: "\\(([\\d.,]+\\s*[KMBT]?)\\s*tokens?\\s*left\\)", options: [.caseInsensitive]),
           let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let r = Range(match.range(at: 1), in: raw) {
            let num = raw[r].replacingOccurrences(of: " ", with: "")
            return "剩\(num) tokens"
        }
        if let regex = try? NSRegularExpression(pattern: "\\(([^)]*left[^)]*)\\)", options: [.caseInsensitive]),
           let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let r = Range(match.range(at: 1), in: raw) {
            let inner = String(raw[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty { return inner }
        }
        return nil
    }

    var listDisplayText: String {
        let base = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rem = remainingTokensLabel {
            return base.isEmpty ? rem : "\(base) · \(rem)"
        }
        return base
    }
}

struct EgoProfile: Identifiable {
    let id: String
    let name: String
}

// MARK: - 后端桥接（Process 调 python3 backend.py）
class Backend {
    static let shared = Backend()

    private var appRoot: URL {
        let exe = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        var dir = exe.deletingLastPathComponent()
        if dir.lastPathComponent == "MacOS" {
            dir = dir.deletingLastPathComponent().deletingLastPathComponent()
        }
        return dir
    }
    private var dataDir: URL { AppPaths.dataDir }
    private var script: String {
        appRoot.appendingPathComponent("Contents/Resources/backend.py").path
    }

    func call(_ command: String, _ args: [String: Any] = [:],
              completion: @escaping (Result<[String: Any], Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let jsonData = try JSONSerialization.data(withJSONObject: args, options: [])
                let jsonStr = String(data: jsonData, encoding: .utf8) ?? "{}"
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                task.arguments = [self.script, command, jsonStr]
                var env = ProcessInfo.processInfo.environment
                env["MUSE_DATA_DIR"] = self.dataDir.path
                env["PYTHONUNBUFFERED"] = "1"
                task.environment = env
                let outPipe = Pipe()
                task.standardOutput = outPipe
                task.standardError = outPipe
                try task.run()
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                let obj = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] ?? [:]
                DispatchQueue.main.async { completion(.success(obj)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
}

// MARK: - 视图模型
class VM: ObservableObject {
    @Published var accounts: [Account] = []
    @Published var keepAlive: Int = 1
    @Published var quotas: [String: QuotaInfo] = [:]
    @Published var selected: String?
    @Published var activeSessionKey: String?
    @Published var urlText: String = ""
    @Published var importText = ""
    @Published var status = "就绪"
    @Published var busy = false
    @Published var cookieRevision = 0
    @Published var egoProfiles: [EgoProfile] = []
    @Published var selectedProfileIds: Set<String> = []
    private var didLoadEgoProfiles = false
    var autoExportPath: String?

    var activeCount: Int { BrowserPool.shared.sessions.count }
    var currentEmail: String {
        accounts.first(where: { $0.email == selected })?.email ?? accounts.first?.email ?? "无"
    }
    var selectedAccount: Account? {
        accounts.first(where: { $0.email == selected })
    }
    var canInjectEgo: Bool {
        guard let a = selectedAccount else { return false }
        return a.type == "cookie" || a.type == "profile"
    }

    private func applyAccounts(_ list: [[String: Any]]) {
        accounts = list.compactMap { d in
            guard let email = d["email"] as? String,
                  let type = d["type"] as? String,
                  let secret = d["secret"] as? String else { return nil }
            return Account(email: email, type: type, secret: secret,
                           profileId: d["profileId"] as? String ?? "",
                           lastUsed: d["lastUsed"] as? Int ?? 0,
                           name: d["name"] as? String ?? "")
        }
    }

    private func applyQuotas(_ dict: [String: Any]) {
        var m: [String: QuotaInfo] = [:]
        for (k, v) in dict {
            guard let d = v as? [String: Any] else { continue }
            m[k] = QuotaInfo(
                plan: d["plan"] as? String ?? "",
                text: d["text"] as? String ?? "",
                percent: d["percent"] as? Int,
                detail: d["detail"] as? String ?? "",
                extra: d["extra"] as? String ?? "",
                status: d["status"] as? String ?? "",
                ts: d["ts"] as? Int ?? 0)
        }
        quotas = m
    }

    private func handle(_ res: Result<[String: Any], Error>, okMsg: (([String: Any]) -> String)?) {
        busy = false
        switch res {
        case .success(let obj):
            if let list = obj["accounts"] as? [[String: Any]] {
                applyAccounts(list)
                if selected == nil || !accounts.contains(where: { $0.email == selected }) {
                    selected = accounts.first?.email
                }
            }
            if let cfg = obj["config"] as? [String: Any] { keepAlive = cfg["KeepAlive"] as? Int ?? keepAlive }
            if let q = obj["quotas"] as? [String: Any] { applyQuotas(q) }
            let ok = obj["ok"] as? Bool ?? false
            status = ok ? (okMsg?(obj) ?? "完成") : ("失败: " + (obj["error"] as? String ?? "未知错误"))
        case .failure(let e):
            status = "调用失败: \(e.localizedDescription)"
        }
    }

    func loadInitial() {
        Backend.shared.call("load") { [weak self] in self?.handle($0, okMsg: { _ in "已刷新" }) }
    }

    func refresh() {
        Backend.shared.call("load") { [weak self] res in
            guard let self = self else { return }
            self.busy = false
            switch res {
            case .success(let obj):
                if let list = obj["accounts"] as? [[String: Any]] {
                    self.applyAccounts(list)
                    if self.selected == nil || !self.accounts.contains(where: { $0.email == self.selected }) {
                        self.selected = self.accounts.first?.email
                    }
                }
                if let cfg = obj["config"] as? [String: Any] {
                    self.keepAlive = cfg["KeepAlive"] as? Int ?? self.keepAlive
                }
                self.cookieRevision += 1
                let ok = obj["ok"] as? Bool ?? false
                self.status = ok ? "已刷新账号状态" : ("失败: " + (obj["error"] as? String ?? "未知错误"))
            case .failure(let e):
                self.status = "调用失败: \(e.localizedDescription)"
            }
        }
    }

    func refreshQuotas() {
        let liveSessions = BrowserPool.shared.sessions.values.filter { !$0.isBlank }
        let runBackend = { [weak self] in
            Backend.shared.call("refresh_quotas") { [weak self] res in
                guard let self = self else { return }
                if case .success(let obj) = res {
                    self.applyQuotas(obj["quotas"] as? [String: Any] ?? [:])
                    self.status = "额度已刷新（\(obj["updated"] as? Int ?? 0) 个账号）"
                }
            }
        }
        guard !liveSessions.isEmpty else {
            runBackend()
            return
        }
        let group = DispatchGroup()
        for s in liveSessions {
            group.enter()
            s.autoPersistCookiesOnly { group.leave() }
        }
        group.notify(queue: .main) {
            runBackend()
        }
    }

    func refreshQuota(email: String) {
        busy = true
        status = "正在获取额度: \(email)..."
        let runBackend = { [weak self] in
            Backend.shared.call("quota", ["email": email]) { [weak self] res in
                guard let self = self else { return }
                self.handle(res, okMsg: { obj in
                    let q = (obj["quota"] as? [String: Any])
                    return q?["ok"] as? Bool == true ? "额度已刷新" : "额度获取失败: \(q?["error"] as? String ?? "未知错误")"
                })
            }
        }
        if let s = BrowserPool.shared.session(for: email), !s.isBlank {
            s.autoPersistCookiesOnly { runBackend() }
        } else {
            runBackend()
        }
    }

    func syncQuotaSilently(email: String) {
        let runBackend = { [weak self] in
            Backend.shared.call("quota", ["email": email]) { [weak self] res in
                guard let self = self else { return }
                if case .success(let obj) = res, let q = obj["quotas"] as? [String: Any] {
                    self.applyQuotas(q)
                }
            }
        }
        if let s = BrowserPool.shared.session(for: email), !s.isBlank {
            s.autoPersistCookiesOnly { runBackend() }
        } else {
            runBackend()
        }
    }

    func moveAccounts(from source: IndexSet, to destination: Int) {
        accounts.move(fromOffsets: source, toOffset: destination)
        Backend.shared.call("reorder", ["emails": accounts.map { $0.email }]) { [weak self] res in
            self?.handle(res, okMsg: { _ in "账号顺序已保存" })
        }
    }

    func moveAccount(draggedEmail: String, before targetEmail: String) {
        guard let from = accounts.firstIndex(where: { $0.email == draggedEmail }),
              let to = accounts.firstIndex(where: { $0.email == targetEmail }),
              from != to else { return }
        let item = accounts.remove(at: from)
        accounts.insert(item, at: to)
        Backend.shared.call("reorder", ["emails": accounts.map { $0.email }]) { [weak self] res in
            self?.handle(res, okMsg: { _ in "账号顺序已保存" })
        }
    }

    func importPaths(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        busy = true; status = "导入 \(paths.count) 个文件..."
        Backend.shared.call("import", ["lines": paths]) { [weak self] res in
            self?.handle(res, okMsg: { obj in
                "导入完成：新增 \(obj["added"] as? Int ?? 0) 个账号"
            })
        }
    }

    func importTextLines() {
        let lines = importText.split(separator: "\n").map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { status = "导入框为空"; return }
        importPaths(lines)
        if !busy { importText = "" }
    }

    func deleteSelected() {
        guard let email = selected, !busy else { return }
        busy = true; status = "删除中..."
        BrowserPool.shared.release(email)
        if activeSessionKey == email { activeSessionKey = nil }
        Backend.shared.call("delete", ["email": email]) { [weak self] res in
            self?.handle(res, okMsg: { _ in "已删除 \(email)" })
        }
    }

    func closeAll() {
        guard !busy else { return }
        busy = true; status = "释放全部实例..."
        BrowserPool.shared.releaseAll()
        activeSessionKey = nil
        Backend.shared.call("close_all") { [weak self] res in
            self?.handle(res, okMsg: { _ in "已释放全部实例" })
        }
    }

    func openInternal(initialURL: String? = nil) {
        guard let email = selected, !busy else { return }
        guard let acc = accounts.first(where: { $0.email == email }) else { return }
        if acc.type == "blank" {
            activeSessionKey = email
            urlText = ""
            if poolSessionMissing(email) {
                _ = BrowserPool.shared.openBlank(named: email, onStatus: { [weak self] msg in
                    self?.status = msg
                })
                status = "已打开空白隔离页: \(email)"
            } else {
                status = "已切换到空白隔离页: \(email)"
            }
            return
        }
        guard acc.type == "cookie" else {
            status = "\(email) 无 cookie 文件，请先从 ego 同步导出"
            return
        }
        busy = true
        activeSessionKey = email
        urlText = ""
        status = "正在打开持久化隔离页: \(email)..."
        let runtimePath = AppPaths.ensureRuntimeCookie(email: email, sourcePath: acc.secret)
        BrowserPool.shared.open(
            email: email, cookiePath: runtimePath ?? acc.secret,
            initialURL: initialURL,
            onDone: { [weak self] ok in
                guard let self = self else { return }
                self.busy = false
                self.status = ok ? "已打开 \(email) · muse.ai 已登录" : "已打开 \(email) · 未检测到登录态"
                self.activeSessionKey = email
                if ok { self.syncQuotaSilently(email: email) }
                Backend.shared.call("touch", ["email": email]) { [weak self] res in
                    guard let self = self else { return }
                    if case .success(let obj) = res,
                       let active = obj["active"] as? [String] {
                        let kept = Set(active)
                        for key in BrowserPool.shared.sessions.keys where !kept.contains(key) {
                            BrowserPool.shared.release(key)
                        }
                    }
                    self.handle(res, okMsg: { _ in self.status })
                }
                if let path = self.autoExportPath {
                    BrowserPool.shared.session(for: email)?.exportCookies { cookies in
                        let text = IsolatedCookie.serialize(cookies)
                        try? text.write(toFile: path, atomically: true, encoding: .utf8)
                        self.status = "已导出 \(cookies.count) 条 cookie 到 \(path)"
                        BrowserSession.log("auto-export \(email) -> \(path) (\(cookies.count))")
                    }
                }
            },
            onError: { [weak self] err in
                guard let self = self else { return }
                self.busy = false
                self.status = "打开失败: \(err)"
            },
            onStatus: { [weak self] msg in
                self?.status = msg
            }
        )
    }

    private func flushLiveCookies(email: String, completion: @escaping () -> Void) {
        guard let s = BrowserPool.shared.session(for: email) else {
            completion()
            return
        }
        s.exportCookies { cookies in
            if !cookies.isEmpty {
                let dest = AppPaths.runtimeCookiePath(email)
                try? FileManager.default.createDirectory(at: AppPaths.runtimeCookieDir, withIntermediateDirectories: true)
                try? IsolatedCookie.serialize(cookies).write(to: dest, atomically: true, encoding: .utf8)
            }
            DispatchQueue.main.async { completion() }
        }
    }

    func openInEgo(email: String? = nil) {
        guard let targetEmail = email ?? selected, !busy else { return }
        busy = true
        status = "正在将最新 Cookie 与设备 ID 同步至 ego lite: \(targetEmail)..."
        flushLiveCookies(email: targetEmail) { [weak self] in
            Backend.shared.call("open", ["email": targetEmail]) { [weak self] res in
                self?.handle(res, okMsg: { obj in
                    let ok = obj["loginOk"] as? Bool ?? false
                    return ok ? "当前 Cookie 已注入 ego · muse.ai 已登录" : "当前 Cookie 已注入 ego · 未检测到登录态"
                })
            }
        }
    }

    func resetAndRelogin(email: String) {
        guard !busy else { return }
        guard let acc = accounts.first(where: { $0.email == email }), acc.type == "cookie" else {
            status = "该账号无 cookie 文件，请先从 ego 同步导出"
            return
        }
        busy = true
        selected = email
        if activeSessionKey == email { activeSessionKey = nil }
        status = "正在清空隔离态并重导 Cookie: \(email)..."
        BrowserPool.shared.resetStore(for: email, sourceCookiePath: acc.secret) { [weak self] in
            guard let self = self else { return }
            self.cookieRevision += 1
            self.busy = false
            self.openInternal()
        }
    }

    func openBlank() {
        guard !busy else { return }
        busy = true
        status = "正在新建空白隔离页..."
        Backend.shared.call("add_blank") { [weak self] res in
            guard let self = self else { return }
            self.handle(res, okMsg: { obj in
                let email = obj["email"] as? String ?? ""
                if !email.isEmpty {
                    self.selected = email
                    self.activeSessionKey = email
                    self.urlText = ""
                    _ = BrowserPool.shared.openBlank(named: email, onStatus: { [weak self] msg in
                        self?.status = msg
                    })
                }
                return "已新建空白隔离页（已添加空账号）"
            })
        }
    }

    private func poolSessionMissing(_ key: String) -> Bool {
        BrowserPool.shared.session(for: key) == nil
    }

    func loadEgoProfiles() {
        Backend.shared.call("list_profiles") { [weak self] res in
            guard let self = self else { return }
            guard case .success(let obj) = res, let list = obj["profiles"] as? [[String: Any]] else {
                self.status = "获取 ego profile 列表失败"
                return
            }
            self.egoProfiles = list.compactMap { d in
                guard let id = d["id"] as? String, let name = d["name"] as? String else { return nil }
                return EgoProfile(id: id, name: name)
            }
            let ids = Set(self.egoProfiles.map { $0.id })
            if !self.didLoadEgoProfiles {
                self.selectedProfileIds = ids
                self.didLoadEgoProfiles = true
            } else {
                self.selectedProfileIds = self.selectedProfileIds.intersection(ids)
            }
        }
    }

    func syncSelectedProfiles() {
        let ids = Array(selectedProfileIds)
        guard !ids.isEmpty, !busy else { return }
        busy = true
        status = "正在同步 \(ids.count) 个 ego profile..."
        Backend.shared.call("sync", ["profileIds": ids]) { [weak self] res in
            guard let self = self else { return }
            self.handle(res, okMsg: { obj in
                let added = obj["added"] as? Int ?? 0
                let updated = obj["updated"] as? Int ?? 0
                let idSynced = obj["id_synced"] as? Int ?? 0
                let ps = obj["profiles"] as? [[String: Any]] ?? []
                let okCount = ps.filter { $0["loginOk"] as? Bool == true }.count
                let synced = obj["syncedEmails"] as? [String] ?? []
                let syncedDeviceIds = obj["syncedDeviceIds"] as? [String: String] ?? [:]
                var rtUpdated = 0
                for email in synced {
                    guard let acc = self.accounts.first(where: { $0.email == email }),
                          acc.type == "cookie" else { continue }
                    if let rtPath = AppPaths.replaceRuntimeCookie(email: email, sourcePath: acc.secret) {
                        rtUpdated += 1
                        // 若该账号当前已打开内置页，立即向其隔离 dataStore 补注最新 cookie（含 meta.com）
                        if let s = BrowserPool.shared.session(for: email) {
                            let fresh = IsolatedCookie.load(path: rtPath)
                            if !fresh.isEmpty {
                                s.inject(fresh) {
                                    DispatchQueue.main.async { self.cookieRevision += 1 }
                                }
                            }
                            if let devId = syncedDeviceIds[email], !devId.isEmpty,
                               let data = try? JSONSerialization.data(withJSONObject: [devId]),
                               let arrJson = String(data: data, encoding: .utf8) {
                                s.webView.evaluateJavaScript("try{localStorage.setItem('hatch:debug:device-id', \(arrJson)[0]);}catch(e){}")
                            }
                        }
                    }
                }
                self.cookieRevision += 1
                return "已同步 \(okCount)/\(ps.count) 个登录态：新增 \(added) / 更新 \(updated)（设备ID \(idSynced)）"
            })
        }
    }

    func renameSelected(_ name: String) {
        guard let email = selected, !busy else { return }
        Backend.shared.call("rename", ["email": email, "name": name]) { [weak self] res in
            self?.handle(res, okMsg: { _ in name.isEmpty ? "已清除备注名" : "已改名为 \(name)" })
        }
    }

    func promoteBlank(oldEmail: String, newEmail: String, customName: String,
                      completion: ((Bool, String?) -> Void)? = nil) {
        let trimmedEmail = newEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty else {
            completion?(false, "邮箱 / 账号标识不能为空")
            return
        }
        guard !accounts.contains(where: { $0.email != oldEmail && $0.email.caseInsensitiveCompare(trimmedEmail) == .orderedSame }) else {
            completion?(false, "邮箱已存在：\(trimmedEmail)")
            return
        }
        guard !busy else {
            completion?(false, "当前正在执行其他操作，请稍候")
            return
        }
        busy = true
        status = "正在转为正式账号: \(trimmedEmail)..."

        let finishPromote: ([IsolatedCookie], String?, String?, Bool) -> Void = { [weak self] cookies, lsJSON, resumeURL, wasOpen in
            guard let self = self else { return }
            let srcURL = AppPaths.sourceCookiePath(trimmedEmail)
            let rtURL = AppPaths.runtimeCookiePath(trimmedEmail)
            let serialized = IsolatedCookie.serialize(cookies)
            do {
                try FileManager.default.createDirectory(at: AppPaths.cookiesDir, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: AppPaths.runtimeCookieDir, withIntermediateDirectories: true)
                try serialized.write(to: srcURL, atomically: true, encoding: .utf8)
                try serialized.write(to: rtURL, atomically: true, encoding: .utf8)
                if let ls = lsJSON, !ls.isEmpty, ls != "{}" {
                    let wd = AppPaths.webDataDir(trimmedEmail)
                    try FileManager.default.createDirectory(at: wd, withIntermediateDirectories: true)
                    try ls.write(to: wd.appendingPathComponent("localStorage.json"), atomically: true, encoding: .utf8)
                }
            } catch {
                self.busy = false
                self.status = "写入 Cookie 文件失败: \(error.localizedDescription)"
                completion?(false, self.status)
                return
            }

            let args: [String: Any] = [
                "oldEmail": oldEmail,
                "newEmail": trimmedEmail,
                "secret": srcURL.path,
                "name": trimmedName
            ]
            Backend.shared.call("promote_blank", args) { [weak self] res in
                guard let self = self else { return }
                self.busy = false
                switch res {
                case .success(let obj):
                    let ok = obj["ok"] as? Bool ?? false
                    if ok {
                        BrowserPool.shared.release(oldEmail, persist: false)
                        if let list = obj["accounts"] as? [[String: Any]] {
                            self.applyAccounts(list)
                        }
                        self.selected = trimmedEmail
                        self.activeSessionKey = nil
                        self.cookieRevision += 1
                        self.status = "已转为正式账号 \(trimmedEmail)（\(cookies.count) 条 Cookie）"
                        completion?(true, nil)
                        if wasOpen {
                            self.openInternal(initialURL: resumeURL)
                        }
                    } else {
                        let msg = obj["error"] as? String ?? "未知错误"
                        self.status = "转换失败: \(msg)"
                        completion?(false, msg)
                    }
                case .failure(let e):
                    self.status = "转换失败: \(e.localizedDescription)"
                    completion?(false, e.localizedDescription)
                }
            }
        }

        if let session = BrowserPool.shared.session(for: oldEmail) {
            let cur = session.currentURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let resume = (cur.hasPrefix("http://") || cur.hasPrefix("https://")) ? cur : nil
            session.exportCookies { cookies in
                session.captureLocalStorageIfMuse { lsJSON in
                    finishPromote(cookies, lsJSON, resume, true)
                }
            }
        } else {
            finishPromote([], nil, nil, false)
        }
    }

    func renameEmail(oldEmail: String, newEmail: String,
                     completion: ((Bool, String?) -> Void)? = nil) {
        let trimmed = newEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completion?(false, "邮箱 / 账号标识不能为空")
            return
        }
        if oldEmail == trimmed {
            completion?(true, nil)
            return
        }
        guard !accounts.contains(where: { $0.email != oldEmail && $0.email.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            completion?(false, "邮箱已存在：\(trimmed)")
            return
        }
        guard let acc = accounts.first(where: { $0.email == oldEmail }) else {
            completion?(false, "账号不存在")
            return
        }
        guard !busy else {
            completion?(false, "当前正在执行其他操作，请稍候")
            return
        }
        busy = true
        status = "正在修改邮箱: \(trimmed)..."

        let finishRename: ([IsolatedCookie]?, String?, String?, Bool) -> Void = { [weak self] liveCookies, lsJSON, resumeURL, wasOpen in
            guard let self = self else { return }
            let fm = FileManager.default
            var newSecret = acc.secret

            if acc.type == "cookie" {
                let cookiesDirStd = AppPaths.cookiesDir.standardizedFileURL.path
                let oldSecretStd = URL(fileURLWithPath: acc.secret).standardizedFileURL.path
                let isManagedSource = !acc.secret.isEmpty && oldSecretStd.hasPrefix(cookiesDirStd + "/")
                if isManagedSource {
                    let newSrc = AppPaths.sourceCookiePath(trimmed)
                    do {
                        try fm.createDirectory(at: AppPaths.cookiesDir, withIntermediateDirectories: true)
                        if let live = liveCookies, !live.isEmpty {
                            try IsolatedCookie.serialize(live).write(to: newSrc, atomically: true, encoding: .utf8)
                        } else if fm.fileExists(atPath: acc.secret) {
                            if newSrc.standardizedFileURL.path != oldSecretStd {
                                if fm.fileExists(atPath: newSrc.path) { try? fm.removeItem(at: newSrc) }
                                try fm.copyItem(at: URL(fileURLWithPath: acc.secret), to: newSrc)
                            }
                        } else {
                            try "[]".write(to: newSrc, atomically: true, encoding: .utf8)
                        }
                        if newSrc.standardizedFileURL.path != oldSecretStd {
                            try? fm.removeItem(atPath: acc.secret)
                        }
                        newSecret = newSrc.path
                    } catch {
                        self.busy = false
                        self.status = "迁移源文件失败: \(error.localizedDescription)"
                        completion?(false, self.status)
                        return
                    }
                }

                let oldRt = AppPaths.runtimeCookiePath(oldEmail)
                let newRt = AppPaths.runtimeCookiePath(trimmed)
                try? fm.createDirectory(at: AppPaths.runtimeCookieDir, withIntermediateDirectories: true)
                if let live = liveCookies, !live.isEmpty {
                    try? IsolatedCookie.serialize(live).write(to: newRt, atomically: true, encoding: .utf8)
                } else if fm.fileExists(atPath: oldRt.path) {
                    if oldRt.standardizedFileURL.path != newRt.standardizedFileURL.path {
                        if fm.fileExists(atPath: newRt.path) { try? fm.removeItem(at: newRt) }
                        try? fm.copyItem(at: oldRt, to: newRt)
                    }
                } else if !newSecret.isEmpty && fm.fileExists(atPath: newSecret) {
                    try? String(contentsOfFile: newSecret, encoding: .utf8).write(to: newRt, atomically: true, encoding: .utf8)
                }
                if oldRt.standardizedFileURL.path != newRt.standardizedFileURL.path {
                    try? fm.removeItem(at: oldRt)
                }
            }

            let oldWd = AppPaths.webDataDir(oldEmail)
            let newWd = AppPaths.webDataDir(trimmed)
            if let ls = lsJSON, !ls.isEmpty, ls != "{}" {
                try? fm.createDirectory(at: newWd, withIntermediateDirectories: true)
                try? ls.write(to: newWd.appendingPathComponent("localStorage.json"), atomically: true, encoding: .utf8)
            } else {
                let oldLs = oldWd.appendingPathComponent("localStorage.json")
                let newLs = newWd.appendingPathComponent("localStorage.json")
                if fm.fileExists(atPath: oldLs.path) && oldLs.standardizedFileURL.path != newLs.standardizedFileURL.path {
                    try? fm.createDirectory(at: newWd, withIntermediateDirectories: true)
                    if fm.fileExists(atPath: newLs.path) { try? fm.removeItem(at: newLs) }
                    try? fm.copyItem(at: oldLs, to: newLs)
                }
            }
            if oldWd.standardizedFileURL.path != newWd.standardizedFileURL.path {
                try? fm.removeItem(at: oldWd)
            }

            Backend.shared.call("rename_email", [
                "oldEmail": oldEmail,
                "newEmail": trimmed,
                "secret": newSecret
            ]) { [weak self] res in
                guard let self = self else { return }
                self.busy = false
                switch res {
                case .success(let obj):
                    let ok = obj["ok"] as? Bool ?? false
                    if ok {
                        if wasOpen {
                            BrowserPool.shared.release(oldEmail, persist: false)
                        }
                        BrowserPool.removeStoreData(for: oldEmail)
                        if let list = obj["accounts"] as? [[String: Any]] {
                            self.applyAccounts(list)
                        }
                        if let q = obj["quotas"] as? [String: Any] {
                            self.applyQuotas(q)
                        }
                        self.selected = trimmed
                        if self.activeSessionKey == oldEmail { self.activeSessionKey = nil }
                        self.cookieRevision += 1
                        self.status = "已将邮箱修改为 \(trimmed)"
                        completion?(true, nil)
                        if wasOpen && acc.type == "cookie" {
                            self.openInternal(initialURL: resumeURL)
                        }
                    } else {
                        let msg = obj["error"] as? String ?? "未知错误"
                        self.status = "修改邮箱失败: \(msg)"
                        completion?(false, msg)
                    }
                case .failure(let e):
                    self.status = "修改邮箱失败: \(e.localizedDescription)"
                    completion?(false, e.localizedDescription)
                }
            }
        }

        if let session = BrowserPool.shared.session(for: oldEmail) {
            let cur = session.currentURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let resume = (cur.hasPrefix("http://") || cur.hasPrefix("https://")) ? cur : nil
            session.exportCookies { cookies in
                session.captureLocalStorageIfMuse { lsJSON in
                    finishRename(cookies, lsJSON, resume, true)
                }
            }
        } else {
            finishRename(nil, nil, nil, false)
        }
    }

    func setKeepAlive(_ v: Int) {
        let val = max(0, min(50, v))
        keepAlive = val
        Backend.shared.call("set_ka", ["keepAlive": val]) { [weak self] res in
            self?.handle(res, okMsg: { _ in "保活上限已更新" })
        }
    }

    func daysText(_ t: Int) -> String {
        guard t > 0 else { return "未测" }
        let d = Double(Int(Date().timeIntervalSince1970) - t) / 86400.0
        return String(format: "%.1f天", d)
    }
}

// MARK: - 精致化视觉模组（参考叠号器）
extension View {
    func glassPanel(corner: CGFloat = 16) -> some View {
        self.background(
            RoundedRectangle(cornerRadius: corner)
                .fill(Color.white.opacity(0.78))
                .overlay(
                    RoundedRectangle(cornerRadius: corner)
                        .stroke(Color.white.opacity(0.95), lineWidth: 0.8)
                )
                .shadow(color: Color(red: 0.34, green: 0.36, blue: 0.62).opacity(0.08),
                        radius: 12, x: 0, y: 4)
        )
    }

    func pillButton(primary: Bool = false) -> some View {
        self.font(.system(size: 10.5, weight: primary ? .semibold : .medium))
            .padding(.horizontal, 8)
            .frame(minHeight: 23)
            .contentShape(RoundedRectangle(cornerRadius: 5))
            .modifier(LightTextButton(primary: primary, destructive: false))
    }

    func destructiveButton() -> some View {
        self.font(.system(size: 10.5, weight: .medium))
            .padding(.horizontal, 8)
            .frame(minHeight: 23)
            .contentShape(RoundedRectangle(cornerRadius: 5))
            .modifier(LightTextButton(primary: false, destructive: true))
    }

    func softIconButton() -> some View {
        self.font(.system(size: 12, weight: .regular))
            .foregroundColor(.secondary)
            .frame(width: 24, height: 24)
            .background(Color.clear, in: Circle())
    }

    func softField() -> some View {
        self.textFieldStyle(.plain)
            .font(.system(size: 11))
            .padding(.horizontal, 8)
            .frame(minHeight: 26)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.92)))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(Color.gray.opacity(0.16), lineWidth: 0.8))
    }
}

// 无边框文字按钮：静态透明，仅悬停时浅底反馈
struct LightTextButton: ViewModifier {
    let primary: Bool
    let destructive: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(hovered ? (destructive ? Color.red.opacity(0.10)
                                     : (primary ? Color.blue.opacity(0.10) : Color.gray.opacity(0.10)))
                                  : Color.clear)
            )
            .foregroundColor(destructive ? Color(red: 0.82, green: 0.22, blue: 0.18)
                             : (primary ? Color(red: 0.00, green: 0.42, blue: 0.88) : .primary.opacity(0.78)))
            .onHover { hovered = $0 }
            .buttonStyle(.plain)
    }
}

// MARK: - 账号卡片
struct AccountCard: View {
    let acc: Account
    let selected: Bool
    let isOpen: Bool
    let quota: QuotaInfo?
    let onSelect: () -> Void
    let onOpen: () -> Void
    @State private var lastTap: Date = .distantPast

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 10)
                .fill(selected ? Color.blue.opacity(0.06) : Color.white.opacity(0.72))
            if selected {
                Capsule().fill(Color(red: 0.00, green: 0.51, blue: 0.98))
                    .frame(width: 2.5, height: 26)
                    .padding(.leading, 6)
            }
            HStack(alignment: .center, spacing: 7) {
                Circle().fill(isOpen
                    ? Color(red: 0.12, green: 0.78, blue: 0.45)
                    : Color.gray.opacity(0.32))
                    .frame(width: 6, height: 6)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(acc.name.isEmpty ? acc.email : acc.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(selected ? .blue : .primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if !acc.name.isEmpty {
                            Text(acc.email)
                                .font(.system(size: 9))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 115, alignment: .leading)
                        }
                    }
                    HStack(spacing: 6) {
                        Text(isOpen ? "已开 · 内置页" : "未开")
                            .font(.system(size: 9.5))
                            .foregroundColor(isOpen ? .blue.opacity(0.8) : .secondary)
                            .fixedSize()
                        if let q = quota, !q.listDisplayText.isEmpty {
                            Spacer(minLength: 4)
                            Text(q.listDisplayText)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundColor(quotaColor)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help(q.extra.isEmpty ? q.text : "\(q.text) · \(q.extra)")
                        }
                    }
                }
                Spacer(minLength: 2)
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
        }
        .frame(height: 46)
        .overlay(RoundedRectangle(cornerRadius: 10)
            .stroke(selected ? Color.blue.opacity(0.35) : Color.gray.opacity(0.14), lineWidth: 0.8))
        .contentShape(Rectangle())
        .onTapGesture {
            let now = Date()
            if now.timeIntervalSince(lastTap) < 0.5 {
                lastTap = .distantPast
                onOpen()
            } else {
                lastTap = now
                onSelect()
            }
        }
    }

    private var quotaColor: Color {
        guard let q = quota else { return .secondary }
        if let p = q.percent {
            if p <= 10 { return Color(red: 0.85, green: 0.28, blue: 0.22) }
            if p <= 30 { return Color(red: 0.85, green: 0.52, blue: 0.10) }
        }
        return Color(red: 0.00, green: 0.42, blue: 0.88)
    }

}

// MARK: - 主界面
struct AccountDropDelegate: DropDelegate {
    let targetEmail: String
    let onDrop: (String) -> Void

    func performDrop(info: DropInfo) -> Bool {
        guard let item = info.itemProviders(for: [.utf8PlainText]).first else { return false }
        item.loadObject(ofClass: NSString.self) { obj, _ in
            guard let dragged = obj as? String, dragged != targetEmail else { return }
            DispatchQueue.main.async { onDrop(dragged) }
        }
        return true
    }
}

struct ContentView: View {
    @StateObject private var vm = VM()
    @StateObject private var pool = BrowserPool.shared
    @State private var showImporter = false
    @State private var showProfilePicker = false
    @State private var sidebarVisible = true
    @State private var hadSessions = false
    @State private var nameDraft = ""
    @State private var deleteTarget: Account?
    @State private var resetTarget: Account?
    @State private var promoteTarget: Account?
    @State private var changeEmailTarget: Account?
    @State private var searchText = ""

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 22, height: 22)
                        .cornerRadius(5)
                    Text("上号器 2.0")
                        .font(.system(size: 14, weight: .semibold))
                    Text("\(vm.accounts.count) 个账号 · \(vm.activeCount) 个已开")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.blue.opacity(0.06), in: Capsule())
                }
                Spacer()
                if vm.busy { ProgressView().scaleEffect(0.55) }
                Text(vm.status)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 260, alignment: .trailing)
                Button {
                    withAnimation { sidebarVisible.toggle() }
                } label: {
                    Image(systemName: "sidebar.right")
                        .softIconButton()
                        .foregroundColor(sidebarVisible
                            ? Color(red: 0.00, green: 0.51, blue: 0.98) : .secondary)
                }
                .buttonStyle(.plain)
                .help("显示/隐藏右侧边栏")
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .glassPanel(corner: 14)

            HStack(spacing: 10) {
                leftPanel.frame(width: 272)
                centerPanel.frame(maxWidth: .infinity, maxHeight: .infinity)
                if sidebarVisible {
                    sidebarPanel.frame(width: 224)
                }
            }
        }
        .padding(12)
        .frame(minWidth: 1040, minHeight: 680)
        .background(
            LinearGradient(
                colors: [Color(red: 0.965, green: 0.968, blue: 1.0),
                         Color(red: 0.925, green: 0.936, blue: 1.0)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        )
        .onAppear {
            vm.loadInitial()
            if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--export-to=") }) {
                vm.autoExportPath = String(arg.dropFirst("--export-to=".count))
            }
            DispatchQueue.main.async {
                if let w = NSApp.windows.first {
                    w.setContentSize(NSSize(width: 1200, height: 740))
                    w.titleVisibility = .hidden
                    w.titlebarAppearsTransparent = true
                    w.center()
                }
            }
        }
        .onReceive(pool.$sessions) { sessions in
            let has = !sessions.isEmpty
            if has != hadSessions {
                hadSessions = has
                withAnimation { sidebarVisible = !has }
            }
        }
        .onChange(of: vm.selected) { _ in
            nameDraft = vm.selectedAccount?.name ?? ""
        }
        .onChange(of: vm.accounts) { _ in
            if let acc = vm.selectedAccount, nameDraft != acc.name {
                nameDraft = acc.name
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [UTType.plainText],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                vm.importPaths(urls.map { $0.path })
            case .failure(let e):
                vm.status = "选择失败: \(e.localizedDescription)"
            }
        }
        .sheet(isPresented: $showProfilePicker) {
            ProfilePickerView(vm: vm)
        }
        .sheet(item: $promoteTarget) { acc in
            PromoteBlankView(vm: vm, account: acc)
        }
        .sheet(item: $changeEmailTarget) { acc in
            ChangeEmailView(vm: vm, account: acc)
        }
        .alert("确认清空重登", isPresented: Binding(
            get: { resetTarget != nil },
            set: { if !$0 { resetTarget = nil } }
        )) {
            Button("清空重登", role: .destructive) {
                if let t = resetTarget {
                    vm.resetAndRelogin(email: t.email)
                }
                resetTarget = nil
            }
            Button("取消", role: .cancel) { resetTarget = nil }
        } message: {
            Text("将清空「\(resetTarget?.name.isEmpty == false ? resetTarget!.name : (resetTarget?.email ?? ""))」的会话 Cookie 与缓存，保留设备 ID（hatch:debug:device-id 及设备凭证 Cookie），然后从原始 Cookie 文件重新注入并打开 muse.ai。")
        }
        .alert("确认删除账号", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let t = deleteTarget {
                    vm.selected = t.email
                    vm.deleteSelected()
                }
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("确定删除「\(deleteTarget?.name.isEmpty == false ? deleteTarget!.name : (deleteTarget?.email ?? ""))」吗？将移除账号记录并释放对应隔离实例。")
        }
    }

    private var leftPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("账号").font(.system(size: 12, weight: .semibold))
                Text("\(vm.accounts.count)")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.blue.opacity(0.06), in: Capsule())
                Spacer()
                Button {
                    vm.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise").softIconButton()
                }
                .buttonStyle(.plain)
                .help("刷新账号状态")
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField("搜索账号", text: $searchText)
                    .softField()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 7)

            HStack(spacing: 4) {
                Text("保活").font(.system(size: 10)).foregroundColor(.secondary).fixedSize()
                Button("−") { vm.setKeepAlive(vm.keepAlive - 1) }
                    .pillButton().fixedSize()
                let kaFormatter: NumberFormatter = {
                    let f = NumberFormatter()
                    f.numberStyle = .none
                    f.minimum = NSNumber(value: 0)
                    f.maximum = NSNumber(value: 50)
                    return f
                }()
                TextField("", value: Binding(
                    get: { vm.keepAlive },
                    set: { vm.setKeepAlive($0) }
                ), formatter: kaFormatter)
                    .multilineTextAlignment(.center)
                    .frame(width: 26)
                    .softField()
                Button("+") { vm.setKeepAlive(vm.keepAlive + 1) }
                    .pillButton().fixedSize()
                Text("· 存活 \(vm.activeCount)")
                    .font(.system(size: 10)).foregroundColor(.secondary).fixedSize()
                Spacer(minLength: 2)
                Button("导入 txt") { showImporter = true }
                    .pillButton(primary: true)
                    .fixedSize()
                    .disabled(vm.busy)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(vm.accounts.filter { acc in
                        searchText.isEmpty
                            || acc.name.localizedCaseInsensitiveContains(searchText)
                            || acc.email.localizedCaseInsensitiveContains(searchText)
                    }) { acc in
                        let selectAccount = {
                            vm.selected = acc.email
                            vm.activeSessionKey = pool.session(for: acc.email) != nil ? acc.email : nil
                            if vm.activeSessionKey == nil {
                                withAnimation { sidebarVisible = true }
                            }
                        }
                        AccountCard(
                            acc: acc,
                            selected: vm.selected == acc.email,
                            isOpen: pool.session(for: acc.email) != nil,
                            quota: vm.quotas[acc.email],
                            onSelect: selectAccount,
                            onOpen: {
                                vm.selected = acc.email
                                vm.openInternal()
                            }
                        )
                        .onDrag { NSItemProvider(object: acc.email as NSString) }
                        .onDrop(of: [.utf8PlainText], delegate: AccountDropDelegate(targetEmail: acc.email) { dragged in
                            vm.moveAccount(draggedEmail: dragged, before: acc.email)
                        })
                        .contextMenu {
                            Button(acc.type == "blank" ? "打开空白隔离页" : "打开内置页") {
                                selectAccount()
                                vm.openInternal()
                            }
                            if acc.type == "cookie" || acc.type == "profile" {
                                Button("当前 Cookie 注入 ego") {
                                    selectAccount()
                                    vm.openInEgo(email: acc.email)
                                }
                            }
                            if acc.type == "cookie" {
                                Divider()
                                Button("清空重登") {
                                    selectAccount()
                                    resetTarget = acc
                                }
                                Button("刷额度") {
                                    vm.refreshQuota(email: acc.email)
                                }
                                Button("导出 Cookie 文件") {
                                    exportCookieFile(email: acc.email, session: pool.session(for: acc.email))
                                }
                            } else if acc.type == "blank" {
                                Button("改邮箱并转正式账号") {
                                    selectAccount()
                                    promoteTarget = acc
                                }
                                if pool.session(for: acc.email) != nil {
                                    Button("导出 Cookie 文件") {
                                        exportCookieFile(email: acc.email, session: pool.session(for: acc.email))
                                    }
                                }
                            }
                            Divider()
                            Button("修改备注名") {
                                selectAccount()
                                withAnimation { sidebarVisible = true }
                            }
                            if acc.type != "blank" {
                                Button("修改邮箱") {
                                    selectAccount()
                                    changeEmailTarget = acc
                                }
                            }
                            Button("删除账号", role: .destructive) {
                                deleteTarget = acc
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
            .frame(maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    TextField("或粘贴 cookie 路径", text: $vm.importText)
                        .softField()
                    Button("导入") { vm.importTextLines() }
                        .pillButton()
                        .disabled(vm.busy)
                }
                HStack(spacing: 6) {
                    Button("内部打开") { vm.openInternal() }
                        .pillButton(primary: true)
                        .disabled(vm.selected == nil || vm.busy)
                    Button("当前Cookie注入ego") { vm.openInEgo() }
                        .pillButton()
                        .disabled(!vm.canInjectEgo || vm.busy)
                }
                HStack(spacing: 6) {
                    Button("空白隔离页") { vm.openBlank() }
                        .pillButton()
                    Button("释放全部实例") { vm.closeAll() }
                        .pillButton()
                        .disabled(vm.busy)
                }
                Button("从 ego 同步已登录账号") {
                    vm.loadEgoProfiles()
                    showProfilePicker = true
                }
                .pillButton()
                .disabled(vm.busy)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .glassPanel()
    }

    private var centerPanel: some View {
        VStack(spacing: 0) {
            if let key = vm.activeSessionKey,
               let s = pool.session(for: key) {
                SessionToolbarView(
                    session: s,
                    title: key.hasPrefix("__blank_") ? "空白隔离页" : (vm.accounts.first(where: { $0.email == key })?.name.isEmpty == false ? vm.accounts.first(where: { $0.email == key })!.name : key),
                    onExport: { exportCookieFile(email: key, session: s) },
                    onPromote: {
                        if let acc = vm.accounts.first(where: { $0.email == key }) {
                            promoteTarget = acc
                        }
                    },
                    onRelease: { pool.release(key); vm.activeSessionKey = nil },
                    onStatus: { vm.status = $0 }
                )
                .id(key)
            } else {
                HStack(spacing: 7) {
                    Circle().fill(Color.gray.opacity(0.35)).frame(width: 6, height: 6)
                    Text("未打开内部页").font(.system(size: 12, weight: .medium))
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(height: 44)
                .overlay(
                    Rectangle().fill(Color.gray.opacity(0.10)).frame(height: 0.8),
                    alignment: .bottom
                )
            }
            if let key = vm.activeSessionKey, let s = pool.session(for: key) {
                AnyView(IsolatedBrowserView(session: s))
                    .id(key)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 22, weight: .light))
                        .foregroundColor(Color(red: 0.00, green: 0.51, blue: 0.98).opacity(0.55))
                    if let acc = vm.selectedAccount {
                        Text(acc.type == "blank" ? "空白隔离页 · 未打开" : "\(acc.name.isEmpty ? acc.email : acc.name) · 未打开内部页")
                            .font(.system(size: 11)).foregroundColor(.secondary)
                        Button(acc.type == "blank" ? "打开空白隔离页" : "打开内置页") { vm.openInternal() }
                            .pillButton(primary: true)
                    } else {
                        Text("点左侧「内部打开」或「空白隔离页」")
                            .font(.system(size: 11)).foregroundColor(.secondary)
                        Button("新建空白隔离页") { vm.openBlank() }
                            .pillButton()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .glassPanel()
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var sidebarPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("账号信息").font(.system(size: 12.5, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            if let acc = vm.selectedAccount {
                VStack(alignment: .leading, spacing: 12) {
                    let runtimePath = runtimeCookiePath(for: acc)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("备注名").font(.system(size: 10)).foregroundColor(.secondary)
                        HStack(spacing: 5) {
                            TextField("输入名字", text: $nameDraft, onCommit: { vm.renameSelected(nameDraft) })
                                .softField()
                            Button("保存") { vm.renameSelected(nameDraft) }
                                .pillButton(primary: true)
                        }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text("邮箱").font(.system(size: 10)).foregroundColor(.secondary)
                            Spacer(minLength: 2)
                            if acc.type != "blank" {
                                Button("改邮箱") { changeEmailTarget = acc }
                                    .pillButton().fixedSize()
                            }
                        }
                        Text(acc.type == "blank" ? "空白页（无邮箱）" : acc.email)
                            .font(.system(size: 11)).textSelection(.enabled)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text("额度").font(.system(size: 10)).foregroundColor(.secondary)
                            if let q = vm.quotas[acc.email], !q.plan.isEmpty {
                                Text(q.plan).font(.system(size: 9.5)).foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 2)
                            if acc.type == "cookie" {
                                Button("刷额度") { vm.refreshQuota(email: acc.email) }
                                    .pillButton().fixedSize()
                            }
                        }
                        if let q = vm.quotas[acc.email] {
                            Text(q.text.isEmpty ? "未获取" : q.text)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(quotaColor(q))
                            if let p = q.percent {
                                Text("剩余额度 \(p)%")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(quotaColor(q))
                            }
                            if !q.detail.isEmpty {
                                Text(q.detail).font(.system(size: 9.5)).foregroundColor(.secondary)
                            }
                            if !q.extra.isEmpty {
                                Text("额外额度：\(q.extra)")
                                    .font(.system(size: 9.5)).foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                        } else {
                            Text(acc.type == "cookie" ? "点「刷额度」获取" : "无 cookie，无额度")
                                .font(.system(size: 10.5)).foregroundColor(.secondary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text("Cookie 过期日期").font(.system(size: 10)).foregroundColor(.secondary)
                            Spacer(minLength: 2)
                            if acc.type == "cookie" {
                                Button("清空重登") { resetTarget = acc }
                                    .destructiveButton().fixedSize()
                                    .help("清空会话 Cookie 与缓存（保留设备 ID），从原始 Cookie 文件重新注入并打开")
                            }
                        }
                        if acc.type == "cookie",
                           let path = runtimePath ?? (acc.secret.isEmpty ? nil : acc.secret) {
                            let cookies = IsolatedCookie.load(path: path)
                            if let dev = IsolatedCookie.deviceExpiry(path: path) {
                                Text(dateFormatter.string(from: dev.date))
                                    .font(.system(size: 11))
                                Text(remainingText(dev.date))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(Color(red: 0.00, green: 0.42, blue: 0.88))
                                Text("设备凭证 \(dev.name)")
                                    .font(.system(size: 9.5)).foregroundColor(.secondary)
                            } else if let exp = IsolatedCookie.earliestExpiry(path: path) {
                                Text(dateFormatter.string(from: exp))
                                    .font(.system(size: 11))
                                Text(remainingText(exp))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(Color(red: 0.00, green: 0.42, blue: 0.88))
                                Text("最早到期的一条（共 \(cookies.count) 条）")
                                    .font(.system(size: 9.5)).foregroundColor(.secondary)
                            } else {
                                Text("无有效 cookie（共 \(cookies.count) 条）")
                                    .font(.system(size: 11)).foregroundColor(.secondary)
                            }
                        } else {
                            Text("无 cookie 文件")
                                .font(.system(size: 11)).foregroundColor(.secondary)
                        }
                    }
                    .id(vm.cookieRevision)
                    if acc.type == "cookie" {
                        Button {
                            exportCookieFile(email: acc.email, session: pool.session(for: acc.email))
                        } label: {
                            Text("导出 Cookie 文件").frame(maxWidth: .infinity)
                        }
                        .pillButton()
                    } else if acc.type == "blank" {
                        Button {
                            promoteTarget = acc
                        } label: {
                            Text("改邮箱并转正式账号").frame(maxWidth: .infinity)
                        }
                        .pillButton(primary: true)
                        if pool.session(for: acc.email) != nil {
                            Button {
                                exportCookieFile(email: acc.email, session: pool.session(for: acc.email))
                            } label: {
                                Text("导出 Cookie 文件").frame(maxWidth: .infinity)
                            }
                            .pillButton()
                        }
                    }
                    Button {
                        deleteTarget = acc
                    } label: {
                        Text("删除账号").frame(maxWidth: .infinity)
                    }
                    .destructiveButton()
                }
                .padding(.horizontal, 12)
            } else {
                Text("未选择账号")
                    .font(.system(size: 11)).foregroundColor(.secondary)
                    .padding(.horizontal, 12)
            }
            Spacer()
            Text("隔离数据独立保存，不碰 ego profile")
                .font(.system(size: 9.5)).foregroundColor(.secondary)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
        }
        .glassPanel()
    }

    private var dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private func remainingText(_ exp: Date) -> String {
        let delta = Int(exp.timeIntervalSinceNow)
        if delta <= 0 { return "已过期 \(abs(delta) / 86400) 天" }
        let d = delta / 86400
        let h = (delta % 86400) / 3600
        if d > 0 { return "还有 \(d) 天 \(h) 小时过期" }
        let m = (delta % 3600) / 60
        return h > 0 ? "还有 \(h) 小时 \(m) 分过期" : "还有 \(max(m, 1)) 分过期"
    }

    private func quotaColor(_ q: QuotaInfo) -> Color {
        if let p = q.percent {
            if p <= 10 { return Color(red: 0.85, green: 0.28, blue: 0.22) }
            if p <= 30 { return Color(red: 0.85, green: 0.52, blue: 0.10) }
        }
        return Color(red: 0.00, green: 0.42, blue: 0.88)
    }

    private func exportCookieFile(email: String, session: BrowserSession?) {
        let doSave: ([IsolatedCookie]) -> Void = { cookies in
            guard let win = NSApp.keyWindow ?? NSApp.windows.first else { return }
            let panel = NSSavePanel()
            panel.title = "导出 Cookie 文件"
            let safe = email.map { ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") ? $0 : "_" }
            panel.nameFieldStringValue = "\(safe).txt"
            panel.allowedContentTypes = [.plainText]
            panel.canCreateDirectories = true
            panel.beginSheetModal(for: win) { resp in
                guard resp == .OK, let url = panel.url else { return }
                do {
                    try IsolatedCookie.serialize(cookies).write(to: url, atomically: true, encoding: .utf8)
                    self.vm.status = "已导出 \(cookies.count) 条 cookie 到 \(url.lastPathComponent)"
                } catch {
                    self.vm.status = "导出失败: \(error.localizedDescription)"
                }
            }
        }
        if let s = session {
            s.exportCookies { doSave($0) }
        } else if let acc = vm.accounts.first(where: { $0.email == email }),
                  let path = runtimeCookiePath(for: acc) {
            doSave(IsolatedCookie.load(path: path))
        }
    }

    private func runtimeCookiePath(for acc: Account) -> String? {
        guard acc.type == "cookie" else { return nil }
        return AppPaths.ensureRuntimeCookie(email: acc.email, sourcePath: acc.secret)
    }
}

struct ProfilePickerView: View {
    @ObservedObject var vm: VM
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("从 ego 同步已登录账号").font(.system(size: 13, weight: .semibold))
                Spacer()
                if !vm.egoProfiles.isEmpty {
                    Button(vm.selectedProfileIds.count == vm.egoProfiles.count ? "取消全选" : "全选") {
                        if vm.selectedProfileIds.count == vm.egoProfiles.count {
                            vm.selectedProfileIds.removeAll()
                        } else {
                            vm.selectedProfileIds = Set(vm.egoProfiles.map { $0.id })
                        }
                    }
                    .font(.system(size: 10))
                    .buttonStyle(.plain)
                    .foregroundColor(Color(red: 0.00, green: 0.51, blue: 0.98))
                }
            }
            if vm.egoProfiles.isEmpty {
                Text("未获取到 profile").font(.system(size: 11)).foregroundColor(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(vm.egoProfiles) { p in
                            let isSel = vm.selectedProfileIds.contains(p.id)
                            Button {
                                if isSel { vm.selectedProfileIds.remove(p.id) }
                                else { vm.selectedProfileIds.insert(p.id) }
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: isSel ? "checkmark.square.fill" : "square")
                                        .font(.system(size: 12))
                                        .foregroundColor(isSel
                                            ? Color(red: 0.00, green: 0.51, blue: 0.98) : .gray)
                                    Text(p.name).font(.system(size: 11)).lineLimit(1)
                                    Spacer()
                                }
                                .padding(8)
                                .background(RoundedRectangle(cornerRadius: 8)
                                    .fill(isSel ? Color.blue.opacity(0.10) : Color.gray.opacity(0.06)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            HStack(spacing: 6) {
                Button("刷新列表") { vm.loadEgoProfiles() }.pillButton()
                Spacer()
                Button("取消") { presentationMode.wrappedValue.dismiss() }.pillButton()
                Button("同步选中 (\(vm.selectedProfileIds.count))") {
                    vm.syncSelectedProfiles()
                    presentationMode.wrappedValue.dismiss()
                }
                .pillButton(primary: true)
                .disabled(vm.selectedProfileIds.isEmpty || vm.busy)
            }
        }
        .padding(14)
        .frame(width: 340, height: 380)
    }
}

struct PromoteBlankView: View {
    @ObservedObject var vm: VM
    let account: Account
    @Environment(\.presentationMode) private var presentationMode
    @State private var emailDraft = ""
    @State private var nameDraft = ""
    @State private var errorMsg: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("改邮箱并转为正式账号")
                .font(.system(size: 13.5, weight: .semibold))
            Text("将当前空白隔离页的 Cookie 与 localStorage（muse.ai）保存为正式持久化账号，后续自动落盘到 data/cookies/ 与 data/runtime_cookies/。")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text("邮箱 / 账号标识").font(.system(size: 10)).foregroundColor(.secondary)
                TextField("例如 user@example.com", text: $emailDraft)
                    .softField()
                    .onSubmit { submit() }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("备注名（可选，留空显示邮箱）").font(.system(size: 10)).foregroundColor(.secondary)
                TextField("可选备注名", text: $nameDraft)
                    .softField()
                    .onSubmit { submit() }
            }

            if let err = errorMsg {
                Text(err)
                    .font(.system(size: 10.5))
                    .foregroundColor(Color(red: 0.85, green: 0.22, blue: 0.18))
            }

            Spacer(minLength: 2)

            HStack(spacing: 6) {
                Spacer()
                Button("取消") { presentationMode.wrappedValue.dismiss() }
                    .pillButton()
                Button("保存并转正式账号") { submit() }
                    .pillButton(primary: true)
                    .disabled(emailDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vm.busy)
            }
        }
        .padding(16)
        .frame(width: 360, height: 240)
        .onAppear {
            if !account.name.isEmpty && !account.name.hasPrefix("空白页 ") {
                nameDraft = account.name
            }
        }
    }

    private func submit() {
        errorMsg = nil
        vm.promoteBlank(oldEmail: account.email, newEmail: emailDraft, customName: nameDraft) { ok, err in
            if ok {
                presentationMode.wrappedValue.dismiss()
            } else {
                errorMsg = err ?? "转换失败"
            }
        }
    }
}

struct ChangeEmailView: View {
    @ObservedObject var vm: VM
    let account: Account
    @Environment(\.presentationMode) private var presentationMode
    @State private var emailDraft = ""
    @State private var errorMsg: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("修改邮箱（账号标识）")
                .font(.system(size: 13.5, weight: .semibold))
            Text("将同步迁移该账号的运行态 Cookie、localStorage 与额度缓存；若源文件位于 data/cookies/ 下也会一并改名（外部导入路径保持不变）。")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text("新邮箱 / 账号标识").font(.system(size: 10)).foregroundColor(.secondary)
                TextField("例如 user@example.com", text: $emailDraft)
                    .softField()
                    .onSubmit { submit() }
            }

            if let err = errorMsg {
                Text(err)
                    .font(.system(size: 10.5))
                    .foregroundColor(Color(red: 0.85, green: 0.22, blue: 0.18))
            }

            Spacer(minLength: 2)

            HStack(spacing: 6) {
                Spacer()
                Button("取消") { presentationMode.wrappedValue.dismiss() }
                    .pillButton()
                Button("保存") { submit() }
                    .pillButton(primary: true)
                    .disabled(emailDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vm.busy)
            }
        }
        .padding(16)
        .frame(width: 360, height: 200)
        .onAppear {
            emailDraft = account.email
        }
    }

    private func submit() {
        errorMsg = nil
        vm.renameEmail(oldEmail: account.email, newEmail: emailDraft) { ok, err in
            if ok {
                presentationMode.wrappedValue.dismiss()
            } else {
                errorMsg = err ?? "修改失败"
            }
        }
    }
}

// MARK: - 内置页顶部工具栏（实时显示当前链接 + 支持前进/后退/复制/跳转）
struct SessionToolbarView: View {
    @ObservedObject var session: BrowserSession
    let title: String
    let onExport: () -> Void
    let onPromote: () -> Void
    let onRelease: () -> Void
    let onStatus: (String) -> Void

    @State private var addressDraft = ""
    @FocusState private var isEditingURL: Bool

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Color(red: 0.12, green: 0.78, blue: 0.45))
                .frame(width: 6, height: 6)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .frame(maxWidth: 110, alignment: .leading)

            HStack(spacing: 1) {
                Button { session.goBack() } label: {
                    Image(systemName: "chevron.left").softIconButton()
                }
                .buttonStyle(.plain)
                .disabled(!session.canGoBack)
                .opacity(session.canGoBack ? 1 : 0.35)
                .help("后退")

                Button { session.goForward() } label: {
                    Image(systemName: "chevron.right").softIconButton()
                }
                .buttonStyle(.plain)
                .disabled(!session.canGoForward)
                .opacity(session.canGoForward ? 1 : 0.35)
                .help("前进")
            }

            HStack(spacing: 4) {
                TextField("输入网址后回车或点前往", text: $addressDraft)
                    .focused($isEditingURL)
                    .onSubmit { submitURL() }
                    .softField()
                    .frame(minWidth: 180, maxWidth: .infinity)
                    .help(session.currentURL.isEmpty ? "当前无链接" : session.currentURL)

                Button("前往") { submitURL() }
                    .pillButton(primary: true)
                    .fixedSize()

                Button {
                    let target = session.currentURL.isEmpty ? addressDraft : session.currentURL
                    guard !target.isEmpty else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(target, forType: .string)
                    onStatus("已复制链接")
                } label: {
                    Image(systemName: "doc.on.doc").softIconButton()
                }
                .buttonStyle(.plain)
                .disabled(session.currentURL.isEmpty && addressDraft.isEmpty)
                .help("复制当前链接")
            }

            if session.isBlank {
                Button("转正式账号") { onPromote() }
                    .pillButton(primary: true)
                    .fixedSize()
            }
            Button("导出 Cookie") { onExport() }
                .pillButton()
                .fixedSize()
            Button {
                session.reload()
            } label: {
                Image(systemName: "arrow.clockwise").softIconButton()
            }
            .buttonStyle(.plain)
            .help("刷新当前页面")

            Button("释放此页") { onRelease() }
                .pillButton()
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .overlay(
            Rectangle().fill(Color.gray.opacity(0.10)).frame(height: 0.8),
            alignment: .bottom
        )
        .onAppear {
            addressDraft = session.currentURL
        }
        .onChange(of: session.currentURL) { newValue in
            if !isEditingURL {
                addressDraft = newValue
            }
        }
        .onChange(of: isEditingURL) { editing in
            if !editing && !session.currentURL.isEmpty {
                addressDraft = session.currentURL
            }
        }
    }

    private func submitURL() {
        let trimmed = addressDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if session.navigate(trimmed) {
            addressDraft = session.currentURL
            isEditingURL = false
            onStatus("正在打开 \(session.currentURL)")
        } else {
            onStatus("无效地址：\(trimmed)")
        }
    }
}

@main
struct ShanghaoqiApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
