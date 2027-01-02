import SwiftUI
import Foundation
import UniformTypeIdentifiers

// MARK: - 数据模型
enum AccountSite: String, CaseIterable, Identifiable {
    case muse
    case google
    case mail

    var id: String { rawValue }

    static func parse(_ raw: String?) -> AccountSite {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "google", "gemini", "gemini.google.com", "antigravity", "agy", "antigravity.google", "antigravity.google.com":
            return .google
        case "mail", "email", "generic", "other":
            return .mail
        default:
            return .muse
        }
    }

    var displayName: String {
        switch self {
        case .muse: return "Muse"
        case .google: return "Google"
        case .mail: return "Mail"
        }
    }

    var defaultURL: String {
        switch self {
        case .muse: return "https://muse.ai/"
        case .google: return "https://gemini.google.com/app"
        case .mail: return ""
        }
    }

    var badgeColor: Color {
        switch self {
        case .muse: return Color(red: 0.00, green: 0.42, blue: 0.88)
        case .google: return Color(red: 0.43, green: 0.28, blue: 0.85)
        case .mail: return Color(red: 0.45, green: 0.48, blue: 0.54)
        }
    }
}

enum AccountGroupFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case muse = "Muse"
    case google = "Google"
    case mail = "Mail"

    var id: String { rawValue }

    func matches(_ acc: Account) -> Bool {
        switch self {
        case .all: return true
        case .muse: return acc.type != "blank" && acc.siteEnum == .muse
        case .google: return acc.type != "blank" && acc.siteEnum == .google
        case .mail: return acc.type != "blank" && acc.siteEnum == .mail
        }
    }
}

enum EgoSyncTarget: String, CaseIterable, Identifiable {
    case muse
    case gemini
    case antigravity

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .muse: return "Muse"
        case .gemini: return "Gemini"
        case .antigravity: return "AGY"
        }
    }

    var displayName: String {
        switch self {
        case .muse: return "Muse"
        case .gemini: return "Gemini"
        case .antigravity: return "Antigravity"
        }
    }

    var defaultDomainsText: String {
        switch self {
        case .muse: return "muse.ai, meta.com"
        case .gemini: return "google.com, gemini.google.com, googleusercontent.com, gstatic.com"
        case .antigravity: return "google.com, antigravity.google.com, antigravity.google, googleusercontent.com, gstatic.com"
        }
    }
}

private let sourceNoneKey = "__NONE__"

struct SourceFilterOption: Identifiable, Equatable {
    let key: String
    let label: String
    let count: Int
    var id: String { key }
}

enum AccountSortMode: String, CaseIterable, Identifiable {
    case manual
    case quotaHigh
    case expirySoon
    case recentUsed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .manual: return "手动排序"
        case .quotaHigh: return "剩余额度优先"
        case .expirySoon: return "额度刷新优先"
        case .recentUsed: return "最近使用"
        }
    }
}

enum AccountAlertFilter: String, CaseIterable, Identifiable {
    case none
    case expiringSoon
    case lowQuota

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "全部状态"
        case .expiringSoon: return "Cookie将过期(3天)"
        case .lowQuota: return "低额度(≤20%)"
        }
    }
}

private var appVersionLabel: String {
    (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
        .flatMap { $0.isEmpty ? nil : $0 } ?? "2.0.17"
}

enum GoogleSubFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case gemini = "Gemini"
    case antigravity = "AGY"
    case untagged = "未细分"

    var id: String { rawValue }

    func matches(_ acc: Account) -> Bool {
        switch self {
        case .all: return true
        case .gemini: return acc.googleApps.contains("gemini")
        case .antigravity: return acc.googleApps.contains("antigravity")
        case .untagged: return acc.googleApps.isEmpty
        }
    }
}

struct Account: Identifiable, Equatable {
    let email: String
    let type: String
    let secret: String
    var profileId: String
    var lastUsed: Int
    var name: String
    var createdBy: String = ""
    var site: String = ""
    var effectiveSite: String = "muse"
    var homeUrl: String = ""
    var resolvedHomeUrl: String = ""
    var proxy: String = ""
    var googleApps: [String] = []
    var id: String { email }

    var siteEnum: AccountSite {
        if type == "blank" { return .mail }
        return AccountSite.parse(effectiveSite.isEmpty ? site : effectiveSite)
    }

    var supportsQuota: Bool {
        type == "cookie" && (siteEnum == .muse || siteEnum == .google)
    }

    var mailBadgeLabel: String {
        let low = resolvedHomeUrl.lowercased()
        if low.contains("163.com") { return "163" }
        if low.contains("126.com") { return "126" }
        if low.contains("outlook.") || low.contains("live.com") { return "Outlook" }
        if low.contains("mail.google.com") { return "Gmail" }
        if low.contains("qq.com") { return "QQ" }
        if low.contains("icloud.com") { return "iCloud" }
        return "Mail"
    }
}

struct QuotaInfo: Codable, Equatable {
    var plan: String = ""
    var text: String = ""
    var percent: Int?
    var detail: String = ""
    var extra: String = ""
    var status: String = ""
    var source: String = ""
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

    private static let monthMap: [String: Int] = [
        "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3,
        "apr": 4, "april": 4, "may": 5, "jun": 6, "june": 6,
        "jul": 7, "july": 7, "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10, "nov": 11, "november": 11, "dec": 12, "december": 12,
    ]

    var weeklyResetMonthDay: (month: Int, day: Int)? {
        let raw = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let lines = raw.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let weeklyLines = lines.filter {
            let l = $0.lowercased()
            return l.contains("weekly") || $0.contains("每周")
        }
        let target: String
        if !weeklyLines.isEmpty {
            target = weeklyLines.joined(separator: " ")
        } else if raw.contains("当前用量") || raw.contains("当前已用") {
            return nil
        } else {
            target = raw
        }
        let enPattern = #"resets?(?:\s+on)?\s+(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\s+(\d{1,2})\b"#
        if let regex = try? NSRegularExpression(pattern: enPattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: target, range: NSRange(target.startIndex..., in: target)),
           let mr = Range(match.range(at: 1), in: target),
           let dr = Range(match.range(at: 2), in: target),
           let m = Self.monthMap[target[mr].lowercased()],
           let d = Int(target[dr]), (1...31).contains(d) {
            return (m, d)
        }
        let zhPattern = #"(\d{1,2})月(\d{1,2})日"#
        if let regex = try? NSRegularExpression(pattern: zhPattern),
           let match = regex.firstMatch(in: target, range: NSRange(target.startIndex..., in: target)),
           let mr = Range(match.range(at: 1), in: target),
           let dr = Range(match.range(at: 2), in: target),
           let m = Int(target[mr]), (1...12).contains(m),
           let d = Int(target[dr]), (1...31).contains(d) {
            return (m, d)
        }
        return nil
    }

    var weeklyResetLabel: String? {
        guard let md = weeklyResetMonthDay else { return nil }
        return "\(md.month)月\(md.day)日"
    }

    var weeklyResetDaysRemaining: Int? {
        guard let md = weeklyResetMonthDay else { return nil }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let year = cal.component(.year, from: today)
        guard let thisYearDate = cal.date(from: DateComponents(year: year, month: md.month, day: md.day)) else {
            return nil
        }
        var diff = cal.dateComponents([.day], from: today, to: thisYearDate).day ?? 0
        if diff < -60,
           let nextYearDate = cal.date(from: DateComponents(year: year + 1, month: md.month, day: md.day)) {
            diff = cal.dateComponents([.day], from: today, to: nextYearDate).day ?? diff
        }
        return diff
    }

    var weeklyResetCountdownLabel: String? {
        guard let diff = weeklyResetDaysRemaining else { return nil }
        if diff == 0 { return "今天" }
        if diff > 0 { return "剩\(diff)天" }
        return "待刷新"
    }

    var zhText: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var out = trimmed
        if let regex = try? NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)\s*%\s*used\b"#, options: [.caseInsensitive]) {
            out = regex.stringByReplacingMatches(
                in: out,
                range: NSRange(out.startIndex..., in: out),
                withTemplate: "已用 $1%"
            )
        }
        out = out.replacingOccurrences(of: "已使用", with: "已用")
        return out
    }

    var listDisplayText: String {
        var base = zhText
        if let reset = weeklyResetLabel, !base.isEmpty {
            base = base.replacingOccurrences(of: "(\(reset))", with: "")
                .replacingOccurrences(of: "（\(reset)）", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let rem = remainingTokensLabel {
            return base.isEmpty ? rem : "\(base) · \(rem)"
        }
        let ext = extra.trimmingCharacters(in: .whitespacesAndNewlines)
        if ext.hasPrefix("周剩 ") {
            return base.isEmpty ? ext : "\(base) · \(ext)"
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
    @Published var cookieDomains: [String] = ["muse.ai", "meta.com"]
    @Published var quotas: [String: QuotaInfo] = [:]
    @Published var selected: String?
    @Published var activeSessionKey: String?
    @Published var urlText: String = ""
    @Published var importText = ""
    @Published var status = "就绪"
    @Published var busy = false
    @Published var cookieRevision = 0
    @Published var expiryDates: [String: Date] = [:]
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
            let rawSite = d["site"] as? String ?? ""
            let effSite = d["effectiveSite"] as? String ?? (type == "blank" ? "blank" : (rawSite.isEmpty ? "muse" : rawSite))
            let rawHome = d["homeUrl"] as? String ?? ""
            let resolvedHome = d["resolvedHomeUrl"] as? String ?? rawHome
            let proxyVal = (d["proxy"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let apps = d["googleApps"] as? [String] ?? []
            return Account(email: email, type: type, secret: secret,
                           profileId: d["profileId"] as? String ?? "",
                           lastUsed: d["lastUsed"] as? Int ?? 0,
                           name: d["name"] as? String ?? "",
                           createdBy: d["createdBy"] as? String ?? "",
                           site: rawSite,
                           effectiveSite: effSite,
                           homeUrl: rawHome,
                           resolvedHomeUrl: resolvedHome,
                           proxy: proxyVal,
                           googleApps: apps)
        }
        syncProxyCacheWithAccounts()
        rebuildExpiryCache()
    }

    private var migratedLegacyProxies = false
    private func syncProxyCacheWithAccounts() {
        let localAll = AccountProxyStore.loadAll()
        var pendingMigrations: [(String, String)] = []
        for acc in accounts {
            let p = acc.proxy.trimmingCharacters(in: .whitespacesAndNewlines)
            let localP = localAll[acc.email]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !p.isEmpty {
                if localP != p {
                    AccountProxyStore.save(p, for: acc.email)
                }
            } else if !localP.isEmpty && !migratedLegacyProxies {
                pendingMigrations.append((acc.email, localP))
            } else if !localP.isEmpty {
                AccountProxyStore.save("", for: acc.email)
            }
        }
        if !migratedLegacyProxies {
            migratedLegacyProxies = true
            for (em, p) in pendingMigrations {
                Backend.shared.call("set_proxy", ["email": em, "proxy": p]) { [weak self] res in
                    if case .success(let obj) = res, let arr = obj["accounts"] as? [[String: Any]] {
                        self?.applyAccounts(arr)
                    }
                }
            }
        }
    }

    func rebuildExpiryCache() {
        let snapshot = accounts
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var map: [String: Date] = [:]
            for acc in snapshot where acc.type == "cookie" {
                let path = AppPaths.ensureRuntimeCookie(email: acc.email, sourcePath: acc.secret) ?? (acc.secret.isEmpty ? nil : acc.secret)
                guard let p = path else { continue }
                if acc.siteEnum == .muse, let dev = IsolatedCookie.deviceExpiry(path: p) {
                    map[acc.email] = dev.date
                } else if acc.siteEnum == .google, let cred = IsolatedCookie.googleLoginExpiry(path: p) {
                    map[acc.email] = cred.date
                } else if let exp = IsolatedCookie.earliestExpiry(path: p) {
                    map[acc.email] = exp
                }
            }
            DispatchQueue.main.async {
                self?.expiryDates = map
            }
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
                source: d["source"] as? String ?? "",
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
            if let cfg = obj["config"] as? [String: Any] {
                keepAlive = cfg["KeepAlive"] as? Int ?? keepAlive
                if let ds = cfg["CookieDomains"] as? [String], !ds.isEmpty {
                    cookieDomains = ds
                }
            }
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
                    if let ds = cfg["CookieDomains"] as? [String], !ds.isEmpty {
                        self.cookieDomains = ds
                    }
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
        let acc = accounts.first(where: { $0.email == email })
        if let acc = acc, !acc.supportsQuota {
            status = "该账号分组不支持额度查询"
            return
        }
        busy = true
        status = "正在获取额度: \(email)..."
        let runBackend = { [weak self] in
            Backend.shared.call("quota", ["email": email]) { [weak self] res in
                guard let self = self else { return }
                self.handle(res, okMsg: { obj in
                    let q = (obj["quota"] as? [String: Any])
                    if q?["ok"] as? Bool == true {
                        let txt = q?["text"] as? String ?? ""
                        return txt.isEmpty ? "额度已刷新" : "额度已刷新：\(txt)"
                    }
                    return "额度获取失败: \(q?["error"] as? String ?? "未知错误")"
                })
            }
        }
        if let acc = acc, acc.siteEnum == .google {
            let defaultPlan = acc.googleApps.map { $0 == "antigravity" ? "AGY" : "Gemini" }.joined(separator: " / ")
            let planFallback = defaultPlan.isEmpty ? "Google AI" : defaultPlan
            let saveQuota: ([String: Any], String) -> Void = { [weak self] qDict, okLabel in
                Backend.shared.call("set_quota", ["email": email, "quota": qDict]) { [weak self] res in
                    self?.handle(res, okMsg: { _ in okLabel })
                }
            }
            let runProbe = { [weak self] in
                guard let self = self else { return }
                let rtPath = AppPaths.ensureRuntimeCookie(email: email, sourcePath: acc.secret) ?? acc.secret
                self.status = "正在通过隔离页读取 Gemini 实时用量: \(email)..."
                GeminiUsageProbe.fetch(email: email, cookiePath: rtPath, defaultPlan: planFallback) { [weak self] qDict, _ in
                    guard let self = self else { return }
                    if let qDict = qDict {
                        let txt = qDict["text"] as? String ?? ""
                        saveQuota(qDict, "Gemini 额度已刷新：\(txt)")
                    } else {
                        runBackend()
                    }
                }
            }
            if let s = BrowserPool.shared.session(for: email), !s.isBlank {
                let cur = s.currentURL.lowercased()
                if cur.contains("gemini.google.com/usage") || cur.contains("one.google.com/ai") {
                    GeminiUsageProbe.extractFromWebView(s.webView) { [weak self] parsed in
                        guard let self = self else { return }
                        if let parsed = parsed, parsed["loginExpired"] as? Bool == true {
                            self.busy = false
                            self.status = "Google 登录态已失效"
                            return
                        }
                        if let parsed = parsed,
                           let qDict = GeminiUsageProbe.buildQuotaDict(from: parsed, defaultPlan: planFallback) {
                            let txt = qDict["text"] as? String ?? ""
                            s.autoPersistCookiesOnly {
                                saveQuota(qDict, "已从当前页面读取额度：\(txt)")
                            }
                            return
                        }
                        s.autoPersistCookiesOnly { runProbe() }
                    }
                    return
                }
                s.autoPersistCookiesOnly { runProbe() }
                return
            }
            runProbe()
            return
        }
        if let s = BrowserPool.shared.session(for: email), !s.isBlank {
            s.autoPersistCookiesOnly { runBackend() }
        } else {
            runBackend()
        }
    }

    func applyLiveGoogleUsage(email: String, parsed: [String: Any]) {
        guard let acc = accounts.first(where: { $0.email == email }), acc.siteEnum == .google else { return }
        if parsed["loginExpired"] as? Bool == true { return }
        let defaultPlan = acc.googleApps.map { $0 == "antigravity" ? "AGY" : "Gemini" }.joined(separator: " / ")
        let planFallback = defaultPlan.isEmpty ? "Google AI" : defaultPlan
        guard let qDict = GeminiUsageProbe.buildQuotaDict(from: parsed, defaultPlan: planFallback) else { return }
        Backend.shared.call("set_quota", ["email": email, "quota": qDict]) { [weak self] res in
            guard let self = self else { return }
            if case .success(let obj) = res, let q = obj["quotas"] as? [String: Any] {
                self.applyQuotas(q)
                if let txt = qDict["text"] as? String, !txt.isEmpty {
                    self.status = "已自动更新 Gemini 额度：\(txt)"
                }
            }
        }
    }

    func saveManualQuota(email: String, plan: String, text: String, percent: Int?, detail: String,
                         completion: ((Bool, String?) -> Void)? = nil) {
        var qDict: [String: Any] = [
            "source": "manual",
            "plan": plan.trimmingCharacters(in: .whitespacesAndNewlines),
            "text": text.trimmingCharacters(in: .whitespacesAndNewlines),
            "detail": detail.trimmingCharacters(in: .whitespacesAndNewlines),
        ]
        if let p = percent { qDict["percent"] = max(0, min(100, p)) }
        Backend.shared.call("set_quota", ["email": email, "quota": qDict]) { [weak self] res in
            guard let self = self else { return }
            self.handle(res, okMsg: { _ in "已保存额度记录" })
            if case .success(let obj) = res, obj["ok"] as? Bool == true {
                completion?(true, nil)
            } else {
                completion?(false, "保存失败")
            }
        }
    }

    func syncQuotaSilently(email: String) {
        if let acc = accounts.first(where: { $0.email == email }), !acc.supportsQuota {
            return
        }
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

    func releaseSession(email: String) {
        let acc = accounts.first(where: { $0.email == email })
        let shouldSyncQuota = (acc?.supportsQuota == true) && !email.hasPrefix("__blank_")
        if activeSessionKey == email { activeSessionKey = nil }
        if let s = BrowserPool.shared.session(for: email), !s.isBlank {
            s.autoPersist { [weak self] in
                BrowserPool.shared.release(email, persist: false)
                if shouldSyncQuota {
                    self?.syncQuotaSilently(email: email)
                }
            }
        } else {
            BrowserPool.shared.release(email)
            if shouldSyncQuota {
                syncQuotaSilently(email: email)
            }
        }
    }

    func closeAll() {
        guard !busy else { return }
        busy = true; status = "释放全部实例..."
        let quotaEmails = BrowserPool.shared.sessions.keys.filter { email in
            !email.hasPrefix("__blank_") && accounts.first(where: { $0.email == email })?.supportsQuota == true
        }
        let sessionsToPersist = Array(BrowserPool.shared.sessions.values.filter { !$0.isBlank })
        let finishClose: () -> Void = { [weak self] in
            guard let self = self else { return }
            BrowserPool.shared.releaseAll()
            self.activeSessionKey = nil
            Backend.shared.call("close_all") { [weak self] res in
                guard let self = self else { return }
                self.handle(res, okMsg: { _ in "已释放全部实例" })
                for em in quotaEmails {
                    self.syncQuotaSilently(email: em)
                }
            }
        }
        guard !sessionsToPersist.isEmpty else {
            finishClose()
            return
        }
        let group = DispatchGroup()
        for s in sessionsToPersist {
            group.enter()
            s.autoPersist { group.leave() }
        }
        group.notify(queue: .main) {
            finishClose()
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
        let accSite = acc.siteEnum
        let defaultURL = acc.resolvedHomeUrl.isEmpty ? nil : acc.resolvedHomeUrl
        BrowserPool.shared.open(
            email: email, cookiePath: runtimePath ?? acc.secret,
            site: accSite.rawValue,
            defaultURL: defaultURL,
            initialURL: initialURL,
            onDone: { [weak self] ok in
                guard let self = self else { return }
                self.busy = false
                if accSite == .mail {
                    self.status = ok ? "已打开 \(email)" : "已打开 \(email) · 请确认登录态"
                } else {
                    self.status = ok ? "已打开 \(email) · \(accSite.displayName) 已登录" : "已打开 \(email) · 未检测到 \(accSite.displayName) 登录态"
                }
                self.activeSessionKey = email
                if ok && acc.supportsQuota { self.syncQuotaSilently(email: email) }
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
            },
            onGoogleUsageExtracted: { [weak self] parsed in
                self?.applyLiveGoogleUsage(email: email, parsed: parsed)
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
        let accSite = accounts.first(where: { $0.email == targetEmail })?.siteEnum ?? .muse
        busy = true
        status = accSite == .muse
            ? "正在将最新 Cookie 与设备 ID 同步至 ego lite: \(targetEmail)..."
            : "正在将最新 Cookie 同步至 ego lite: \(targetEmail)..."
        flushLiveCookies(email: targetEmail) { [weak self] in
            Backend.shared.call("open", ["email": targetEmail]) { [weak self] res in
                self?.handle(res, okMsg: { obj in
                    let ok = obj["loginOk"] as? Bool ?? false
                    let label = accSite == .mail ? "页面" : accSite.displayName
                    return ok ? "当前 Cookie 已注入 ego · \(label) 已登录" : "当前 Cookie 已注入 ego · 未检测到登录态"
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
        BrowserPool.shared.resetStore(for: email, sourceCookiePath: acc.secret, site: acc.siteEnum.rawValue) { [weak self] in
            guard let self = self else { return }
            self.cookieRevision += 1
            self.busy = false
            self.openInternal()
        }
    }

    func setSite(email: String, site: AccountSite, homeUrl: String? = nil, apps: [String]? = nil,
                 completion: ((Bool) -> Void)? = nil) {
        if let idx = accounts.firstIndex(where: { $0.email == email }) {
            accounts[idx].site = site.rawValue
            accounts[idx].effectiveSite = site.rawValue
            if let a = apps { accounts[idx].googleApps = a }
            else if site != .google { accounts[idx].googleApps = [] }
            if let hu = homeUrl { accounts[idx].homeUrl = hu }
        }
        var args: [String: Any] = ["email": email, "site": site.rawValue]
        if let hu = homeUrl { args["homeUrl"] = hu }
        if let a = apps { args["apps"] = a }
        Backend.shared.call("set_site", args) { [weak self] res in
            guard let self = self else { return }
            self.handle(res, okMsg: { _ in
                if let a = apps, site == .google {
                    let lbl = a.map { $0 == "antigravity" ? "AGY" : "Gemini" }.joined(separator: " / ")
                    return lbl.isEmpty ? "已清除细分标签" : "已更新细分标签：\(lbl)"
                }
                return "已将「\(email)」移至 \(site.displayName) 分组"
            })
            if case .success(let obj) = res, obj["ok"] as? Bool == true {
                completion?(true)
            } else {
                completion?(false)
            }
        }
    }

    func duplicateAccount(sourceEmail: String, newEmail: String, name: String,
                          site: AccountSite, apps: [String], homeUrl: String,
                          completion: ((Bool, String?) -> Void)? = nil) {
        let trimmedEmail = newEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty else {
            completion?(false, "新账号标识不能为空")
            return
        }
        guard !accounts.contains(where: { $0.email.caseInsensitiveCompare(trimmedEmail) == .orderedSame }) else {
            completion?(false, "账号标识已存在：\(trimmedEmail)")
            return
        }
        guard !busy else {
            completion?(false, "当前正在执行其他操作，请稍候")
            return
        }
        busy = true
        status = "正在复制账号: \(trimmedEmail)..."
        flushLiveCookies(email: sourceEmail) { [weak self] in
            guard let self = self else { return }
            var args: [String: Any] = [
                "email": sourceEmail,
                "newEmail": trimmedEmail,
                "name": name.trimmingCharacters(in: .whitespacesAndNewlines),
                "site": site.rawValue,
                "homeUrl": homeUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            ]
            if site == .google { args["apps"] = apps }
            Backend.shared.call("duplicate", args) { [weak self] res in
                guard let self = self else { return }
                self.busy = false
                switch res {
                case .success(let obj):
                    if obj["ok"] as? Bool == true {
                        if let list = obj["accounts"] as? [[String: Any]] {
                            self.applyAccounts(list)
                        }
                        self.selected = trimmedEmail
                        self.cookieRevision += 1
                        self.status = "已复制并创建新账号：\(trimmedEmail)"
                        completion?(true, nil)
                    } else {
                        let msg = obj["error"] as? String ?? "复制失败"
                        self.status = "复制失败: \(msg)"
                        completion?(false, msg)
                    }
                case .failure(let e):
                    self.status = "复制失败: \(e.localizedDescription)"
                    completion?(false, e.localizedDescription)
                }
            }
        }
    }

    func toggleGoogleApp(email: String, app: String) {
        guard let acc = accounts.first(where: { $0.email == email }) else { return }
        var next = acc.googleApps
        if let idx = next.firstIndex(of: app) {
            next.remove(at: idx)
        } else {
            next.append(app)
        }
        setSite(email: email, site: .google, apps: next)
    }

    func openAccountURL(email: String, urlString: String, label: String) {
        selected = email
        if let s = BrowserPool.shared.session(for: email) {
            activeSessionKey = email
            if s.navigate(urlString) {
                status = "已切换到 \(label)"
            }
        } else {
            openInternal(initialURL: urlString)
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

    func saveCookieDomains(_ rawText: String, completion: ((Bool, [String]?, String?) -> Void)? = nil) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completion?(false, nil, "请至少填写一个域名，或填 * 表示全部域名")
            return
        }
        Backend.shared.call("set_cookie_domains", ["domains": trimmed]) { [weak self] res in
            guard let self = self else { return }
            switch res {
            case .success(let obj):
                if obj["ok"] as? Bool == true {
                    let ds = (obj["domains"] as? [String]) ?? self.cookieDomains
                    self.cookieDomains = ds
                    let label = ds == ["*"] ? "全部域名 (*)" : ds.joined(separator: ", ")
                    self.status = "已保存 Cookie 域名：\(label)"
                    completion?(true, ds, nil)
                } else {
                    let err = obj["error"] as? String ?? "保存失败"
                    self.status = "保存域名失败: \(err)"
                    completion?(false, nil, err)
                }
            case .failure(let e):
                self.status = "调用失败: \(e.localizedDescription)"
                completion?(false, nil, e.localizedDescription)
            }
        }
    }

    func exportSelectedProfilesCookies(domainsText: String, outputDir: String) {
        let ids = Array(selectedProfileIds)
        guard !ids.isEmpty, !busy else { return }
        busy = true
        status = "正在导出 \(ids.count) 个 ego profile 的 Cookie..."
        Backend.shared.call("export_profiles", [
            "profileIds": ids,
            "domains": domainsText,
            "outputDir": outputDir
        ]) { [weak self] res in
            guard let self = self else { return }
            self.busy = false
            switch res {
            case .success(let obj):
                if obj["ok"] as? Bool == true {
                    if let ds = obj["domains"] as? [String], !ds.isEmpty {
                        self.cookieDomains = ds
                    }
                    let exported = obj["exported"] as? Int ?? 0
                    let total = obj["total"] as? Int ?? ids.count
                    let totalCookies = obj["totalCookies"] as? Int ?? 0
                    let dirName = ((obj["outputDir"] as? String) ?? outputDir as String)
                        .split(separator: "/").last.map(String.init) ?? outputDir
                    if exported == 0 {
                        let firstErr = (obj["results"] as? [[String: Any]])?
                            .first(where: { ($0["ok"] as? Bool) != true })?["error"] as? String ?? "无匹配域名 cookie"
                        self.status = "导出 0/\(total)（\(firstErr)）"
                    } else {
                        self.status = "已导出 \(exported)/\(total) 个 profile（共 \(totalCookies) 条 cookie）到 \(dirName)/"
                    }
                } else {
                    self.status = "导出失败: " + (obj["error"] as? String ?? "未知错误")
                }
            case .failure(let e):
                self.status = "调用失败: \(e.localizedDescription)"
            }
        }
    }

    func syncSelectedProfiles(domainsText: String? = nil, target: EgoSyncTarget = .muse) {
        let ids = Array(selectedProfileIds)
        guard !ids.isEmpty, !busy else { return }
        busy = true
        status = "正在同步 \(ids.count) 个 ego profile（\(target.displayName)）..."
        var args: [String: Any] = ["profileIds": ids, "site": target.rawValue]
        if let dt = domainsText, !dt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args["domains"] = dt
        }
        Backend.shared.call("sync", args) { [weak self] res in
            guard let self = self else { return }
            if case .success(let obj) = res, let ds = obj["domains"] as? [String], !ds.isEmpty {
                self.cookieDomains = ds
            }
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

    func setCreatedBySelected(_ createdBy: String) {
        guard let email = selected, !busy else { return }
        let trimmed = createdBy.trimmingCharacters(in: .whitespacesAndNewlines)
        Backend.shared.call("set_created_by", ["email": email, "createdBy": trimmed]) { [weak self] res in
            self?.handle(res, okMsg: { _ in trimmed.isEmpty ? "已清除创建来源" : "已将创建来源设为「\(trimmed)」" })
        }
    }

    func setProxy(email: String, proxy: String, completion: ((Bool, String?) -> Void)? = nil) {
        let trimmed = proxy.trimmingCharacters(in: .whitespacesAndNewlines)
        Backend.shared.call("set_proxy", ["email": email, "proxy": trimmed]) { [weak self] res in
            guard let self = self else { return }
            switch res {
            case .success(let obj):
                if obj["ok"] as? Bool == true {
                    if let arr = obj["accounts"] as? [[String: Any]] {
                        self.applyAccounts(arr)
                    }
                    completion?(true, nil)
                } else {
                    completion?(false, obj["error"] as? String ?? "保存代理失败")
                }
            case .failure(let e):
                completion?(false, e.localizedDescription)
            }
        }
    }

    func backfillCreatedBy(deviceName: String, completion: ((Bool, String) -> Void)? = nil) {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        Backend.shared.call("backfill_created_by", ["deviceName": trimmed]) { [weak self] res in
            guard let self = self else { return }
            switch res {
            case .failure(let e):
                let msg = "批量标记失败: \(e.localizedDescription)"
                self.status = msg
                completion?(false, msg)
            case .success(let obj):
                if obj["ok"] as? Bool == true {
                    let count = obj["count"] as? Int ?? 0
                    let dev = obj["deviceName"] as? String ?? trimmed
                    if let arr = obj["accounts"] as? [[String: Any]] {
                        self.applyAccounts(arr)
                    }
                    let msg = count > 0
                        ? "已将 \(count) 个无来源老账号标记为「\(dev)」"
                        : "所有账号都已有创建来源"
                    self.status = msg
                    completion?(true, msg)
                } else {
                    let msg = obj["error"] as? String ?? "批量标记失败"
                    self.status = msg
                    completion?(false, msg)
                }
            }
        }
    }

    func promoteBlank(oldEmail: String, newEmail: String, customName: String,
                      site: AccountSite = .muse, homeUrl: String = "", apps: [String] = [],
                      completion: ((Bool, String?) -> Void)? = nil) {
        let trimmedEmail = newEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHome = homeUrl.trimmingCharacters(in: .whitespacesAndNewlines)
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
                "name": trimmedName,
                "site": site.rawValue,
                "homeUrl": trimmedHome,
                "apps": apps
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

private struct CompactActionButtonStyle: ButtonStyle {
    var primary: Bool = false
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fg: Color = {
            if primary {
                return isEnabled ? Color(red: 0.00, green: 0.42, blue: 0.88) : .secondary.opacity(0.50)
            }
            return isEnabled ? .primary.opacity(0.82) : .secondary.opacity(0.42)
        }()
        let bg: Color = {
            if primary {
                if !isEnabled { return Color.blue.opacity(0.04) }
                if configuration.isPressed { return Color.blue.opacity(0.18) }
                return hovered ? Color.blue.opacity(0.14) : Color.blue.opacity(0.09)
            }
            if !isEnabled { return Color.gray.opacity(0.04) }
            if configuration.isPressed { return Color.gray.opacity(0.14) }
            return hovered ? Color.gray.opacity(0.08) : Color.white.opacity(0.75)
        }()
        let strokeColor: Color = primary
            ? Color.blue.opacity(isEnabled ? (hovered ? 0.30 : 0.18) : 0.08)
            : Color.gray.opacity(isEnabled ? (hovered ? 0.28 : 0.16) : 0.10)

        return configuration.label
            .foregroundColor(fg)
            .background(RoundedRectangle(cornerRadius: 6).fill(bg))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(strokeColor, lineWidth: 0.7))
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .onHover { hovered = $0 }
    }
}

// MARK: - 账号卡片
struct AccountCard: View {
    let acc: Account
    let selected: Bool
    let isOpen: Bool
    let quota: QuotaInfo?
    let expiryDate: Date?
    let onSelect: () -> Void
    let onOpen: () -> Void
    @State private var lastTap: Date = .distantPast

    private var expiryBadge: (text: String, color: Color)? {
        guard acc.type == "cookie", let exp = expiryDate else { return nil }
        let secs = exp.timeIntervalSinceNow
        if secs <= 0 {
            return ("已过期", Color(red: 0.85, green: 0.22, blue: 0.18))
        }
        if secs <= 3 * 86400 {
            let hours = Int(secs / 3600)
            let label = hours < 24 ? "\(max(1, hours))h过期" : "\(Int(ceil(secs / 86400)))天过期"
            return (label, Color(red: 0.85, green: 0.50, blue: 0.08))
        }
        return nil
    }

    private var usedFraction: CGFloat? {
        guard acc.supportsQuota, let p = quota?.percent else { return nil }
        return CGFloat(min(max(1.0 - Double(p) / 100.0, 0.0), 1.0))
    }

    private var progressFillColor: Color {
        guard let p = quota?.percent else { return .clear }
        if p <= 10 { return Color(red: 0.88, green: 0.25, blue: 0.20) }
        if p <= 30 { return Color(red: 0.90, green: 0.55, blue: 0.10) }
        return Color(red: 0.00, green: 0.48, blue: 0.96)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 10)
                .fill(selected ? Color.blue.opacity(0.05) : Color.white.opacity(0.82))
                .overlay(
                    GeometryReader { geo in
                        if let frac = usedFraction, frac > 0 {
                            let barW = geo.size.width * frac
                            ZStack(alignment: .bottomLeading) {
                                Rectangle()
                                    .fill(progressFillColor.opacity(selected ? 0.13 : 0.08))
                                    .frame(width: barW, height: geo.size.height)
                                Rectangle()
                                    .fill(progressFillColor.opacity(0.32))
                                    .frame(width: barW, height: 1.5)
                            }
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                )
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
                    HStack(spacing: 4) {
                        Text(isOpen ? "已开" : "未开")
                            .font(.system(size: 9.5))
                            .foregroundColor(isOpen ? .blue.opacity(0.8) : .secondary)
                            .fixedSize()
                        if acc.type != "blank" {
                            if acc.siteEnum == .muse {
                                cardBadge("Muse", color: AccountSite.muse.badgeColor)
                            } else if acc.siteEnum == .google {
                                if acc.googleApps.isEmpty {
                                    cardBadge("Google", color: AccountSite.google.badgeColor)
                                } else {
                                    if acc.googleApps.contains("gemini") {
                                        cardBadge("Gemini", color: Color(red: 0.43, green: 0.28, blue: 0.85))
                                    }
                                    if acc.googleApps.contains("antigravity") {
                                        cardBadge("AGY", color: Color(red: 0.06, green: 0.56, blue: 0.50))
                                    }
                                }
                            } else {
                                cardBadge(acc.mailBadgeLabel, color: AccountSite.mail.badgeColor)
                            }
                        }
                        if let eb = expiryBadge {
                            cardBadge(eb.text, color: eb.color)
                        }
                        if acc.supportsQuota, let reset = quota?.weeklyResetLabel, !reset.isEmpty {
                            Text(reset)
                                .font(.system(size: 8.5))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                                .help("额度刷新日期：\(reset)")
                        }
                        if acc.supportsQuota, let countdown = quota?.weeklyResetCountdownLabel, !countdown.isEmpty {
                            Text(countdown)
                                .font(.system(size: 8.5))
                                .foregroundColor(countdown == "今天" || countdown == "待刷新"
                                    ? Color(red: 0.00, green: 0.42, blue: 0.88)
                                    : .secondary)
                                .lineLimit(1)
                                .fixedSize()
                                .help(countdown == "今天" ? "预计今日刷新额度"
                                      : (countdown == "待刷新" ? "刷新日期已过，建议刷额度" : "距额度刷新：\(countdown)"))
                        }
                        if acc.type != "blank", !acc.createdBy.isEmpty {
                            Spacer(minLength: 2)
                            HStack(spacing: 2) {
                                Image(systemName: "desktopcomputer")
                                    .font(.system(size: 7.5))
                                    .foregroundColor(.secondary.opacity(0.75))
                                Text(acc.createdBy)
                                    .font(.system(size: 8.5))
                                    .foregroundColor(.secondary.opacity(0.85))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .help("创建来源：\(acc.createdBy)")
                        }
                    }
                    if acc.supportsQuota, let q = quota, !q.listDisplayText.isEmpty {
                        let tipParts = [q.zhText, q.detail, q.extra].filter { !$0.isEmpty }
                        Text(q.listDisplayText)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(quotaColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(tipParts.joined(separator: " · "))
                    }
                }
                Spacer(minLength: 2)
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .padding(.vertical, 6)
        }
        .frame(minHeight: 46)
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

    private func cardBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundColor(color)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1)
            .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 3.5))
            .fixedSize()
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

final class TitlebarTopBarState: ObservableObject {
    @Published var isWebFullscreen = false
    @Published var isSystemFullscreen = false
    @Published var leftPanelVisible: Bool = {
        UserDefaults.standard.object(forKey: "ui.leftPanelVisible") as? Bool ?? true
    }() {
        didSet { UserDefaults.standard.set(leftPanelVisible, forKey: "ui.leftPanelVisible") }
    }
    @Published var sidebarVisible = true
    @Published var requestShowWebDavSync = false
}

private struct TitlebarTopBarView: View {
    @ObservedObject var vm: VM
    @ObservedObject var updater: MacUpdater
    @ObservedObject var barState: TitlebarTopBarState

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { barState.leftPanelVisible.toggle() }
                } label: {
                    Image(systemName: "sidebar.left")
                        .softIconButton()
                        .foregroundColor(barState.leftPanelVisible
                            ? Color(red: 0.00, green: 0.51, blue: 0.98) : .secondary)
                }
                .buttonStyle(.plain)
                .help("显示/隐藏左侧账号栏")

                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 17, height: 17)
                    .cornerRadius(4)
                Text("上号器 v\(appVersionLabel)")
                    .font(.system(size: 12, weight: .semibold))
                Text("\(vm.accounts.count) 账号 · \(vm.activeCount) 已开")
                    .font(.system(size: 9.5))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.blue.opacity(0.06), in: Capsule())
            }
            Spacer()
            if vm.busy { ProgressView().scaleEffect(0.45).frame(width: 14, height: 14) }
            Text(vm.status)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .frame(maxWidth: 280, alignment: .trailing)
            Button {
                updater.openDialog()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: updater.availableUpdate != nil ? "arrow.down.circle.fill" : "arrow.down.circle")
                    Text(updater.availableUpdate.map { "更新 v\($0.version)" } ?? "更新")
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(updater.availableUpdate != nil
                    ? Color(red: 0.82, green: 0.22, blue: 0.18)
                    : Color(red: 0.00, green: 0.42, blue: 0.88))
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                    (updater.availableUpdate != nil ? Color.red.opacity(0.09) : Color.blue.opacity(0.08)),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .help("检查 GitHub 新版本并一键更新")
            Button {
                barState.requestShowWebDavSync = true
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.triangle.2.circlepath.icloud")
                    Text("同步")
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(Color(red: 0.00, green: 0.42, blue: 0.88))
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Color.blue.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("WebDAV 加密同步（Mac ↔ Android）")
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { barState.sidebarVisible.toggle() }
            } label: {
                Image(systemName: "sidebar.right")
                    .softIconButton()
                    .foregroundColor(barState.sidebarVisible
                        ? Color(red: 0.00, green: 0.51, blue: 0.98) : .secondary)
            }
            .buttonStyle(.plain)
            .help("显示/隐藏右侧账号信息栏")
        }
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .background(Color.clear)
    }
}

struct ContentView: View {
    @StateObject private var vm = VM()
    @StateObject private var pool = BrowserPool.shared
    @StateObject private var barState = TitlebarTopBarState()
    @ObservedObject private var shortcutState = BuiltInShortcutState.shared
    @State private var showImporter = false
    @State private var showProfilePicker = false
    @State private var showWebDavSync = false
    @State private var titlebarHost: NSView?
    @State private var titlebarBg: NSView?
    @State private var titleBarCenterY: CGFloat = 16.0
    @State private var trafficLightLeading: CGFloat = 78.0
    @AppStorage("ui.leftPanelWidth") private var leftPanelWidthStored: Double = 272
    @AppStorage("ui.sidebarPanelWidth") private var sidebarPanelWidthStored: Double = 224
    @State private var leftPanelDragStart: CGFloat?
    @State private var sidebarPanelDragStart: CGFloat?
    @State private var hadSessions = false

    private var leftPanelVisible: Bool {
        get { barState.leftPanelVisible }
        nonmutating set { barState.leftPanelVisible = newValue }
    }
    private var sidebarVisible: Bool {
        get { barState.sidebarVisible }
        nonmutating set { barState.sidebarVisible = newValue }
    }
    private var isSystemFullscreen: Bool {
        get { barState.isSystemFullscreen }
        nonmutating set { barState.isSystemFullscreen = newValue }
    }

    private var clampedLeftPanelWidth: CGFloat {
        CGFloat(min(max(leftPanelWidthStored, 220), 420))
    }

    private var clampedSidebarPanelWidth: CGFloat {
        CGFloat(min(max(sidebarPanelWidthStored, 190), 360))
    }
    @State private var nameDraft = ""
    @State private var createdByDraft = ""
    @State private var homeUrlDraft = ""
    @State private var proxyDraft = ""
    @State private var savedProxyRaw = ""
    @State private var proxyError: String?
    @State private var localProxyCandidates: [LocalProxyCandidate] = []
    @State private var isScanningProxies = false
    @ObservedObject private var sidecar = MihomoSidecarManager.shared
    @State private var deleteTarget: Account?
    @State private var resetTarget: Account?
    @State private var promoteTarget: Account?
    @State private var changeEmailTarget: Account?
    @State private var duplicateTarget: Account?
    @State private var manualQuotaTarget: Account?
    @State private var showCookieManager = false
    @StateObject private var updater = MacUpdater.shared
    private static let uiGroupKey = "ui.groupFilter"
    private static let uiGoogleSubKey = "ui.googleSubFilter"
    private static let uiSourceKey = "ui.sourceFilter"

    @State private var searchText = ""
    @AppStorage("ui.sortMode") private var sortModeRaw: String = AccountSortMode.manual.rawValue
    @State private var alertFilter: AccountAlertFilter = .none
    @State private var groupFilter: AccountGroupFilter = {
        let raw = UserDefaults.standard.string(forKey: "ui.groupFilter") ?? ""
        return AccountGroupFilter(rawValue: raw) ?? .all
    }()
    @State private var googleSubFilter: GoogleSubFilter = {
        let raw = UserDefaults.standard.string(forKey: "ui.googleSubFilter") ?? ""
        return GoogleSubFilter(rawValue: raw) ?? .all
    }()
    @State private var sourceFilter: String? = {
        let raw = (UserDefaults.standard.string(forKey: "ui.sourceFilter") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }()

    private var sourceFilterOptions: [SourceFilterOption] {
        var counts: [String: Int] = [:]
        var noneCount = 0
        for acc in vm.accounts {
            guard acc.type != "blank" else { continue }
            let cb = acc.createdBy.trimmingCharacters(in: .whitespacesAndNewlines)
            if cb.isEmpty {
                noneCount += 1
            } else {
                counts[cb, default: 0] += 1
            }
        }
        var out = counts.keys
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { SourceFilterOption(key: $0, label: $0, count: counts[$0] ?? 0) }
        if noneCount > 0 {
            out.append(SourceFilterOption(key: sourceNoneKey, label: "无来源", count: noneCount))
        }
        return out
    }

    private var effectiveSourceFilter: String? {
        guard let cur = sourceFilter else { return nil }
        return sourceFilterOptions.contains(where: { $0.key == cur }) ? cur : nil
    }

    private var currentSourceLabel: String {
        guard let cur = effectiveSourceFilter else { return "全部来源" }
        return sourceFilterOptions.first(where: { $0.key == cur })?.label ?? cur
    }

    private var sortMode: AccountSortMode {
        AccountSortMode(rawValue: sortModeRaw) ?? .manual
    }

    private var filteredAndSortedAccounts: [Account] {
        let now = Date()
        let filtered = vm.accounts.filter { acc in
            let cb = acc.createdBy.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchSource: Bool = {
                guard let sf = effectiveSourceFilter else { return true }
                if acc.type == "blank" { return false }
                return sf == sourceNoneKey ? cb.isEmpty : (cb == sf)
            }()
            let matchAlert: Bool = {
                switch alertFilter {
                case .none:
                    return true
                case .expiringSoon:
                    guard acc.type == "cookie", let exp = vm.expiryDates[acc.email] else { return false }
                    return exp.timeIntervalSince(now) <= 3 * 86400
                case .lowQuota:
                    guard acc.supportsQuota, let p = vm.quotas[acc.email]?.percent else { return false }
                    return p <= 20
                }
            }()
            return groupFilter.matches(acc)
                && (groupFilter != .google || googleSubFilter.matches(acc))
                && matchSource
                && matchAlert
                && (searchText.isEmpty
                    || acc.name.localizedCaseInsensitiveContains(searchText)
                    || acc.email.localizedCaseInsensitiveContains(searchText))
        }
        switch sortMode {
        case .manual:
            return filtered
        case .quotaHigh:
            return filtered.sorted { a, b in
                let pa = vm.quotas[a.email]?.percent ?? -1
                let pb = vm.quotas[b.email]?.percent ?? -1
                if pa != pb { return pa > pb }
                return a.email.localizedCaseInsensitiveCompare(b.email) == .orderedAscending
            }
        case .expirySoon:
            return filtered.sorted { a, b in
                let da = a.supportsQuota ? (vm.quotas[a.email]?.weeklyResetDaysRemaining ?? Int.max) : Int.max
                let db = b.supportsQuota ? (vm.quotas[b.email]?.weeklyResetDaysRemaining ?? Int.max) : Int.max
                if da != db { return da < db }
                return a.email.localizedCaseInsensitiveCompare(b.email) == .orderedAscending
            }
        case .recentUsed:
            return filtered.sorted { a, b in
                if a.lastUsed != b.lastUsed { return a.lastUsed > b.lastUsed }
                return a.email.localizedCaseInsensitiveCompare(b.email) == .orderedAscending
            }
        }
    }

    var body: some View {
        let webExpanded = shortcutState.isWebFullscreen && vm.activeSessionKey != nil && pool.session(for: vm.activeSessionKey) != nil
        HStack(spacing: 0) {
            if !webExpanded && leftPanelVisible {
                leftPanel
                    .frame(width: clampedLeftPanelWidth)
                    .frame(maxHeight: .infinity)
                    .clipped()
                PanelResizeHandle(
                    helpText: "拖动调整左侧账号栏宽度（继续左拖收起，双击恢复默认）",
                    onDragChanged: { delta in
                        guard leftPanelVisible else { return }
                        if leftPanelDragStart == nil {
                            leftPanelDragStart = clampedLeftPanelWidth
                        }
                        let base = leftPanelDragStart ?? clampedLeftPanelWidth
                        let raw = base + delta
                        if raw < 145 {
                            leftPanelDragStart = nil
                            withAnimation(.easeInOut(duration: 0.15)) {
                                leftPanelVisible = false
                            }
                            vm.status = "已收起左侧账号栏，点左上角图标可重新展开"
                            return
                        }
                        leftPanelWidthStored = Double(min(max(raw, 220), 420))
                    },
                    onDragEnded: { leftPanelDragStart = nil },
                    onDoubleClick: { leftPanelWidthStored = 272 }
                )
                .zIndex(2)
            }
            centerPanel(isWebFullscreen: webExpanded)
                .frame(minWidth: webExpanded ? nil : 360, maxWidth: .infinity, maxHeight: .infinity)
            if !webExpanded && sidebarVisible {
                PanelResizeHandle(
                    helpText: "拖动调整右侧账号信息栏宽度（继续右拖收起，双击恢复默认）",
                    onDragChanged: { delta in
                        guard sidebarVisible else { return }
                        if sidebarPanelDragStart == nil {
                            sidebarPanelDragStart = clampedSidebarPanelWidth
                        }
                        let base = sidebarPanelDragStart ?? clampedSidebarPanelWidth
                        let raw = base - delta
                        if raw < 125 {
                            sidebarPanelDragStart = nil
                            withAnimation(.easeInOut(duration: 0.15)) {
                                sidebarVisible = false
                            }
                            vm.status = "已收起右侧信息栏，点右上角图标可重新展开"
                            return
                        }
                        sidebarPanelWidthStored = Double(min(max(raw, 190), 360))
                    },
                    onDragEnded: { sidebarPanelDragStart = nil },
                    onDoubleClick: { sidebarPanelWidthStored = 224 }
                )
                .zIndex(2)
                sidebarPanel
                    .frame(width: clampedSidebarPanelWidth)
                    .frame(maxHeight: .infinity)
            }
        }
        .padding(0)
        .frame(minWidth: 1040, minHeight: 680)
        .background(Color(NSColor.windowBackgroundColor))
        .onChange(of: barState.requestShowWebDavSync) { req in
            if req {
                showWebDavSync = true
                barState.requestShowWebDavSync = false
            }
        }
        .onChange(of: webExpanded) { exp in
            barState.isWebFullscreen = exp
            titlebarHost?.isHidden = exp
            titlebarBg?.isHidden = exp
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            if let win = note.object as? NSWindow, PopupWindowController.controller(for: win) == nil {
                isSystemFullscreen = true
                layoutTitlebarTopBar(in: win)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            if let win = note.object as? NSWindow, PopupWindowController.controller(for: win) == nil {
                isSystemFullscreen = false
                syncWindowButtonMetrics(win)
                layoutTitlebarTopBar(in: win)
            }
        }
        .onAppear {
            vm.loadInitial()
            updater.autoCheckOnce()
            shortcutState.onStatus = { [weak vm] msg in
                vm?.status = msg
            }
            shortcutState.onNewBlankPage = { [weak vm] in
                vm?.openBlank()
            }
            shortcutState.onRefreshAllQuotas = { [weak vm] in
                vm?.refreshQuotas()
            }
            shortcutState.onImportTxt = {
                showImporter = true
            }
            if let email = vm.selectedAccount?.email {
                let p = AccountProxyStore.proxyString(for: email)
                proxyDraft = p
                savedProxyRaw = p
            }
            if sidecar.mode == .sidecar {
                sidecar.startIfEnabled { _, _ in
                    refreshLocalProxies()
                }
            }
            refreshLocalProxies()
            shortcutState.syncActiveSession(vm.activeSessionKey)
            shortcutState.startEscMonitor()
            if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--export-to=") }) {
                vm.autoExportPath = String(arg.dropFirst("--export-to=".count))
            }
            DispatchQueue.main.async {
                if let w = NSApp.windows.first(where: { $0.canBecomeMain && PopupWindowController.controller(for: $0) == nil }) ?? NSApp.windows.first {
                    w.titleVisibility = .hidden
                    w.titlebarAppearsTransparent = true
                    w.setContentSize(NSSize(width: 1200, height: 740))
                    w.center()
                    isSystemFullscreen = w.styleMask.contains(.fullScreen)
                    syncWindowButtonMetrics(w)
                    installTitlebarTopBarIfNeeded(in: w)
                }
            }
        }
        .onDisappear {
            shortcutState.stopEscMonitor()
            shortcutState.onNewBlankPage = nil
            shortcutState.onRefreshAllQuotas = nil
            shortcutState.onImportTxt = nil
        }
        .onReceive(pool.$sessions) { sessions in
            let has = !sessions.isEmpty
            if has != hadSessions {
                hadSessions = has
                withAnimation { sidebarVisible = !has }
            }
            DispatchQueue.main.async {
                shortcutState.syncActiveSession(vm.activeSessionKey)
            }
        }
        .onChange(of: vm.activeSessionKey) { _ in
            DispatchQueue.main.async {
                shortcutState.syncActiveSession(vm.activeSessionKey)
            }
        }
        .onChange(of: vm.selected) { _ in
            nameDraft = vm.selectedAccount?.name ?? ""
            createdByDraft = vm.selectedAccount?.createdBy ?? ""
            homeUrlDraft = vm.selectedAccount?.homeUrl ?? ""
            let p = vm.selectedAccount.map { AccountProxyStore.proxyString(for: $0.email) } ?? ""
            proxyDraft = p
            savedProxyRaw = p
            proxyError = nil
        }
        .onChange(of: vm.cookieRevision) { _ in
            vm.rebuildExpiryCache()
        }
        .onChange(of: vm.accounts) { _ in
            if let acc = vm.selectedAccount {
                if nameDraft != acc.name { nameDraft = acc.name }
                if createdByDraft != acc.createdBy { createdByDraft = acc.createdBy }
                if homeUrlDraft != acc.homeUrl { homeUrlDraft = acc.homeUrl }
                if savedProxyRaw != acc.proxy {
                    savedProxyRaw = acc.proxy
                    proxyDraft = acc.proxy
                }
            }
            if !vm.accounts.isEmpty, let cur = sourceFilter, !sourceFilterOptions.contains(where: { $0.key == cur }) {
                sourceFilter = nil
            }
        }
        .onChange(of: groupFilter) { next in
            UserDefaults.standard.set(next.rawValue, forKey: Self.uiGroupKey)
        }
        .onChange(of: googleSubFilter) { next in
            UserDefaults.standard.set(next.rawValue, forKey: Self.uiGoogleSubKey)
        }
        .onChange(of: sourceFilter) { next in
            if let next = next, !next.isEmpty {
                UserDefaults.standard.set(next, forKey: Self.uiSourceKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.uiSourceKey)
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
        .sheet(isPresented: $showWebDavSync) {
            WebDavSyncSheet(vm: vm)
        }
        .sheet(isPresented: $updater.showSheet) {
            MacUpdateSheet(updater: updater)
        }
        .sheet(item: $promoteTarget) { acc in
            PromoteBlankView(vm: vm, account: acc)
        }
        .sheet(item: $changeEmailTarget) { acc in
            ChangeEmailView(vm: vm, account: acc)
        }
        .sheet(item: $duplicateTarget) { acc in
            DuplicateAccountView(vm: vm, source: acc)
        }
        .sheet(item: $manualQuotaTarget) { acc in
            ManualQuotaSheet(vm: vm, account: acc, existing: vm.quotas[acc.email])
        }
        .sheet(isPresented: $showCookieManager) {
            if let key = vm.activeSessionKey, let s = pool.session(for: key) {
                let label = s.isBlank ? "空白隔离页" : (vm.accounts.first(where: { $0.email == key })?.name.isEmpty == false ? vm.accounts.first(where: { $0.email == key })!.name : key)
                CookieManagerView(vm: vm, session: s, title: label)
            }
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
            if let t = resetTarget, t.siteEnum != .muse {
                Text("将清空「\(t.name.isEmpty ? t.email : t.name)」的会话 Cookie、缓存与本地存储，然后从原始 Cookie 文件重新注入并打开 \(t.siteEnum.displayName)。")
            } else {
                Text("将清空「\(resetTarget?.name.isEmpty == false ? resetTarget!.name : (resetTarget?.email ?? ""))」的会话 Cookie 与缓存，保留设备 ID（hatch:debug:device-id 及设备凭证 Cookie），然后从原始 Cookie 文件重新注入并打开 muse.ai。")
            }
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
                Text("账号").font(.system(size: 12, weight: .semibold)).fixedSize()
                Text("\(vm.accounts.count)")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.blue.opacity(0.06), in: Capsule())
                    .fixedSize()
                Spacer(minLength: 4)
                if !sourceFilterOptions.isEmpty || effectiveSourceFilter != nil {
                    Menu {
                        Button {
                            sourceFilter = nil
                        } label: {
                            HStack {
                                Text("全部来源 (\(vm.accounts.filter { $0.type != "blank" }.count))")
                                if effectiveSourceFilter == nil { Image(systemName: "checkmark") }
                            }
                        }
                        Divider()
                        ForEach(sourceFilterOptions) { opt in
                            Button {
                                sourceFilter = opt.key
                            } label: {
                                HStack {
                                    Text("\(opt.label) (\(opt.count))")
                                    if effectiveSourceFilter == opt.key { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 8.5))
                            Text(currentSourceLabel)
                                .font(.system(size: 9.5, weight: effectiveSourceFilter == nil ? .regular : .semibold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 7.5, weight: .semibold))
                        }
                        .foregroundColor(effectiveSourceFilter == nil ? .secondary : Color(red: 0.00, green: 0.42, blue: 0.88))
                        .padding(.horizontal, 7)
                        .frame(height: 21)
                        .background(
                            Capsule()
                                .fill(effectiveSourceFilter == nil ? Color.gray.opacity(0.07) : Color.blue.opacity(0.11))
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(maxWidth: 132, alignment: .trailing)
                    .help("按创建来源筛选：\(currentSourceLabel)")
                }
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

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField("搜索账号", text: $searchText)
                    .softField()
                Menu {
                    Button {
                        vm.refreshQuotas()
                    } label: {
                        Label("刷新全部额度", systemImage: "chart.bar")
                    }
                    Divider()
                    Section("排序方式") {
                        ForEach(AccountSortMode.allCases) { mode in
                            Button {
                                sortModeRaw = mode.rawValue
                            } label: {
                                HStack {
                                    Text(mode.label)
                                    if sortMode == mode { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }
                    Divider()
                    Section("状态筛选") {
                        ForEach(AccountAlertFilter.allCases) { af in
                            Button {
                                alertFilter = af
                            } label: {
                                HStack {
                                    Text(af.label)
                                    if alertFilter == af { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: (sortMode != .manual || alertFilter != .none)
                        ? "line.3.horizontal.decrease.circle.fill"
                        : "arrow.up.arrow.down")
                        .font(.system(size: 11.5))
                        .foregroundColor((sortMode != .manual || alertFilter != .none)
                            ? Color(red: 0.00, green: 0.42, blue: 0.88)
                            : .secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("排序、状态筛选与刷新全部额度")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)

            HStack(spacing: 4) {
                ForEach(AccountGroupFilter.allCases) { f in
                    let count = vm.accounts.filter { f.matches($0) }.count
                    let active = groupFilter == f
                    Button {
                        groupFilter = f
                        if f != .google { googleSubFilter = .all }
                    } label: {
                        Text(f == .all ? "全部" : "\(f.rawValue) \(count)")
                            .font(.system(size: 9.5, weight: active ? .semibold : .regular))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.horizontal, 2)
                            .frame(maxWidth: .infinity)
                            .frame(height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(active ? Color.blue.opacity(0.12) : Color.gray.opacity(0.05))
                            )
                            .foregroundColor(active ? Color(red: 0.00, green: 0.42, blue: 0.88) : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, groupFilter == .google ? 4 : 7)

            if groupFilter == .google {
                let googleAccs = vm.accounts.filter { AccountGroupFilter.google.matches($0) }
                HStack(spacing: 4) {
                    ForEach(GoogleSubFilter.allCases) { sf in
                        let cnt = googleAccs.filter { sf.matches($0) }.count
                        let active = googleSubFilter == sf
                        let tint: Color = {
                            switch sf {
                            case .gemini: return Color(red: 0.43, green: 0.28, blue: 0.85)
                            case .antigravity: return Color(red: 0.06, green: 0.56, blue: 0.50)
                            default: return Color(red: 0.00, green: 0.42, blue: 0.88)
                            }
                        }()
                        Button {
                            googleSubFilter = sf
                        } label: {
                            Text(sf == .all ? "全部" : "\(sf.rawValue) \(cnt)")
                                .font(.system(size: 9, weight: active ? .semibold : .regular))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .padding(.horizontal, 2)
                                .frame(maxWidth: .infinity)
                                .frame(height: 20)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(active ? tint.opacity(0.13) : Color.gray.opacity(0.04))
                                )
                                .foregroundColor(active ? tint : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 7)
            }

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
                Spacer(minLength: 4)
                Text("存活 \(vm.activeCount)")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            if sortMode != .manual || alertFilter != .none {
                HStack(spacing: 4) {
                    if sortMode != .manual {
                        Button {
                            sortModeRaw = AccountSortMode.manual.rawValue
                        } label: {
                            HStack(spacing: 2) {
                                Text(sortMode.label)
                                Image(systemName: "xmark").font(.system(size: 7.5, weight: .bold))
                            }
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(Color(red: 0.00, green: 0.42, blue: 0.88))
                            .padding(.horizontal, 6)
                            .frame(height: 18)
                            .background(Color.blue.opacity(0.09), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    if alertFilter != .none {
                        Button {
                            alertFilter = .none
                        } label: {
                            HStack(spacing: 2) {
                                Text(alertFilter.label)
                                Image(systemName: "xmark").font(.system(size: 7.5, weight: .bold))
                            }
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(Color(red: 0.85, green: 0.50, blue: 0.08))
                            .padding(.horizontal, 6)
                            .frame(height: 18)
                            .background(Color.orange.opacity(0.11), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }

            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(filteredAndSortedAccounts) { acc in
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
                            expiryDate: vm.expiryDates[acc.email],
                            onSelect: selectAccount,
                            onOpen: {
                                vm.selected = acc.email
                                vm.openInternal()
                            }
                        )
                        .onDrag { NSItemProvider(object: acc.email as NSString) }
                        .onDrop(of: [.utf8PlainText], delegate: AccountDropDelegate(targetEmail: acc.email) { dragged in
                            if sortMode == .manual {
                                vm.moveAccount(draggedEmail: dragged, before: acc.email)
                            } else {
                                vm.status = "当前非手动排序，已忽略拖拽调整顺序"
                            }
                        })
                        .contextMenu {
                            Button(acc.type == "blank" ? "打开空白隔离页" : "打开内置页") {
                                selectAccount()
                                vm.openInternal()
                            }
                            if pool.session(for: acc.email) != nil {
                                Button("释放实例") {
                                    vm.releaseSession(email: acc.email)
                                    vm.status = "已释放 \(acc.name.isEmpty ? acc.email : acc.name)"
                                }
                            }
                            if acc.type == "cookie" || acc.type == "profile" {
                                Button("当前 Cookie 注入 ego") {
                                    selectAccount()
                                    vm.openInEgo(email: acc.email)
                                }
                            }
                            if acc.type == "cookie" && acc.siteEnum == .google {
                                Divider()
                                Button("打开 Gemini") {
                                    vm.openAccountURL(email: acc.email, urlString: "https://gemini.google.com/app", label: "Gemini")
                                }
                                Button("打开 Antigravity") {
                                    vm.openAccountURL(email: acc.email, urlString: "https://antigravity.google.com/", label: "Antigravity")
                                }
                                Button("打开 Gmail") {
                                    vm.openAccountURL(email: acc.email, urlString: "https://mail.google.com/", label: "Gmail")
                                }
                            } else if acc.type == "cookie" && acc.siteEnum == .mail {
                                Divider()
                                Button("打开 163 邮箱") {
                                    vm.openAccountURL(email: acc.email, urlString: "https://mail.163.com/", label: "163 邮箱")
                                }
                                Button("打开 Gmail") {
                                    vm.openAccountURL(email: acc.email, urlString: "https://mail.google.com/", label: "Gmail")
                                }
                                Button("打开 Outlook") {
                                    vm.openAccountURL(email: acc.email, urlString: "https://outlook.live.com/mail/", label: "Outlook")
                                }
                            }
                            if acc.type == "cookie" {
                                Divider()
                                Button("清空重登") {
                                    selectAccount()
                                    resetTarget = acc
                                }
                                if acc.supportsQuota {
                                    Button("刷额度") {
                                        vm.refreshQuota(email: acc.email)
                                    }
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
                            if acc.type != "blank" {
                                Menu("分组（当前：\(acc.siteEnum.displayName)）") {
                                    ForEach(AccountSite.allCases) { s in
                                        Button {
                                            vm.setSite(email: acc.email, site: s)
                                        } label: {
                                            Text(acc.siteEnum == s ? "✓ \(s.displayName)" : s.displayName)
                                        }
                                    }
                                }
                                if acc.siteEnum == .google {
                                    Menu("细分标签（Gemini / AGY）") {
                                        Button(acc.googleApps.contains("gemini") ? "✓ Gemini" : "Gemini") {
                                            vm.toggleGoogleApp(email: acc.email, app: "gemini")
                                        }
                                        Button(acc.googleApps.contains("antigravity") ? "✓ AGY" : "AGY") {
                                            vm.toggleGoogleApp(email: acc.email, app: "antigravity")
                                        }
                                        Divider()
                                        Button("同时标记 Gemini + AGY") {
                                            vm.setSite(email: acc.email, site: .google, apps: ["gemini", "antigravity"])
                                        }
                                        Button("仅 Gemini") {
                                            vm.setSite(email: acc.email, site: .google, apps: ["gemini"])
                                        }
                                        Button("仅 AGY") {
                                            vm.setSite(email: acc.email, site: .google, apps: ["antigravity"])
                                        }
                                        Button("清空细分标签") {
                                            vm.setSite(email: acc.email, site: .google, apps: [])
                                        }
                                    }
                                }
                            }
                            Divider()
                            if acc.type != "blank" {
                                Button("复制邮箱") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(acc.email, forType: .string)
                                    vm.status = "已复制邮箱：\(acc.email)"
                                }
                            }
                            Button("修改备注名") {
                                selectAccount()
                                withAnimation { sidebarVisible = true }
                            }
                            if acc.type != "blank" {
                                Button("复制账号") {
                                    duplicateTarget = acc
                                }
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

            Rectangle()
                .fill(Color.black.opacity(0.06))
                .frame(height: 0.8)

            VStack(spacing: 5) {
                HStack(spacing: 4) {
                    TextField("cookie 路径", text: $vm.importText)
                        .softField()
                        .help("粘贴 cookie 文件路径（支持多行）")
                    Button {
                        vm.importTextLines()
                    } label: {
                        Text("导入")
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .frame(height: 26)
                    }
                    .buttonStyle(CompactActionButtonStyle())
                    .fixedSize()
                    .disabled(vm.busy)
                    .help("导入输入框中的 cookie 路径")
                    Button {
                        showImporter = true
                    } label: {
                        Text("导入 txt")
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .frame(height: 26)
                    }
                    .buttonStyle(CompactActionButtonStyle())
                    .fixedSize()
                    .disabled(vm.busy)
                    .help("选择 txt 文件批量导入账号")
                }
                HStack(spacing: 5) {
                    Button {
                        vm.openInternal()
                    } label: {
                        Text("打开内置页")
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .frame(height: 26)
                    }
                    .buttonStyle(CompactActionButtonStyle(primary: true))
                    .disabled(vm.selected == nil || vm.busy)
                    .help("在内置隔离页中打开当前选中账号")
                    Button {
                        vm.openInEgo()
                    } label: {
                        Text("注入 ego")
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .frame(height: 26)
                    }
                    .buttonStyle(CompactActionButtonStyle())
                    .disabled(!vm.canInjectEgo || vm.busy)
                    .help("将当前选中账号的 Cookie 注入 ego 浏览器")
                }
                HStack(spacing: 5) {
                    Button {
                        vm.openBlank()
                    } label: {
                        Text("空白页")
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                    }
                    .buttonStyle(CompactActionButtonStyle())
                    .help("新建空白隔离页")
                    Button {
                        vm.closeAll()
                    } label: {
                        Text("释放全部")
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                    }
                    .buttonStyle(CompactActionButtonStyle())
                    .disabled(vm.busy)
                    .help("释放全部已打开的隔离页实例")
                    Button {
                        vm.loadEgoProfiles()
                        showProfilePicker = true
                    } label: {
                        Text("同步/导出")
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                    }
                    .buttonStyle(CompactActionButtonStyle())
                    .disabled(vm.busy)
                    .help("从 ego 同步 / 导出 Cookie")
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
        .background(Color(red: 0.968, green: 0.973, blue: 0.988))
    }

    private func installTitlebarTopBarIfNeeded(in window: NSWindow) {
        guard titlebarHost == nil,
              let closeBtn = window.standardWindowButton(.closeButton),
              let titlebarView = closeBtn.superview else { return }

        let bg = NSView(frame: titlebarView.bounds)
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(red: 0.968, green: 0.973, blue: 0.988, alpha: 1.0).cgColor
        bg.autoresizingMask = [.width, .height]
        let sep = NSView(frame: NSRect(x: 0, y: 0, width: titlebarView.bounds.width, height: 0.8))
        sep.wantsLayer = true
        sep.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor
        sep.autoresizingMask = [.width, .maxYMargin]
        bg.addSubview(sep)
        titlebarView.addSubview(bg, positioned: .below, relativeTo: closeBtn)
        self.titlebarBg = bg

        let topView = TitlebarTopBarView(vm: vm, updater: updater, barState: barState)
        let host = NSHostingView(rootView: topView)
        host.autoresizingMask = [.width, .height]
        titlebarView.addSubview(host, positioned: .above, relativeTo: bg)
        self.titlebarHost = host

        layoutTitlebarTopBar(in: window)
    }

    private func layoutTitlebarTopBar(in window: NSWindow) {
        guard let closeBtn = window.standardWindowButton(.closeButton),
              let titlebarView = closeBtn.superview,
              let host = titlebarHost else { return }
        let leading: CGFloat = isSystemFullscreen ? 10 : trafficLightLeading
        let w = max(0, titlebarView.bounds.width - leading)
        host.frame = NSRect(x: leading, y: 0, width: w, height: titlebarView.bounds.height)
        titlebarBg?.frame = titlebarView.bounds
        let webExpanded = shortcutState.isWebFullscreen && vm.activeSessionKey != nil && pool.session(for: vm.activeSessionKey) != nil
        host.isHidden = webExpanded
        titlebarBg?.isHidden = webExpanded
    }

    private func syncWindowButtonMetrics(_ window: NSWindow) {
        if let closeBtn = window.standardWindowButton(.closeButton) {
            let f = closeBtn.convert(closeBtn.bounds, to: nil)
            let centerFromTop = window.frame.height - f.midY
            if centerFromTop >= 12 && centerFromTop <= 30 {
                titleBarCenterY = centerFromTop
            }
            if let zoomBtn = window.standardWindowButton(.zoomButton) {
                let zf = zoomBtn.convert(zoomBtn.bounds, to: nil)
                let leading = zf.maxX + f.minX
                if leading >= 60 && leading <= 110 {
                    trafficLightLeading = leading
                }
            }
        }
    }

    private func centerPanel(isWebFullscreen: Bool) -> some View {
        VStack(spacing: 0) {
            if let key = vm.activeSessionKey,
               let s = pool.session(for: key) {
                SessionToolbarView(
                    session: s,
                    title: key.hasPrefix("__blank_") ? "空白隔离页" : (vm.accounts.first(where: { $0.email == key })?.name.isEmpty == false ? vm.accounts.first(where: { $0.email == key })!.name : key),
                    activeKey: key,
                    accounts: vm.accounts,
                    openSessionKeys: Set(pool.sessions.keys),
                    quotas: vm.quotas,
                    sourceFilter: $sourceFilter,
                    sourceFilterOptions: sourceFilterOptions,
                    isWebFullscreen: isWebFullscreen,
                    isSystemFullscreen: isSystemFullscreen,
                    titleBarCenterY: titleBarCenterY,
                    trafficLightLeading: trafficLightLeading,
                    onSwitchAccount: { acc in
                        if acc.email == key { return }
                        if pool.session(for: acc.email) != nil {
                            vm.selected = acc.email
                            vm.activeSessionKey = acc.email
                            let label = acc.type == "blank" ? "空白隔离页" : (acc.name.isEmpty ? acc.email : acc.name)
                            vm.status = "已切换到 \(label)"
                            return
                        }
                        if acc.type == "cookie" || acc.type == "blank" {
                            if vm.busy {
                                vm.status = "正在打开其他账号，请稍候"
                                return
                            }
                            vm.selected = acc.email
                            vm.openInternal()
                        } else {
                            vm.status = "\(acc.email) 无 cookie 文件，请先从 ego 同步导出"
                        }
                    },
                    onToggleWebFullscreen: {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            shortcutState.toggleWebFullscreen()
                        }
                    },
                    onCookieManager: { showCookieManager = true },
                    onPromote: {
                        if let acc = vm.accounts.first(where: { $0.email == key }) {
                            promoteTarget = acc
                        }
                    },
                    onRelease: {
                        shortcutState.isWebFullscreen = false
                        vm.releaseSession(email: key)
                    },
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
                let label = key.hasPrefix("__blank_") ? "空白隔离页" : (vm.accounts.first(where: { $0.email == key })?.name.isEmpty == false ? vm.accounts.first(where: { $0.email == key })!.name : key)
                SessionTabBarView(session: s)
                    .id("tabs_\(key)")
                SessionSplitWorkspaceView(session: s, accountTitle: label, onStatus: { vm.status = $0 })
                    .id("content_\(key)")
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
        .background(Color(NSColor.windowBackgroundColor))
    }

    private var sidebarPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("账号信息").font(.system(size: 12.5, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            if let acc = vm.selectedAccount {
                ScrollView(.vertical, showsIndicators: true) {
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
                    if acc.type != "blank" {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("创建来源").font(.system(size: 10)).foregroundColor(.secondary)
                            HStack(spacing: 5) {
                                TextField("未记录（可手动填写）", text: $createdByDraft, onCommit: {
                                    vm.setCreatedBySelected(createdByDraft)
                                })
                                .softField()
                                Button("保存") { vm.setCreatedBySelected(createdByDraft) }
                                    .pillButton()
                            }
                        }
                    }
                    if acc.type != "blank" {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("分组").font(.system(size: 10)).foregroundColor(.secondary)
                            HStack(spacing: 4) {
                                ForEach(AccountSite.allCases) { s in
                                    let active = acc.siteEnum == s
                                    Button(s.displayName) {
                                        vm.setSite(email: acc.email, site: s)
                                    }
                                    .font(.system(size: 10, weight: active ? .semibold : .regular))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 23)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(active ? s.badgeColor.opacity(0.14) : Color.gray.opacity(0.06))
                                    )
                                    .foregroundColor(active ? s.badgeColor : .secondary)
                                    .buttonStyle(.plain)
                                    .help("移至 \(s.displayName) 分组")
                                }
                            }
                        }
                        if acc.siteEnum == .google {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("细分标签（可多选）").font(.system(size: 10)).foregroundColor(.secondary)
                                HStack(spacing: 5) {
                                    let hasGem = acc.googleApps.contains("gemini")
                                    let hasAgy = acc.googleApps.contains("antigravity")
                                    let gemColor = Color(red: 0.43, green: 0.28, blue: 0.85)
                                    let agyColor = Color(red: 0.06, green: 0.56, blue: 0.50)
                                    Button(hasGem ? "✓ Gemini" : "Gemini") {
                                        vm.toggleGoogleApp(email: acc.email, app: "gemini")
                                    }
                                    .font(.system(size: 10, weight: hasGem ? .semibold : .regular))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 22)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(hasGem ? gemColor.opacity(0.14) : Color.gray.opacity(0.06)))
                                    .foregroundColor(hasGem ? gemColor : .secondary)
                                    .buttonStyle(.plain)

                                    Button(hasAgy ? "✓ AGY" : "AGY") {
                                        vm.toggleGoogleApp(email: acc.email, app: "antigravity")
                                    }
                                    .font(.system(size: 10, weight: hasAgy ? .semibold : .regular))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 22)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(hasAgy ? agyColor.opacity(0.14) : Color.gray.opacity(0.06)))
                                    .foregroundColor(hasAgy ? agyColor : .secondary)
                                    .buttonStyle(.plain)
                                }
                            }
                            if acc.type == "cookie" {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("快捷打开").font(.system(size: 10)).foregroundColor(.secondary)
                                    HStack(spacing: 4) {
                                        Button("Gemini") {
                                            vm.openAccountURL(email: acc.email, urlString: "https://gemini.google.com/app", label: "Gemini")
                                        }
                                        .pillButton(primary: true).frame(maxWidth: .infinity)
                                        Button("AGY") {
                                            vm.openAccountURL(email: acc.email, urlString: "https://antigravity.google.com/", label: "Antigravity")
                                        }
                                        .pillButton().frame(maxWidth: .infinity)
                                        Button("Gmail") {
                                            vm.openAccountURL(email: acc.email, urlString: "https://mail.google.com/", label: "Gmail")
                                        }
                                        .pillButton().frame(maxWidth: .infinity)
                                    }
                                }
                            }
                        } else if acc.siteEnum == .mail && acc.type == "cookie" {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("快捷打开").font(.system(size: 10)).foregroundColor(.secondary)
                                HStack(spacing: 4) {
                                    Button("163") {
                                        vm.openAccountURL(email: acc.email, urlString: "https://mail.163.com/", label: "163 邮箱")
                                    }
                                    .pillButton(primary: acc.resolvedHomeUrl.contains("163.com")).frame(maxWidth: .infinity)
                                    Button("Gmail") {
                                        vm.openAccountURL(email: acc.email, urlString: "https://mail.google.com/", label: "Gmail")
                                    }
                                    .pillButton().frame(maxWidth: .infinity)
                                    Button("Outlook") {
                                        vm.openAccountURL(email: acc.email, urlString: "https://outlook.live.com/mail/", label: "Outlook")
                                    }
                                    .pillButton().frame(maxWidth: .infinity)
                                    Button("QQ") {
                                        vm.openAccountURL(email: acc.email, urlString: "https://mail.qq.com/", label: "QQ 邮箱")
                                    }
                                    .pillButton().frame(maxWidth: .infinity)
                                }
                            }
                        }
                        if acc.siteEnum != .muse {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("默认网址（留空自动识别）").font(.system(size: 10)).foregroundColor(.secondary)
                                HStack(spacing: 5) {
                                    TextField(acc.resolvedHomeUrl.isEmpty ? "如 https://mail.google.com/" : acc.resolvedHomeUrl,
                                              text: $homeUrlDraft,
                                              onCommit: { vm.setSite(email: acc.email, site: acc.siteEnum, homeUrl: homeUrlDraft) })
                                        .softField()
                                    Button("保存") {
                                        vm.setSite(email: acc.email, site: acc.siteEnum, homeUrl: homeUrlDraft)
                                    }
                                    .pillButton(primary: true)
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                Text("独立代理（可选）").font(.system(size: 10)).foregroundColor(.secondary)
                                Spacer(minLength: 2)
                                if !savedProxyRaw.isEmpty {
                                    Text("已启用")
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundColor(Color(red: 0.06, green: 0.56, blue: 0.50))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color(red: 0.06, green: 0.56, blue: 0.50).opacity(0.11), in: Capsule())
                                }
                                Menu {
                                    Section("代理内核与路由") {
                                        Button {
                                            sidecar.setMode(.system) { _, _ in
                                                vm.status = "已切换为本地 TUN（跟随系统 / Clash Verge）"
                                                refreshLocalProxies()
                                            }
                                        } label: {
                                            HStack {
                                                Text("本地 TUN（跟随系统）")
                                                if sidecar.mode == .system { Image(systemName: "checkmark") }
                                            }
                                        }
                                        Button {
                                            vm.status = "正在启动内置 verge-mihomo 内核..."
                                            sidecar.setMode(.sidecar) { ok, err in
                                                vm.status = ok ? "已启动内置 verge-mihomo 独立节点内核" : "启动失败：\(err ?? "未知错误")"
                                                refreshLocalProxies()
                                            }
                                        } label: {
                                            HStack {
                                                Text("内置 verge-mihomo（独立节点）")
                                                if sidecar.mode == .sidecar { Image(systemName: "checkmark") }
                                            }
                                        }
                                        Toggle(isOn: Binding(
                                            get: { sidecar.bypassTUN },
                                            set: { val in
                                                vm.status = val ? "正在切换为直连物理网卡..." : "正在切换为经系统路由..."
                                                sidecar.setBypassTUN(val) { ok, err in
                                                    if !ok { vm.status = "切换失败：\(err ?? "未知错误")" }
                                                    else if sidecar.mode == .sidecar {
                                                        vm.status = val ? "内置内核已绕过本地 TUN（直连物理网卡）" : "内置内核已改为经系统路由出站"
                                                    }
                                                    refreshLocalProxies()
                                                }
                                            }
                                        )) {
                                            let ifaceTag = sidecar.detectedInterface.map { " (\($0))" } ?? ""
                                            Text("绕过本地 TUN（绑物理网卡\(ifaceTag)）")
                                        }
                                        if sidecar.mode == .sidecar {
                                            Button("重启内置内核") {
                                                vm.status = "正在重启内置 verge-mihomo..."
                                                sidecar.restart { ok, err in
                                                    vm.status = ok ? "内置 verge-mihomo 已重启" : "重启失败：\(err ?? "未知错误")"
                                                    refreshLocalProxies()
                                                }
                                            }
                                        }
                                        if FileManager.default.fileExists(atPath: sidecar.logURL.path) {
                                            Button("打开内核日志") {
                                                NSWorkspace.shared.open(sidecar.logURL)
                                            }
                                        }
                                    }
                                    Divider()
                                    if isScanningProxies {
                                        Text("正在扫描本地代理...")
                                    } else if localProxyCandidates.isEmpty {
                                        Text("未探测到可用本地代理")
                                    } else {
                                        let nodeListeners = localProxyCandidates.filter { $0.source == "listener" }
                                        let liveListeners = nodeListeners.filter { $0.isReachable }
                                        let otherDetected = localProxyCandidates.filter { $0.source != "listener" && $0.source != "history" }
                                        let history = localProxyCandidates.filter { $0.source == "history" }

                                        if !nodeListeners.isEmpty {
                                            let groupOrder = ["Oracle", "当前订阅", "一元机场", "BigMe"]
                                            let groupNames = Array(Set(nodeListeners.map { $0.group.isEmpty ? "其他订阅" : $0.group }))
                                                .sorted { a, b in
                                                    let ia = groupOrder.firstIndex(of: a) ?? 999
                                                    let ib = groupOrder.firstIndex(of: b) ?? 999
                                                    if ia != ib { return ia < ib }
                                                    return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
                                                }
                                            let regionOrder = ["自建", "节点", "香港", "台湾", "日本", "新加坡", "美国", "韩国", "英国", "德国", "法国", "加拿大", "澳大利亚", "马来西亚", "印度", "荷兰", "泰国", "越南", "菲律宾", "印尼", "土耳其", "阿根廷", "俄罗斯", "其他"]

                                            Section("Clash 节点（\(liveListeners.count)/\(nodeListeners.count) 在线）") {
                                                ForEach(groupNames, id: \.self) { gName in
                                                    let items = nodeListeners.filter { ($0.group.isEmpty ? "其他订阅" : $0.group) == gName }
                                                    let liveCount = items.filter { $0.isReachable }.count
                                                    let regions = Array(Set(items.map { $0.region.isEmpty ? "其他" : $0.region }))
                                                        .sorted { a, b in
                                                            let ia = regionOrder.firstIndex(of: a) ?? 999
                                                            let ib = regionOrder.firstIndex(of: b) ?? 999
                                                            if ia != ib { return ia < ib }
                                                            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
                                                        }
                                                    Menu("\(gName)（\(liveCount)/\(items.count)）") {
                                                        if regions.count <= 1 || items.count <= 8 {
                                                            ForEach(items) { item in
                                                                Button {
                                                                    proxyDraft = item.url
                                                                    saveProxyForSelected(acc.email)
                                                                } label: {
                                                                    let portText = item.url.split(separator: ":").last.map(String.init) ?? item.url
                                                                    HStack {
                                                                        Text("\(item.isReachable ? "" : "○ ")\(item.label) · :\(portText)")
                                                                        if savedProxyRaw == item.url { Image(systemName: "checkmark") }
                                                                    }
                                                                }
                                                                .disabled(!item.isReachable)
                                                            }
                                                        } else {
                                                            ForEach(regions, id: \.self) { rName in
                                                                let rItems = items.filter { ($0.region.isEmpty ? "其他" : $0.region) == rName }
                                                                let rLive = rItems.filter { $0.isReachable }.count
                                                                Menu("\(rName)（\(rLive)/\(rItems.count)）") {
                                                                    ForEach(rItems) { item in
                                                                        Button {
                                                                            proxyDraft = item.url
                                                                            saveProxyForSelected(acc.email)
                                                                        } label: {
                                                                            let portText = item.url.split(separator: ":").last.map(String.init) ?? item.url
                                                                            HStack {
                                                                                Text("\(item.isReachable ? "" : "○ ")\(item.label) · :\(portText)")
                                                                                if savedProxyRaw == item.url { Image(systemName: "checkmark") }
                                                                            }
                                                                        }
                                                                        .disabled(!item.isReachable)
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                            if liveListeners.count < nodeListeners.count {
                                                if sidecar.mode != .sidecar || !sidecar.state.isRunning {
                                                    Button("启动内置节点内核（verge-mihomo）") {
                                                        vm.status = "正在启动内置 verge-mihomo..."
                                                        sidecar.setMode(.sidecar) { ok, err in
                                                            vm.status = ok ? "已启动内置 verge-mihomo" : "启动失败：\(err ?? "未知错误")"
                                                            refreshLocalProxies()
                                                        }
                                                    }
                                                }
                                                if FileManager.default.fileExists(atPath: AccountProxyStore.mergedClashYAMLURL.path) {
                                                    Button("定位合并配置 YAML") {
                                                        NSWorkspace.shared.activateFileViewerSelecting([AccountProxyStore.mergedClashYAMLURL])
                                                    }
                                                }
                                            }
                                        }

                                        if !otherDetected.isEmpty {
                                            Section("本机通用代理") {
                                                ForEach(otherDetected) { item in
                                                    Button {
                                                        proxyDraft = item.url
                                                        saveProxyForSelected(acc.email)
                                                    } label: {
                                                        HStack {
                                                            Text("\(item.label) · \(item.url.replacingOccurrences(of: "http://", with: "").replacingOccurrences(of: "socks5://", with: ""))")
                                                            if savedProxyRaw == item.url { Image(systemName: "checkmark") }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        if !history.isEmpty {
                                            Section("其他账号已用") {
                                                ForEach(history) { item in
                                                    Button {
                                                        proxyDraft = item.url
                                                        saveProxyForSelected(acc.email)
                                                    } label: {
                                                        HStack {
                                                            Text(item.url)
                                                            if savedProxyRaw == item.url { Image(systemName: "checkmark") }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    Divider()
                                    if FileManager.default.fileExists(atPath: AccountProxyStore.syncScriptURL.path) {
                                        Button("同步合并全部订阅节点") {
                                            syncMergedClashNodes()
                                        }
                                    }
                                    Button("重新扫描本地代理") {
                                        refreshLocalProxies()
                                    }
                                    if !savedProxyRaw.isEmpty {
                                        Button("清除当前代理", role: .destructive) {
                                            proxyDraft = ""
                                            saveProxyForSelected(acc.email)
                                        }
                                    }
                                } label: {
                                    Text("选择 ▾")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundColor(Color(red: 0.00, green: 0.42, blue: 0.88))
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .padding(.horizontal, 6)
                                .frame(height: 18)
                                .background(Color.blue.opacity(0.08), in: Capsule())
                                .fixedSize()
                                .help("切换本地 TUN / 内置 verge-mihomo，并选择独立节点")
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 2) {
                                    ForEach(ProxyEngineMode.allCases) { m in
                                        let active = (sidecar.mode == m)
                                        Button {
                                            guard sidecar.mode != m else { return }
                                            if m == .sidecar {
                                                vm.status = "正在启动内置 verge-mihomo..."
                                                sidecar.setMode(.sidecar) { ok, err in
                                                    vm.status = ok ? "已切到内置 verge-mihomo 独立节点" : "启动失败：\(err ?? "未知错误")"
                                                    refreshLocalProxies()
                                                }
                                            } else {
                                                sidecar.setMode(.system) { _, _ in
                                                    vm.status = "已切到本地 TUN（跟随系统 / Clash Verge）"
                                                    refreshLocalProxies()
                                                }
                                            }
                                        } label: {
                                            Text(m.title)
                                                .font(.system(size: 10, weight: active ? .semibold : .medium))
                                                .foregroundColor(active ? .white : .secondary)
                                                .frame(maxWidth: .infinity)
                                                .frame(height: 19)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                        .fill(active ? Color(red: 0.08, green: 0.45, blue: 0.90) : Color.clear)
                                                )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(2)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))

                                switch sidecar.state {
                                case .running(let count, let iface):
                                    HStack(spacing: 4) {
                                        Circle().fill(Color(red: 0.08, green: 0.68, blue: 0.42)).frame(width: 5.5, height: 5.5)
                                        Text(iface != nil ? "运行中 · \(count) 节点 · 直连 \(iface!)" : "运行中 · \(count) 节点 · 经系统路由")
                                            .font(.system(size: 9))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                    .help(iface != nil ? "内置 verge-mihomo 运行中，绑定物理网卡 \(iface!) 直连出站（绕过本地 TUN）" : "内置 verge-mihomo 运行中，经系统路由出站")
                                case .starting:
                                    HStack(spacing: 4) {
                                        ProgressView().controlSize(.mini).scaleEffect(0.65)
                                        Text("正在启动内置内核…").font(.system(size: 9)).foregroundColor(.secondary)
                                    }
                                case .failed(let msg):
                                    Text("启动失败：\(msg)")
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundColor(Color(red: 0.85, green: 0.22, blue: 0.18))
                                        .lineLimit(2)
                                        .help(msg)
                                case .stopped:
                                    HStack(spacing: 4) {
                                        Circle().fill(Color.secondary.opacity(0.45)).frame(width: 5.5, height: 5.5)
                                        Text("已停用内核 · 跟随系统 / 本地 TUN")
                                            .font(.system(size: 9))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                    .help("已停用内置内核；未填写代理的账号走系统网络（如 Clash Verge TUN）")
                                }
                            }
                            if sidecar.mode == .system && MihomoSidecarManager.isSidecarPortURL(savedProxyRaw) {
                                HStack(spacing: 4) {
                                    Text("该节点依赖内置内核，当前可能无法连通")
                                        .font(.system(size: 8.8))
                                        .foregroundColor(Color(red: 0.82, green: 0.46, blue: 0.04))
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    Button("启内核") {
                                        sidecar.setMode(.sidecar) { ok, err in
                                            vm.status = ok ? "已启动内置 verge-mihomo" : "启动失败：\(err ?? "未知错误")"
                                            refreshLocalProxies()
                                        }
                                    }
                                    .font(.system(size: 8.8, weight: .medium))
                                    .buttonStyle(.link)
                                }
                            }
                            HStack(spacing: 4) {
                                TextField("http://host:port", text: $proxyDraft, onCommit: {
                                    saveProxyForSelected(acc.email)
                                })
                                .softField()
                                .help("支持 http / https / socks5，可选 user:pass@；随账号通过 WebDAV 同步")
                                Button("保存") {
                                    saveProxyForSelected(acc.email)
                                }
                                .pillButton()
                                .fixedSize()
                                if !savedProxyRaw.isEmpty {
                                    Button("清除") {
                                        proxyDraft = ""
                                        saveProxyForSelected(acc.email)
                                    }
                                    .destructiveButton()
                                    .fixedSize()
                                }
                            }
                            if let err = proxyError {
                                Text(err)
                                    .font(.system(size: 9))
                                    .foregroundColor(Color(red: 0.85, green: 0.22, blue: 0.18))
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if !savedProxyRaw.isEmpty {
                                let matchedLabel: String = {
                                    if let hit = localProxyCandidates.first(where: { $0.url == savedProxyRaw }) {
                                        let portPart = savedProxyRaw.split(separator: ":").last.map { ":\($0)" } ?? ""
                                        return "当前节点：\(hit.label) \(portPart)"
                                    }
                                    return "当前代理：\(savedProxyRaw.replacingOccurrences(of: "http://", with: "").replacingOccurrences(of: "socks5://", with: "socks5 "))"
                                }()
                                Text(matchedLabel)
                                    .font(.system(size: 9))
                                    .foregroundColor(Color(red: 0.06, green: 0.56, blue: 0.50))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(savedProxyRaw)
                            }
                        }
                    if acc.supportsQuota {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Text("额度").font(.system(size: 10)).foregroundColor(.secondary)
                                if let q = vm.quotas[acc.email], !q.plan.isEmpty {
                                    Text(q.plan).font(.system(size: 9.5)).foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 2)
                                Button("刷额度") { vm.refreshQuota(email: acc.email) }
                                    .pillButton().fixedSize()
                            }
                            if let q = vm.quotas[acc.email] {
                                Text(q.zhText.isEmpty ? "未获取" : q.zhText)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(quotaColor(q))
                                if let p = q.percent {
                                    Text("剩余额度 \(p)%")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundColor(quotaColor(q))
                                }
                                if !q.detail.isEmpty {
                                    Text(q.detail).font(.system(size: 9.5)).foregroundColor(.secondary)
                                        .lineLimit(3)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if !q.extra.isEmpty {
                                    Text(q.extra.hasPrefix("周剩 ") ? "每周剩余：\(q.extra.dropFirst(3))" : "额外额度：\(q.extra)")
                                        .font(.system(size: 9.5)).foregroundColor(.secondary)
                                        .lineLimit(2)
                                }
                            } else {
                                Text("点「刷额度」获取")
                                    .font(.system(size: 10.5)).foregroundColor(.secondary)
                            }
                            if acc.siteEnum == .google {
                                HStack(spacing: 4) {
                                    Button("Gemini用量") {
                                        vm.openAccountURL(email: acc.email, urlString: "https://gemini.google.com/usage", label: "Gemini 用量")
                                    }
                                    .pillButton().fixedSize()
                                    Button("AI额度") {
                                        vm.openAccountURL(email: acc.email, urlString: "https://one.google.com/ai/activity", label: "Google AI 额度")
                                    }
                                    .pillButton().fixedSize()
                                    Spacer(minLength: 0)
                                    Button("记录") {
                                        manualQuotaTarget = acc
                                    }
                                    .pillButton().fixedSize()
                                    .help("手动记录当前剩余额度或套餐")
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text("Cookie 过期日期").font(.system(size: 10)).foregroundColor(.secondary)
                            Spacer(minLength: 2)
                            if acc.type == "cookie" {
                                Button("清空重登") { resetTarget = acc }
                                    .destructiveButton().fixedSize()
                                    .help(acc.siteEnum == .muse
                                        ? "清空会话 Cookie 与缓存（保留设备 ID），从原始 Cookie 文件重新注入并打开"
                                        : "清空会话 Cookie 与缓存，从原始 Cookie 文件重新注入并打开 \(acc.siteEnum.displayName)")
                            }
                        }
                        if acc.type == "cookie",
                           let path = runtimePath ?? (acc.secret.isEmpty ? nil : acc.secret) {
                            let cookies = IsolatedCookie.load(path: path)
                            if acc.siteEnum == .muse, let dev = IsolatedCookie.deviceExpiry(path: path) {
                                Text(dateFormatter.string(from: dev.date))
                                    .font(.system(size: 11))
                                Text(remainingText(dev.date))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(Color(red: 0.00, green: 0.42, blue: 0.88))
                                Text("设备凭证 \(dev.name)")
                                    .font(.system(size: 9.5)).foregroundColor(.secondary)
                            } else if acc.siteEnum == .google,
                                      let cred = IsolatedCookie.googleLoginExpiry(path: path) {
                                Text(dateFormatter.string(from: cred.date))
                                    .font(.system(size: 11))
                                Text(remainingText(cred.date))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(acc.siteEnum.badgeColor)
                                Text("Google 凭证 \(cred.name)")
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
                    if acc.type != "blank" {
                        Button {
                            duplicateTarget = acc
                        } label: {
                            Text("复制账号").frame(maxWidth: .infinity)
                        }
                        .pillButton()
                    }
                    Button {
                        deleteTarget = acc
                    } label: {
                        Text("删除账号").frame(maxWidth: .infinity)
                    }
                    .destructiveButton()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("未选择账号")
                    .font(.system(size: 11)).foregroundColor(.secondary)
                    .padding(.horizontal, 12)
                Spacer()
            }
            Text("隔离数据独立保存，不碰 ego profile")
                .font(.system(size: 9.5)).foregroundColor(.secondary)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
        }
        .frame(maxHeight: .infinity)
        .background(Color(red: 0.968, green: 0.973, blue: 0.988))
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

    private func saveProxyForSelected(_ email: String) {
        let trimmed = proxyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let check = AccountProxyStore.buildProxyConfiguration(from: trimmed)
            if let err = check.error {
                proxyError = err
                return
            }
        }
        proxyError = nil
        AccountProxyStore.save(trimmed, for: email)
        savedProxyRaw = trimmed
        vm.setProxy(email: email, proxy: trimmed) { ok, err in
            if !ok, let err = err {
                self.proxyError = err
            }
        }
        refreshLocalProxies()
        if let session = pool.session(for: email) {
            // 优先走内置内核账号专属槽位热切换（<50ms，不销毁 WebView，绕开 WebKit proxyConfigurations 缓存）
            if let slot = session.sidecarSlotPort,
               sidecar.state.isRunning,
               let targetNode = sidecar.resolveNodeName(for: trimmed) {
                vm.status = "正在热切换代理节点: \(targetNode)..."
                sidecar.selectNodeAsync(slotPort: slot, nodeName: targetNode, closeExisting: true) { ok, err in
                    if ok {
                        session.reload(force: true)
                        vm.status = trimmed.isEmpty
                            ? "已切回本地 TUN / 系统出口（已刷新当前页）"
                            : "已即时切换节点: \(targetNode)（已刷新当前页）"
                    } else {
                        self.proxyError = err ?? "热切换失败"
                        vm.status = "热切换失败: \(err ?? "未知错误")"
                    }
                }
                return
            }
            // 兜底：外部自定义代理或切换出内置内核时，释放旧会话并等待 0.75s 重建
            let rawCur = session.currentURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let restoreURL: String? = (rawCur.hasPrefix("http://") || rawCur.hasPrefix("https://")) ? rawCur : nil
            let wasActive = (vm.activeSessionKey == email)
            let wasSelected = (vm.selected == email)
            pool.release(email, persist: true)
            vm.status = trimmed.isEmpty
                ? "已清除代理，正在重建隔离会话..."
                : "已保存代理，正在重建隔离会话以切换出口..."
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
                if wasSelected {
                    vm.openInternal(initialURL: restoreURL)
                } else if wasActive, let url = restoreURL {
                    vm.openAccountURL(email: email, urlString: url, label: "代理切换")
                } else {
                    vm.status = trimmed.isEmpty ? "已清除代理，下次打开生效" : "已保存代理，下次打开生效"
                }
            }
        } else {
            vm.status = trimmed.isEmpty ? "已清除代理" : "已保存代理，打开该账号时生效"
        }
    }

    private func refreshLocalProxies() {
        let exclude = vm.selectedAccount?.email
        isScanningProxies = true
        DispatchQueue.global(qos: .utility).async {
            let found = AccountProxyStore.discoverLocalProxies(excludingEmail: exclude)
            DispatchQueue.main.async {
                localProxyCandidates = found
                isScanningProxies = false
            }
        }
    }

    private func syncMergedClashNodes() {
        let script = AccountProxyStore.syncScriptURL
        guard FileManager.default.fileExists(atPath: script.path) else {
            vm.status = "未找到 sync_clash_nodes.rb"
            return
        }
        vm.status = "正在合并全部 Clash 订阅节点..."
        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ruby")
            proc.arguments = [script.path]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            do {
                try proc.run()
                proc.waitUntilExit()
                let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let ok = proc.terminationStatus == 0
                let firstLine = out.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
                DispatchQueue.main.async {
                    if ok {
                        if sidecar.mode == .sidecar {
                            vm.status = "节点合并完成：\(firstLine)，正在重启内置内核..."
                            sidecar.restart { rOk, rErr in
                                vm.status = rOk
                                    ? "节点合并完成并已热重启内核：\(firstLine)"
                                    : "节点已合并，但内核重启失败：\(rErr ?? "未知错误")"
                                refreshLocalProxies()
                            }
                        } else {
                            vm.status = "节点合并完成：\(firstLine)（切到「内置内核」即可直接启用）"
                            refreshLocalProxies()
                        }
                    } else {
                        vm.status = "节点合并失败：\(firstLine)"
                        refreshLocalProxies()
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    vm.status = "节点合并失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

struct ProfilePickerView: View {
    @ObservedObject var vm: VM
    @Environment(\.presentationMode) private var presentationMode
    @State private var domainsDraft = ""
    @State private var domainError: String?
    @State private var syncTarget: EgoSyncTarget = .muse

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("从 ego 同步 / 导出 Cookie").font(.system(size: 13, weight: .semibold))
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
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("提取域名（逗号分隔，* 为全部）")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("Muse") {
                        domainsDraft = EgoSyncTarget.muse.defaultDomainsText
                        syncTarget = .muse
                        saveDomains(showFeedback: false)
                    }
                    .font(.system(size: 9.5)).buttonStyle(.plain)
                    .foregroundColor(Color(red: 0.00, green: 0.51, blue: 0.98))
                    Button("Gemini") {
                        domainsDraft = EgoSyncTarget.gemini.defaultDomainsText
                        syncTarget = .gemini
                        saveDomains(showFeedback: false)
                    }
                    .font(.system(size: 9.5)).buttonStyle(.plain)
                    .foregroundColor(AccountSite.google.badgeColor)
                    Button("AGY") {
                        domainsDraft = EgoSyncTarget.antigravity.defaultDomainsText
                        syncTarget = .antigravity
                        saveDomains(showFeedback: false)
                    }
                    .font(.system(size: 9.5)).buttonStyle(.plain)
                    .foregroundColor(Color(red: 0.06, green: 0.56, blue: 0.50))
                    Button("Mail") {
                        domainsDraft = "163.com, 126.com, qq.com, live.com, outlook.com, icloud.com, google.com"
                        saveDomains(showFeedback: false)
                    }
                    .font(.system(size: 9.5)).buttonStyle(.plain)
                    .foregroundColor(Color(red: 0.00, green: 0.51, blue: 0.98))
                    Button("全部") {
                        domainsDraft = "*"
                        saveDomains(showFeedback: false)
                    }
                    .font(.system(size: 9.5)).buttonStyle(.plain)
                    .foregroundColor(Color(red: 0.00, green: 0.51, blue: 0.98))
                }
                HStack(spacing: 5) {
                    TextField("例如 muse.ai, meta.com, google.com 或 *", text: $domainsDraft)
                        .softField()
                        .onSubmit { saveDomains(showFeedback: true) }
                    Button("保存") { saveDomains(showFeedback: true) }
                        .pillButton()
                }
                if let err = domainError {
                    Text(err)
                        .font(.system(size: 9.5))
                        .foregroundColor(Color(red: 0.85, green: 0.22, blue: 0.18))
                } else {
                    Text("按子域名匹配；Gemini / AGY 同步后自动归入 Google 分组。「直接导出」跳过登录探测，适合导出邮箱 Cookie。")
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.gray.opacity(0.06)))

            HStack(spacing: 6) {
                Button("刷新列表") { vm.loadEgoProfiles() }.pillButton()
                Picker("", selection: $syncTarget) {
                    ForEach(EgoSyncTarget.allCases) { t in
                        Text(t.shortLabel).tag(t)
                    }
                }
                .labelsHidden()
                .frame(width: 82)
                Spacer()
                Button("取消") { presentationMode.wrappedValue.dismiss() }.pillButton()
                Button("直接导出 (\(vm.selectedProfileIds.count))") {
                    chooseFolderAndExport()
                }
                .pillButton()
                .disabled(vm.selectedProfileIds.isEmpty || vm.busy)
                .help("按上方域名直接从 ego Cookie 库导出到指定文件夹，不探测登录态")
                Button("同步 \(syncTarget.shortLabel) (\(vm.selectedProfileIds.count))") {
                    saveAndSyncTarget()
                }
                .pillButton(primary: true)
                .disabled(vm.selectedProfileIds.isEmpty || vm.busy)
            }
        }
        .padding(14)
        .frame(width: 500, height: 480)
        .onAppear {
            domainsDraft = vm.cookieDomains.joined(separator: ", ")
        }
        .onChange(of: vm.cookieDomains) { ds in
            if domainsDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                domainsDraft = ds.joined(separator: ", ")
            }
        }
    }

    private func saveDomains(showFeedback: Bool) {
        domainError = nil
        let raw = domainsDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            domainError = "请至少填写一个域名，或填 * 表示全部域名"
            return
        }
        vm.saveCookieDomains(raw) { ok, ds, err in
            if ok, let ds = ds {
                domainsDraft = ds.joined(separator: ", ")
                if showFeedback { domainError = nil }
            } else {
                domainError = err ?? "保存失败"
            }
        }
    }

    private func saveAndSyncTarget() {
        domainError = nil
        let raw = domainsDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            domainError = "请至少填写一个域名，或填 * 表示全部域名"
            return
        }
        vm.saveCookieDomains(raw) { ok, ds, err in
            if ok {
                let finalDraft = (ds ?? vm.cookieDomains).joined(separator: ", ")
                vm.syncSelectedProfiles(domainsText: finalDraft, target: syncTarget)
                presentationMode.wrappedValue.dismiss()
            } else {
                domainError = err ?? "保存失败"
            }
        }
    }

    private func chooseFolderAndExport() {
        domainError = nil
        let raw = domainsDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            domainError = "请至少填写一个域名，或填 * 表示全部域名"
            return
        }
        vm.saveCookieDomains(raw) { ok, ds, err in
            guard ok else {
                domainError = err ?? "保存失败"
                return
            }
            let finalDraft = (ds ?? vm.cookieDomains).joined(separator: ", ")
            let panel = NSOpenPanel()
            panel.title = "选择 Cookie 导出目录"
            panel.prompt = "导出到此目录"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            panel.begin { resp in
                guard resp == .OK, let dirURL = panel.url else { return }
                vm.exportSelectedProfilesCookies(domainsText: finalDraft, outputDir: dirURL.path)
                presentationMode.wrappedValue.dismiss()
            }
        }
    }
}

struct PromoteBlankView: View {
    @ObservedObject var vm: VM
    let account: Account
    @Environment(\.presentationMode) private var presentationMode
    @State private var emailDraft = ""
    @State private var nameDraft = ""
    @State private var siteChoice: AccountSite = .muse
    @State private var googleAppsChoice: Set<String> = []
    @State private var homeUrlDraft = ""
    @State private var errorMsg: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("改邮箱并转为正式账号")
                .font(.system(size: 13.5, weight: .semibold))
            Text("将当前空白隔离页的 Cookie 保存为正式持久化账号，后续自动落盘到 data/cookies/ 与 data/runtime_cookies/。")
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

            VStack(alignment: .leading, spacing: 4) {
                Text("账号分组").font(.system(size: 10)).foregroundColor(.secondary)
                Picker("", selection: $siteChoice) {
                    ForEach(AccountSite.allCases) { s in
                        Text(s.displayName).tag(s)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            if siteChoice == .google {
                HStack(spacing: 5) {
                    Text("细分:").font(.system(size: 10)).foregroundColor(.secondary)
                    let gemOn = googleAppsChoice.contains("gemini")
                    let agyOn = googleAppsChoice.contains("antigravity")
                    Button(gemOn ? "✓ Gemini" : "Gemini") {
                        if gemOn { googleAppsChoice.remove("gemini") } else { googleAppsChoice.insert("gemini") }
                    }
                    .pillButton(primary: gemOn)
                    Button(agyOn ? "✓ AGY" : "AGY") {
                        if agyOn { googleAppsChoice.remove("antigravity") } else { googleAppsChoice.insert("antigravity") }
                    }
                    .pillButton(primary: agyOn)
                    Spacer()
                }
                HStack(spacing: 5) {
                    Text("默认页:").font(.system(size: 10)).foregroundColor(.secondary)
                    Button("Gemini") { homeUrlDraft = "https://gemini.google.com/app" }
                        .pillButton(primary: homeUrlDraft.contains("gemini.google.com"))
                    Button("AGY") { homeUrlDraft = "https://antigravity.google.com/" }
                        .pillButton(primary: homeUrlDraft.contains("antigravity.google"))
                    Button("Gmail") { homeUrlDraft = "https://mail.google.com/" }
                        .pillButton(primary: homeUrlDraft.contains("mail.google.com"))
                }
            } else if siteChoice == .mail {
                HStack(spacing: 5) {
                    Text("快捷:").font(.system(size: 10)).foregroundColor(.secondary)
                    Button("163") { homeUrlDraft = "https://mail.163.com/" }
                        .pillButton(primary: homeUrlDraft.contains("163.com"))
                    Button("Outlook") { homeUrlDraft = "https://outlook.live.com/mail/" }
                        .pillButton(primary: homeUrlDraft.contains("outlook"))
                    Button("Gmail") { homeUrlDraft = "https://mail.google.com/" }
                        .pillButton(primary: homeUrlDraft.contains("mail.google.com"))
                    Button("QQ") { homeUrlDraft = "https://mail.qq.com/" }
                        .pillButton(primary: homeUrlDraft.contains("mail.qq.com"))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("默认网址（可选）").font(.system(size: 10)).foregroundColor(.secondary)
                    TextField("例如 https://mail.163.com/", text: $homeUrlDraft)
                        .softField()
                }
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
        .frame(width: 400, height: siteChoice == .muse ? 290 : 365)
        .onAppear {
            if !account.name.isEmpty && !account.name.hasPrefix("空白页 ") {
                nameDraft = account.name
            }
            if let rawCur = BrowserPool.shared.session(for: account.email)?.currentURL, !rawCur.isEmpty {
                let cur = rawCur.lowercased()
                if cur.contains("antigravity.google") {
                    siteChoice = .google
                    googleAppsChoice = ["antigravity"]
                    homeUrlDraft = "https://antigravity.google.com/"
                } else if cur.contains("gemini.google.com") {
                    siteChoice = .google
                    googleAppsChoice = ["gemini"]
                    homeUrlDraft = "https://gemini.google.com/app"
                } else if cur.contains("google.com") {
                    siteChoice = .google
                    homeUrlDraft = rawCur
                } else if cur.contains("163.com") {
                    siteChoice = .mail
                    homeUrlDraft = "https://mail.163.com/"
                } else if !cur.contains("muse.ai") {
                    siteChoice = .mail
                    homeUrlDraft = rawCur
                }
            }
        }
    }

    private func submit() {
        errorMsg = nil
        let apps = siteChoice == .google ? Array(googleAppsChoice).sorted() : []
        vm.promoteBlank(oldEmail: account.email, newEmail: emailDraft, customName: nameDraft,
                        site: siteChoice, homeUrl: homeUrlDraft, apps: apps) { ok, err in
            if ok {
                presentationMode.wrappedValue.dismiss()
            } else {
                errorMsg = err ?? "转换失败"
            }
        }
    }
}

struct ManualQuotaSheet: View {
    @ObservedObject var vm: VM
    let account: Account
    let existing: QuotaInfo?
    @Environment(\.presentationMode) private var presentationMode
    @State private var planDraft = ""
    @State private var textDraft = ""
    @State private var percentDraft = ""
    @State private var detailDraft = ""
    @State private var errorMsg: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("记录额度 · \(account.name.isEmpty ? account.email : account.name)")
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(1)
            Text("用于保存 Gemini / Antigravity 套餐与剩余额度（会显示在账号卡片和右侧栏中）。")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text("套餐 / 名称（如 Google AI Pro / Ultra / AGY）").font(.system(size: 10)).foregroundColor(.secondary)
                TextField("Google AI Pro", text: $planDraft).softField()
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("显示文本（如 剩80% / 1200积分）").font(.system(size: 10)).foregroundColor(.secondary)
                    TextField("例如 Pro · 剩80%", text: $textDraft).softField()
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("剩余%（可选）").font(.system(size: 10)).foregroundColor(.secondary)
                    TextField("0-100", text: $percentDraft).softField().frame(width: 72)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("备注（可选，如 5h重置 / 周重置时间）").font(.system(size: 10)).foregroundColor(.secondary)
                TextField("可选备注", text: $detailDraft).softField()
            }
            if let err = errorMsg {
                Text(err).font(.system(size: 10)).foregroundColor(Color(red: 0.85, green: 0.22, blue: 0.18))
            }
            Spacer(minLength: 2)
            HStack(spacing: 6) {
                Spacer()
                Button("取消") { presentationMode.wrappedValue.dismiss() }.pillButton()
                Button("保存") { submit() }.pillButton(primary: true)
                    .disabled(textDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && planDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 380, height: 270)
        .onAppear {
            if let q = existing {
                planDraft = q.plan
                textDraft = q.text
                if let p = q.percent { percentDraft = String(p) }
                detailDraft = q.detail
            } else {
                let def = account.googleApps.map { $0 == "antigravity" ? "AGY" : "Gemini" }.joined(separator: " / ")
                planDraft = def.isEmpty ? "Google AI" : def
            }
        }
    }

    private func submit() {
        errorMsg = nil
        let pctStr = percentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        var pctVal: Int? = nil
        if !pctStr.isEmpty {
            guard let v = Int(pctStr), (0...100).contains(v) else {
                errorMsg = "百分比请填 0-100 的整数"
                return
            }
            pctVal = v
        }
        let finalText = textDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (pctVal.map { "剩 \($0)%" } ?? planDraft)
            : textDraft
        vm.saveManualQuota(email: account.email, plan: planDraft, text: finalText,
                           percent: pctVal, detail: detailDraft) { ok, err in
            if ok { presentationMode.wrappedValue.dismiss() }
            else { errorMsg = err ?? "保存失败" }
        }
    }
}

struct DuplicateAccountView: View {
    @ObservedObject var vm: VM
    let source: Account
    @Environment(\.presentationMode) private var presentationMode
    @State private var emailDraft = ""
    @State private var nameDraft = ""
    @State private var siteChoice: AccountSite = .google
    @State private var googleAppsChoice: Set<String> = []
    @State private var homeUrlDraft = ""
    @State private var errorMsg: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("复制账号并创建新条目")
                .font(.system(size: 13.5, weight: .semibold))
            Text("将复制「\(source.name.isEmpty ? source.email : source.name)」的当前 Cookie 到独立新账号（各自隔离保存，互不影响标签与默认打开页）。")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 3) {
                Text("新账号标识（不可重复）").font(.system(size: 10)).foregroundColor(.secondary)
                TextField("例如 user@gmail.com_agy", text: $emailDraft)
                    .softField()
                    .onSubmit { submit() }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("备注名").font(.system(size: 10)).foregroundColor(.secondary)
                TextField("备注名", text: $nameDraft)
                    .softField()
                    .onSubmit { submit() }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("分组").font(.system(size: 10)).foregroundColor(.secondary)
                Picker("", selection: $siteChoice) {
                    ForEach(AccountSite.allCases) { s in
                        Text(s.displayName).tag(s)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            if siteChoice == .google {
                HStack(spacing: 5) {
                    Text("细分:").font(.system(size: 10)).foregroundColor(.secondary)
                    let gemOn = googleAppsChoice.contains("gemini")
                    let agyOn = googleAppsChoice.contains("antigravity")
                    Button(gemOn ? "✓ Gemini" : "Gemini") {
                        if gemOn { googleAppsChoice.remove("gemini") } else { googleAppsChoice.insert("gemini") }
                    }
                    .pillButton(primary: gemOn)
                    Button(agyOn ? "✓ AGY" : "AGY") {
                        if agyOn { googleAppsChoice.remove("antigravity") } else { googleAppsChoice.insert("antigravity") }
                    }
                    .pillButton(primary: agyOn)
                    Spacer()
                }
                HStack(spacing: 5) {
                    Text("默认页:").font(.system(size: 10)).foregroundColor(.secondary)
                    Button("Gemini") { homeUrlDraft = "https://gemini.google.com/app" }
                        .pillButton(primary: homeUrlDraft.contains("gemini.google.com"))
                    Button("AGY") { homeUrlDraft = "https://antigravity.google.com/" }
                        .pillButton(primary: homeUrlDraft.contains("antigravity.google"))
                    Button("Gmail") { homeUrlDraft = "https://mail.google.com/" }
                        .pillButton(primary: homeUrlDraft.contains("mail.google.com"))
                }
            } else if siteChoice == .mail {
                VStack(alignment: .leading, spacing: 3) {
                    Text("默认网址（可选）").font(.system(size: 10)).foregroundColor(.secondary)
                    TextField("例如 https://mail.163.com/", text: $homeUrlDraft).softField()
                }
            }

            if let err = errorMsg {
                Text(err)
                    .font(.system(size: 10))
                    .foregroundColor(Color(red: 0.85, green: 0.22, blue: 0.18))
            }

            Spacer(minLength: 2)
            HStack(spacing: 6) {
                Spacer()
                Button("取消") { presentationMode.wrappedValue.dismiss() }.pillButton()
                Button("创建副本") { submit() }
                    .pillButton(primary: true)
                    .disabled(emailDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vm.busy)
            }
        }
        .padding(16)
        .frame(width: 400, height: siteChoice == .muse ? 285 : 350)
        .onAppear {
            siteChoice = source.siteEnum
            let baseName = source.name.isEmpty ? source.email : source.name
            var suffix = "_copy"
            if source.siteEnum == .google {
                if source.googleApps == ["gemini"] {
                    googleAppsChoice = ["antigravity"]
                    homeUrlDraft = "https://antigravity.google.com/"
                    suffix = "_agy"
                    nameDraft = "\(baseName) (AGY)"
                } else if source.googleApps == ["antigravity"] {
                    googleAppsChoice = ["gemini"]
                    homeUrlDraft = "https://gemini.google.com/app"
                    suffix = "_gemini"
                    nameDraft = "\(baseName) (Gemini)"
                } else {
                    googleAppsChoice = Set(source.googleApps)
                    homeUrlDraft = source.homeUrl
                    nameDraft = "\(baseName) 副本"
                }
            } else {
                homeUrlDraft = source.homeUrl
                nameDraft = "\(baseName) 副本"
            }
            let existing = Set(vm.accounts.map { $0.email.lowercased() })
            var cand = source.email + suffix
            var n = 2
            while existing.contains(cand.lowercased()) {
                cand = "\(source.email)\(suffix)\(n)"
                n += 1
            }
            emailDraft = cand
        }
    }

    private func submit() {
        errorMsg = nil
        let apps = siteChoice == .google ? Array(googleAppsChoice).sorted() : []
        vm.duplicateAccount(sourceEmail: source.email, newEmail: emailDraft, name: nameDraft,
                            site: siteChoice, apps: apps, homeUrl: homeUrlDraft) { ok, err in
            if ok {
                presentationMode.wrappedValue.dismiss()
            } else {
                errorMsg = err ?? "复制失败"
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
    let activeKey: String
    let accounts: [Account]
    let openSessionKeys: Set<String>
    let quotas: [String: QuotaInfo]
    @Binding var sourceFilter: String?
    let sourceFilterOptions: [SourceFilterOption]
    let isWebFullscreen: Bool
    let isSystemFullscreen: Bool
    let titleBarCenterY: CGFloat
    let trafficLightLeading: CGFloat
    let onSwitchAccount: (Account) -> Void
    let onToggleWebFullscreen: () -> Void
    let onCookieManager: () -> Void
    let onPromote: () -> Void
    let onRelease: () -> Void
    let onStatus: (String) -> Void

    @State private var addressDraft = ""
    @State private var showAccountPicker = false
    @State private var isHoveringAccount = false
    @FocusState private var isEditingURL: Bool

    var body: some View {
        HStack(spacing: 6) {
            if isWebFullscreen {
                Button {
                    showAccountPicker.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(Color(red: 0.12, green: 0.78, blue: 0.45))
                            .frame(width: 6, height: 6)
                        Text(title)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .frame(maxWidth: 155, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(isHoveringAccount || showAccountPicker
                                ? Color.blue.opacity(0.08) : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .onHover { isHoveringAccount = $0 }
                .help("点击弹出账号列表并切换账号")
                .popover(isPresented: $showAccountPicker, arrowEdge: .bottom) {
                    AccountSwitcherPopover(
                        accounts: accounts,
                        activeKey: activeKey,
                        openSessionKeys: openSessionKeys,
                        quotas: quotas,
                        sourceFilter: $sourceFilter,
                        sourceFilterOptions: sourceFilterOptions,
                        onSelect: { acc in
                            showAccountPicker = false
                            onSwitchAccount(acc)
                        }
                    )
                }
            } else {
                HStack(spacing: 5) {
                    Circle().fill(Color(red: 0.12, green: 0.78, blue: 0.45))
                        .frame(width: 6, height: 6)
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 4)
                .frame(maxWidth: 120, alignment: .leading)
            }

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

            Menu {
                Button("Muse (muse.ai)") { jumpTo("https://muse.ai/", label: "Muse") }
                Button("Gemini (gemini.google.com)") { jumpTo("https://gemini.google.com/app", label: "Gemini") }
                Button("Antigravity (antigravity.google.com)") { jumpTo("https://antigravity.google.com/", label: "Antigravity") }
                Divider()
                Button("163 邮箱 (mail.163.com)") { jumpTo("https://mail.163.com/", label: "163 邮箱") }
                Button("Gmail (mail.google.com)") { jumpTo("https://mail.google.com/", label: "Gmail") }
                Button("Outlook (outlook.live.com)") { jumpTo("https://outlook.live.com/mail/", label: "Outlook") }
                Divider()
                Button("IP 检测 (ip.net.coffee)") { jumpTo("https://ip.net.coffee/ip/", label: "IP 检测") }
            } label: {
                Image(systemName: "globe").softIconButton()
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("快速跳转站点（Muse / Gemini / Antigravity / 邮箱 / IP 检测）")

            if session.isBlank {
                Button("转正式账号") { onPromote() }
                    .pillButton(primary: true)
                    .fixedSize()
            }
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    session.toggleMuseSidebar()
                }
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Muse")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundColor(session.isMuseSidebarOpen
                    ? Color(red: 0.00, green: 0.42, blue: 0.88) : .primary)
                .padding(.horizontal, 8)
                .frame(minHeight: 23)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(session.isMuseSidebarOpen ? Color.blue.opacity(0.12) : Color.gray.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(session.isMuseSidebarOpen ? Color.blue.opacity(0.28) : Color.clear, lineWidth: 0.8)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("打开/收起 Muse 网页侧边栏（共享当前账号登录态；非 Chrome 扩展，不支持自动操控左侧网页）")

            Button("Cookie") { onCookieManager() }
                .pillButton()
                .fixedSize()
                .help("查看、搜索、导入、导出、编辑或清空当前隔离页的 Cookie")
            Button {
                session.toggleMute()
            } label: {
                Image(systemName: session.isMuted ? "speaker.slash.fill" : "speaker.wave.2")
                    .softIconButton()
                    .foregroundColor(session.isMuted
                        ? Color(red: 0.85, green: 0.45, blue: 0.08) : .secondary)
            }
            .buttonStyle(.plain)
            .help(session.isMuted
                ? "取消静音当前账号网页（⌘⇧M；仅控制 <audio>/<video>）"
                : "静音当前账号网页（⌘⇧M；仅控制 <audio>/<video>，不含跨域受限帧/Web Audio）")
            Button {
                session.reload()
            } label: {
                Image(systemName: "arrow.clockwise").softIconButton()
            }
            .buttonStyle(.plain)
            .help("刷新当前页面（⌘R，强制刷新 ⌘⇧R）")

            Button {
                onToggleWebFullscreen()
            } label: {
                Image(systemName: isWebFullscreen
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right")
                    .softIconButton()
                    .foregroundColor(isWebFullscreen
                        ? Color(red: 0.00, green: 0.51, blue: 0.98) : .primary)
            }
            .buttonStyle(.plain)
            .help(isWebFullscreen ? "退出网页全屏（⌘⇧F / Esc）" : "网页全屏铺满窗口（⌘⇧F）")

            Button("释放此页") { onRelease() }
                .pillButton()
                .fixedSize()
        }
        .padding(.leading, (isWebFullscreen && !isSystemFullscreen) ? trafficLightLeading : 10)
        .padding(.trailing, 10)
        .frame(height: (isWebFullscreen && !isSystemFullscreen) ? max(30, titleBarCenterY * 2) : 42)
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
        .onChange(of: session.activeTabID) { _ in
            addressDraft = session.currentURL
            isEditingURL = false
        }
        .onChange(of: session.focusURLRequestID) { _ in
            addressDraft = session.currentURL
            DispatchQueue.main.async {
                isEditingURL = true
            }
        }
        .onChange(of: isWebFullscreen) { full in
            if !full {
                showAccountPicker = false
            }
        }
        .onChange(of: isEditingURL) { editing in
            if !editing && !session.currentURL.isEmpty {
                addressDraft = session.currentURL
            }
        }
    }

    private func jumpTo(_ urlString: String, label: String) {
        if session.navigate(urlString) {
            addressDraft = session.currentURL
            isEditingURL = false
            onStatus("正在打开 \(label)")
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

// MARK: - 内置页多标签栏与新标签页
private struct SessionTabBarView: View {
    @ObservedObject var session: BrowserSession

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(session.tabs) { tab in
                        SessionTabItemView(
                            tab: tab,
                            isActive: tab.id == session.activeTabID,
                            canClose: session.tabs.count > 1 || !tab.isNewTabPage,
                            onSelect: { session.selectTab(tab.id) },
                            onClose: { session.closeTab(tab.id) }
                        )
                    }
                }
                .padding(.vertical, 3)
            }

            Button {
                session.newTab(focusAddressBar: true)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 24, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.gray.opacity(0.08)))
                    .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("新建标签页（⌘T）")
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(Color.gray.opacity(0.035))
        .overlay(
            Rectangle().fill(Color.gray.opacity(0.10)).frame(height: 0.8),
            alignment: .bottom
        )
    }
}

private struct SessionTabItemView: View {
    @ObservedObject var tab: BrowserTab
    let isActive: Bool
    let canClose: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            if tab.isLoading {
                ProgressView()
                    .scaleEffect(0.45)
                    .frame(width: 11, height: 11)
            } else {
                Image(systemName: tab.isNewTabPage ? "plus.square" : "globe")
                    .font(.system(size: 9.5))
                    .foregroundColor(isActive ? Color(red: 0.00, green: 0.42, blue: 0.88) : .secondary.opacity(0.8))
            }

            Text(tab.displayTitle)
                .font(.system(size: 10.5, weight: isActive ? .semibold : .regular))
                .foregroundColor(isActive ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 2)

            if canClose && (isActive || hovering) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 15, height: 15)
                        .background(Circle().fill(Color.gray.opacity(hovering ? 0.16 : 0.08)))
                }
                .buttonStyle(.plain)
                .help("关闭此标签页")
            }
        }
        .padding(.horizontal, 8)
        .frame(minWidth: 108, maxWidth: 190, minHeight: 22, maxHeight: 22)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isActive ? Color.white : (hovering ? Color.white.opacity(0.55) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isActive ? Color.blue.opacity(0.24) : Color.gray.opacity(hovering ? 0.18 : 0.0), lineWidth: 0.8)
        )
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onTapGesture { onSelect() }
        .onHover { hovering = $0 }
        .help(tab.currentURL.isEmpty ? tab.displayTitle : "\(tab.displayTitle)\n\(tab.currentURL)")
    }
}

private struct SessionSplitWorkspaceView: View {
    @ObservedObject var session: BrowserSession
    let accountTitle: String
    let onStatus: (String) -> Void

    @AppStorage("ui.museSidebarWidth") private var storedWidth: Double = 380
    @State private var dragStartWidth: CGFloat?

    private var clampedWidth: CGFloat {
        CGFloat(min(max(storedWidth, 280), 640))
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if session.isFindBarVisible {
                    FindInPageBar(session: session)
                }
                SessionTabContentView(session: session, accountTitle: accountTitle, onStatus: onStatus)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if session.isMuseSidebarOpen {
                PanelResizeHandle(
                    helpText: "拖动调整 Muse 侧边栏宽度（继续右拖收起，双击恢复默认）",
                    onDragChanged: { delta in
                        guard session.isMuseSidebarOpen else { return }
                        if dragStartWidth == nil {
                            dragStartWidth = clampedWidth
                        }
                        let base = dragStartWidth ?? clampedWidth
                        let raw = base - delta
                        if raw < 185 {
                            dragStartWidth = nil
                            withAnimation(.easeInOut(duration: 0.15)) {
                                session.isMuseSidebarOpen = false
                            }
                            onStatus("已收起 Muse 侧边栏，点工具栏「Muse」可重新展开")
                            return
                        }
                        storedWidth = Double(min(max(raw, 280), 640))
                    },
                    onDragEnded: {
                        dragStartWidth = nil
                    },
                    onDoubleClick: {
                        storedWidth = 380
                    }
                )
                .zIndex(2)

                MuseSidebarPanelView(session: session, onStatus: onStatus)
                    .frame(width: clampedWidth)
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PanelResizeHandle: View {
    let helpText: String
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void
    var onDoubleClick: (() -> Void)? = nil
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(Color.black.opacity(0.09))
            .frame(width: 0.8)
            .frame(maxHeight: .infinity)
            .overlay(
                ZStack {
                    if hovering {
                        Rectangle()
                            .fill(Color(red: 0.00, green: 0.51, blue: 0.98).opacity(0.65))
                            .frame(width: 2)
                            .frame(maxHeight: .infinity)
                    }
                    Color.clear
                }
                .frame(width: 8)
                .contentShape(Rectangle())
                .onHover { inside in
                    hovering = inside
                    if inside {
                        NSCursor.resizeLeftRight.push()
                    } else {
                        NSCursor.pop()
                    }
                }
                .onTapGesture(count: 2) {
                    onDoubleClick?()
                }
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            onDragChanged(value.translation.width)
                        }
                        .onEnded { _ in
                            onDragEnded()
                        }
                )
            )
            .onDisappear {
                if hovering {
                    hovering = false
                    NSCursor.pop()
                }
            }
            .help(helpText)
    }
}

private struct MuseSidebarPanelView: View {
    @ObservedObject var session: BrowserSession
    let onStatus: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Color(red: 0.00, green: 0.42, blue: 0.88))
                Text("Muse 侧边栏")
                    .font(.system(size: 11.5, weight: .semibold))
                if session.isMuseSidebarLoading {
                    ProgressView()
                        .scaleEffect(0.45)
                        .frame(width: 12, height: 12)
                }
                Spacer(minLength: 4)

                Button {
                    let target = session.currentURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !target.isEmpty else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(target, forType: .string)
                    onStatus("已复制左侧页面链接，可直接粘贴给 Muse")
                } label: {
                    Image(systemName: "link")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(session.currentURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(session.currentURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.35 : 1)
                .help("复制左侧当前网页链接（方便粘贴给 Muse）")

                Button {
                    session.goHomeMuseSidebar()
                } label: {
                    Image(systemName: "house")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("回到 muse.ai")

                Button {
                    session.expandMuseSidebarToMainTab()
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("放大到主标签页打开（并收起侧边栏）")

                Button {
                    session.reloadMuseSidebar()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("刷新 Muse 侧边栏")

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        session.isMuseSidebarOpen = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("收起 Muse 侧边栏")
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(Color.white.opacity(0.92))
            .overlay(
                Rectangle().fill(Color.gray.opacity(0.12)).frame(height: 0.8),
                alignment: .bottom
            )

            IsolatedBrowserView(session: session, webView: session.ensureMuseSidebarWebView())
                .id("muse_sidebar_\(session.email)")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(NSColor.windowBackgroundColor))
    }
}

private struct FindInPageBar: View {
    @ObservedObject var session: BrowserSession
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)

            TextField("在页面中查找…", text: $session.findQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .frame(minWidth: 160, maxWidth: 260)
                .focused($isFocused)
                .onSubmit {
                    session.performFind(backwards: false)
                }

            if !session.findStatusText.isEmpty {
                Text(session.findStatusText)
                    .font(.system(size: 10))
                    .foregroundColor(.red.opacity(0.85))
                    .fixedSize()
            }

            Button {
                session.findMatchCase.toggle()
                if !session.findQuery.isEmpty {
                    session.performFind(backwards: false)
                }
            } label: {
                Text("Aa")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(session.findMatchCase ? Color(red: 0.00, green: 0.42, blue: 0.88) : .secondary)
                    .padding(.horizontal, 5)
                    .frame(height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(session.findMatchCase ? Color.blue.opacity(0.12) : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .help("区分大小写")

            Button {
                session.performFind(backwards: true)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.findQuery.isEmpty)
            .help("上一个匹配")

            Button {
                session.performFind(backwards: false)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.findQuery.isEmpty)
            .help("下一个匹配（Enter）")

            Spacer(minLength: 4)

            Button {
                session.closeFindBar()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭查找条（Esc）")
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Color.white.opacity(0.95))
        .overlay(
            Rectangle().fill(Color.gray.opacity(0.14)).frame(height: 0.8),
            alignment: .bottom
        )
        .onAppear {
            DispatchQueue.main.async {
                isFocused = true
            }
        }
        .onChange(of: session.focusFindRequestID) { _ in
            DispatchQueue.main.async {
                isFocused = true
            }
        }
        .onChange(of: session.findQuery) { newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                session.findStatusText = ""
            }
        }
    }
}

private struct SessionTabContentView: View {
    @ObservedObject var session: BrowserSession
    let accountTitle: String
    let onStatus: (String) -> Void

    var body: some View {
        let currentTab = session.activeTab
        TabHostWrapper(session: session, tab: currentTab, accountTitle: accountTitle, onStatus: onStatus)
            .id(currentTab.id)
    }
}

private struct TabHostWrapper: View {
    let session: BrowserSession
    @ObservedObject var tab: BrowserTab
    let accountTitle: String
    let onStatus: (String) -> Void

    var body: some View {
        if tab.isNewTabPage {
            NewTabLandingView(accountTitle: accountTitle, isBlank: session.isBlank) { url, label in
                if session.navigate(url, in: tab) {
                    onStatus("正在打开 \(label)")
                }
            }
        } else {
            IsolatedBrowserView(session: session, webView: tab.webView)
        }
    }
}

private struct NewTabLandingView: View {
    let accountTitle: String
    let isBlank: Bool
    let onOpenSite: (String, String) -> Void

    private let shortcuts: [(label: String, subtitle: String, url: String, color: Color)] = [
        ("Muse", "muse.ai", "https://muse.ai/", Color(red: 0.00, green: 0.42, blue: 0.88)),
        ("Gemini", "gemini.google.com", "https://gemini.google.com/app", Color(red: 0.43, green: 0.28, blue: 0.85)),
        ("Antigravity", "antigravity.google.com", "https://antigravity.google.com/", Color(red: 0.20, green: 0.56, blue: 0.48)),
        ("163 邮箱", "mail.163.com", "https://mail.163.com/", Color(red: 0.78, green: 0.22, blue: 0.22)),
        ("Gmail", "mail.google.com", "https://mail.google.com/", Color(red: 0.82, green: 0.30, blue: 0.25)),
        ("Outlook", "outlook.live.com", "https://outlook.live.com/mail/", Color(red: 0.00, green: 0.47, blue: 0.83)),
        ("IP 检测", "ip.net.coffee", "https://ip.net.coffee/ip/", Color(red: 0.06, green: 0.56, blue: 0.50))
    ]

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Image(systemName: "plus.square.on.square")
                    .font(.system(size: 26, weight: .light))
                    .foregroundColor(Color(red: 0.00, green: 0.51, blue: 0.98).opacity(0.65))
                Text("新标签页 · \(accountTitle)")
                    .font(.system(size: 14, weight: .semibold))
                Text(isBlank
                    ? "当前为空白隔离环境，可在上方输入网址或点击常用站点"
                    : "与当前账号共享隔离环境与 Cookie，可在上方输入网址或点击常用站点")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            LazyVGrid(columns: [GridItem(.fixed(160)), GridItem(.fixed(160)), GridItem(.fixed(160))], spacing: 10) {
                ForEach(shortcuts, id: \.url) { item in
                    Button {
                        onOpenSite(item.url, item.label)
                    } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(item.color.opacity(0.16))
                                .frame(width: 28, height: 28)
                                .overlay(
                                    Text(String(item.label.prefix(1)))
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(item.color)
                                )
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.label)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                Text(item.subtitle)
                                    .font(.system(size: 9))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.85)))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.gray.opacity(0.14), lineWidth: 0.8))
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
    }
}

// MARK: - 内置页左上角快捷账号切换弹层
private struct AccountSwitcherPopover: View {
    let accounts: [Account]
    let activeKey: String
    let openSessionKeys: Set<String>
    let quotas: [String: QuotaInfo]
    @Binding var sourceFilter: String?
    let sourceFilterOptions: [SourceFilterOption]
    let onSelect: (Account) -> Void

    @State private var query = ""

    private var effectiveSourceFilter: String? {
        guard let cur = sourceFilter else { return nil }
        return sourceFilterOptions.contains(where: { $0.key == cur }) ? cur : nil
    }

    private var filtered: [Account] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return accounts.filter { acc in
            let cb = acc.createdBy.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchSource: Bool = {
                guard let sf = effectiveSourceFilter else { return true }
                if acc.type == "blank" { return false }
                return sf == sourceNoneKey ? cb.isEmpty : (cb == sf)
            }()
            guard matchSource else { return false }
            guard !q.isEmpty else { return true }
            return acc.name.localizedCaseInsensitiveContains(q)
                || acc.email.localizedCaseInsensitiveContains(q)
                || acc.createdBy.localizedCaseInsensitiveContains(q)
                || acc.siteEnum.displayName.localizedCaseInsensitiveContains(q)
        }
    }

    private var openAccounts: [Account] {
        filtered.filter { openSessionKeys.contains($0.email) }
    }

    private var otherAccounts: [Account] {
        filtered.filter { !openSessionKeys.contains($0.email) }
    }

    private var groupedOtherAccounts: [(id: String, title: String, items: [Account])] {
        if effectiveSourceFilter != nil {
            return otherAccounts.isEmpty ? [] : [(id: "__filtered__", title: "未打开 (\(otherAccounts.count))", items: otherAccounts)]
        }
        var bySource: [String: [Account]] = [:]
        var noSource: [Account] = []
        var blanks: [Account] = []
        for acc in otherAccounts {
            if acc.type == "blank" {
                blanks.append(acc)
            } else {
                let cb = acc.createdBy.trimmingCharacters(in: .whitespacesAndNewlines)
                if cb.isEmpty {
                    noSource.append(acc)
                } else {
                    bySource[cb, default: []].append(acc)
                }
            }
        }
        var groups: [(id: String, title: String, items: [Account])] = []
        for key in bySource.keys.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            let items = bySource[key] ?? []
            groups.append((id: "src:\(key)", title: "\(key) (\(items.count))", items: items))
        }
        if !noSource.isEmpty {
            groups.append((id: sourceNoneKey, title: "无来源 (\(noSource.count))", items: noSource))
        }
        if !blanks.isEmpty {
            groups.append((id: "__blank__", title: "空白隔离页 (\(blanks.count))", items: blanks))
        }
        return groups
    }

    private var listHeight: CGFloat {
        let rows = filtered.count
        if rows == 0 { return 90 }
        let headerCount = (openAccounts.isEmpty ? 0 : 1) + groupedOtherAccounts.count
        let est = CGFloat(rows) * 46 + CGFloat(headerCount) * 24 + 14
        return min(max(est, 90), 420)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField("搜索备注、邮箱、来源或站点", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.gray.opacity(0.08)))
            .padding(.horizontal, 10)
            .padding(.top, 10)

            if !sourceFilterOptions.isEmpty || effectiveSourceFilter != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        sourceChip(
                            label: "全部",
                            count: accounts.count,
                            selected: effectiveSourceFilter == nil,
                            icon: nil
                        ) {
                            sourceFilter = nil
                        }
                        ForEach(sourceFilterOptions) { opt in
                            sourceChip(
                                label: opt.label,
                                count: opt.count,
                                selected: effectiveSourceFilter == opt.key,
                                icon: opt.key == sourceNoneKey ? nil : "desktopcomputer"
                            ) {
                                sourceFilter = (effectiveSourceFilter == opt.key) ? nil : opt.key
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if !openAccounts.isEmpty {
                        sectionHeader("已打开 (\(openAccounts.count))")
                        ForEach(openAccounts) { acc in
                            AccountSwitcherRow(
                                acc: acc,
                                isCurrent: acc.email == activeKey,
                                isOpen: true,
                                quota: quotas[acc.email],
                                onTap: { onSelect(acc) }
                            )
                        }
                    }
                    ForEach(groupedOtherAccounts, id: \.id) { group in
                        sectionHeader(group.title, icon: (group.id.hasPrefix("src:") ? "desktopcomputer" : nil))
                        ForEach(group.items) { acc in
                            AccountSwitcherRow(
                                acc: acc,
                                isCurrent: acc.email == activeKey,
                                isOpen: false,
                                quota: quotas[acc.email],
                                onTap: { onSelect(acc) }
                            )
                        }
                    }
                    if filtered.isEmpty {
                        Text("未找到匹配的账号")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
            .frame(height: listHeight)
        }
        .frame(width: 340)
    }

    private func sourceChip(label: String, count: Int, selected: Bool, icon: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: 8.5))
                }
                Text("\(label) \(count)")
                    .font(.system(size: 10, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundColor(selected ? Color(red: 0.00, green: 0.42, blue: 0.88) : .secondary)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(
                Capsule()
                    .fill(selected ? Color.blue.opacity(0.12) : Color.gray.opacity(0.08))
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func sectionHeader(_ text: String, icon: String? = nil) -> some View {
        HStack(spacing: 4) {
            if let icon = icon {
                Image(systemName: icon)
                    .font(.system(size: 8.5))
                    .foregroundColor(.secondary.opacity(0.8))
            }
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 6)
        .padding(.top, 5)
        .padding(.bottom, 1)
    }
}

private struct AccountSwitcherRow: View {
    let acc: Account
    let isCurrent: Bool
    let isOpen: Bool
    let quota: QuotaInfo?
    let onTap: () -> Void

    @State private var hovering = false

    private var canOpenDirectly: Bool {
        isOpen || acc.type == "cookie" || acc.type == "blank"
    }

    private var displayTitle: String {
        if acc.type == "blank" {
            return acc.name.isEmpty ? "空白隔离页" : acc.name
        }
        return acc.name.isEmpty ? acc.email : acc.name
    }

    private var sourceLabel: String {
        acc.createdBy.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isOpen ? Color(red: 0.12, green: 0.78, blue: 0.45) : Color.gray.opacity(0.32))
                    .frame(width: 6, height: 6)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(displayTitle)
                            .font(.system(size: 11.5, weight: isCurrent ? .semibold : .medium))
                            .foregroundColor(isCurrent ? Color(red: 0.00, green: 0.42, blue: 0.88) : (canOpenDirectly ? .primary : .secondary))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if acc.type != "blank" {
                            Text(acc.siteEnum.displayName)
                                .font(.system(size: 8.5, weight: .medium))
                                .foregroundColor(acc.siteEnum.badgeColor)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(acc.siteEnum.badgeColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                                .fixedSize()
                        } else {
                            Text("空白")
                                .font(.system(size: 8.5, weight: .medium))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.gray.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                                .fixedSize()
                        }
                        if acc.type != "blank", !sourceLabel.isEmpty {
                            Spacer(minLength: 4)
                            HStack(spacing: 2.5) {
                                Image(systemName: "desktopcomputer")
                                    .font(.system(size: 7.5))
                                    .foregroundColor(.secondary.opacity(0.75))
                                Text(sourceLabel)
                                    .font(.system(size: 8.5))
                                    .foregroundColor(.secondary.opacity(0.85))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .help("创建来源：\(sourceLabel)")
                        }
                    }
                    HStack(spacing: 5) {
                        if !acc.name.isEmpty || acc.type == "blank" {
                            Text(acc.email)
                                .font(.system(size: 9.5))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if !canOpenDirectly {
                            Text("无 Cookie")
                                .font(.system(size: 9))
                                .foregroundColor(.orange)
                        } else if let q = quota, let rem = q.remainingTokensLabel {
                            Text(rem)
                                .font(.system(size: 9))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 4)

                if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color(red: 0.00, green: 0.42, blue: 0.88))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isCurrent ? Color.blue.opacity(0.09) : (hovering ? Color.gray.opacity(0.08) : Color.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - 隔离页 Cookie 管理面板（查看 / 筛选 / 导入 / 导出 / 增删改 / 清空）
private enum CookieFilterMode: String, CaseIterable {
    case all = "全部"
    case config = "配置域名"
    case domain = "按域名"
}

struct CookieManagerView: View {
    @ObservedObject var vm: VM
    @ObservedObject var session: BrowserSession
    let title: String
    @Environment(\.presentationMode) private var presentationMode

    @State private var cookies: [IsolatedCookie] = []
    @State private var loading = false
    @State private var filterMode: CookieFilterMode = .all
    @State private var selectedDomain: String = ""
    @State private var searchText: String = ""
    @State private var domainsDraft: String = ""
    @State private var localStatus: String = ""

    @State private var showPasteSheet = false
    @State private var editorTarget: CookieEditorPayload?
    @State private var confirmClear: CookieClearTarget?

    private struct CookieEditorPayload: Identifiable {
        let id = UUID()
        let original: IsolatedCookie?
        let defaultDomain: String
    }

    private enum CookieClearTarget: Identifiable {
        case singleDomain(String, Int)
        case filtered(Int)
        case all(Int)

        var id: String {
            switch self {
            case .singleDomain(let d, _): return "dom:\(d)"
            case .filtered: return "filtered"
            case .all: return "all"
            }
        }
    }

    private var currentHost: String? {
        guard let url = URL(string: session.currentURL),
              let h = url.host?.lowercased(), !h.isEmpty else { return nil }
        return h
    }

    private var allDomains: [String] {
        Array(Set(cookies.map { $0.normalizedDomain })).sorted()
    }

    private var activeConfigPatterns: [String] {
        let draft = domainsDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = IsolatedCookie.normalizeDomainPatterns(draft.isEmpty ? vm.cookieDomains.joined(separator: ",") : draft)
        return parsed.isEmpty ? vm.cookieDomains : parsed
    }

    private var filteredCookies: [IsolatedCookie] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cookies.filter { c in
            switch filterMode {
            case .all:
                break
            case .config:
                if !IsolatedCookie.matchesDomain(c.domain, patterns: activeConfigPatterns) { return false }
            case .domain:
                if !selectedDomain.isEmpty && !IsolatedCookie.matchesDomain(c.domain, patterns: [selectedDomain]) {
                    return false
                }
            }
            if !q.isEmpty {
                return c.name.lowercased().contains(q)
                    || c.domain.lowercased().contains(q)
                    || c.value.lowercased().contains(q)
            }
            return true
        }
        .sorted {
            if $0.normalizedDomain != $1.normalizedDomain {
                return $0.normalizedDomain < $1.normalizedDomain
            }
            return $0.name.lowercased() < $1.name.lowercased()
        }
    }

    private var groupedCookies: [(domain: String, items: [IsolatedCookie])] {
        let dict = Dictionary(grouping: filteredCookies, by: { $0.normalizedDomain })
        return dict.keys.sorted().map { ($0, dict[$0] ?? []) }
    }

    private var isFiltered: Bool {
        filterMode != .all || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            headerBar
            filterBar
            if filterMode == .config {
                domainConfigBar
            }
            cookieListView
            footerBar
            if !localStatus.isEmpty {
                Text(localStatus)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(14)
        .frame(width: 720, height: 560)
        .onAppear {
            domainsDraft = vm.cookieDomains.joined(separator: ", ")
            reloadCookies()
        }
        .sheet(isPresented: $showPasteSheet) {
            PasteCookieSheet(defaultDomain: currentHost ?? "muse.ai") { parsed in
                injectCookies(parsed, sourceLabel: "粘贴 JSON")
            }
        }
        .sheet(item: $editorTarget) { payload in
            CookieEditorSheet(original: payload.original, defaultDomain: payload.defaultDomain) { updated in
                saveEditedCookie(original: payload.original, updated: updated)
            }
        }
        .alert(item: $confirmClear) { target in
            switch target {
            case .singleDomain(let d, let cnt):
                return Alert(
                    title: Text("清空域名 Cookie"),
                    message: Text("确定删除「\(d)」下的 \(cnt) 条 Cookie 吗？"),
                    primaryButton: .destructive(Text("清空")) {
                        clearByDomain(d)
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            case .filtered(let cnt):
                return Alert(
                    title: Text("清空当前筛选 Cookie"),
                    message: Text("确定删除当前筛选出的 \(cnt) 条 Cookie 吗？"),
                    primaryButton: .destructive(Text("清空")) {
                        clearFiltered()
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            case .all(let cnt):
                return Alert(
                    title: Text("清空全部 Cookie"),
                    message: Text("确定清空当前隔离页的全部 \(cnt) 条 Cookie 吗？清空后相关网站将退出登录。"),
                    primaryButton: .destructive(Text("全部清空")) {
                        clearAll()
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("Cookie 管理 · \(title)")
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(1)
            Text("共 \(cookies.count) 条 · 筛选 \(filteredCookies.count) 条 · \(allDomains.count) 个域名")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.blue.opacity(0.07), in: Capsule())
            if session.isBlank {
                Text("临时隔离（不自动落盘）")
                    .font(.system(size: 9.5))
                    .foregroundColor(Color(red: 0.72, green: 0.44, blue: 0.08))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.10), in: Capsule())
            }
            Spacer()
            Button("刷新") { reloadCookies() }
                .pillButton()
                .disabled(loading)
            Button("关闭") { presentationMode.wrappedValue.dismiss() }
                .pillButton()
        }
    }

    private var filterBar: some View {
        HStack(spacing: 7) {
            HStack(spacing: 4) {
                ForEach(CookieFilterMode.allCases, id: \.self) { mode in
                    Button(mode.rawValue) {
                        filterMode = mode
                        if mode == .domain && selectedDomain.isEmpty {
                            selectedDomain = currentHost ?? allDomains.first ?? ""
                        }
                    }
                    .pillButton(primary: filterMode == mode)
                }
            }

            if filterMode == .domain {
                Picker("", selection: $selectedDomain) {
                    Text("全部域名").tag("")
                    ForEach(allDomains, id: \.self) { d in
                        Text(d).tag(d)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 190)
            }

            if let host = currentHost {
                Button("当前域") {
                    filterMode = .domain
                    selectedDomain = host
                }
                .pillButton()
                .help("筛选当前页面域名: \(host)")
            }

            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                TextField("搜索域名 / 名称 / 值", text: $searchText)
                    .softField()
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var domainConfigBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("配置域名（逗号分隔，* 为全部）")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
                Button("Muse") {
                    domainsDraft = EgoSyncTarget.muse.defaultDomainsText
                    saveConfigDomains()
                }
                .font(.system(size: 9.5)).buttonStyle(.plain)
                .foregroundColor(Color(red: 0.00, green: 0.51, blue: 0.98))
                Button("Gemini") {
                    domainsDraft = EgoSyncTarget.gemini.defaultDomainsText
                    saveConfigDomains()
                }
                .font(.system(size: 9.5)).buttonStyle(.plain)
                .foregroundColor(AccountSite.google.badgeColor)
                Button("AGY") {
                    domainsDraft = EgoSyncTarget.antigravity.defaultDomainsText
                    saveConfigDomains()
                }
                .font(.system(size: 9.5)).buttonStyle(.plain)
                .foregroundColor(Color(red: 0.06, green: 0.56, blue: 0.50))
                Button("Mail") {
                    domainsDraft = "163.com, 126.com, qq.com, live.com, outlook.com, icloud.com, google.com"
                    saveConfigDomains()
                }
                .font(.system(size: 9.5)).buttonStyle(.plain)
                .foregroundColor(Color(red: 0.00, green: 0.51, blue: 0.98))
                Button("全部") {
                    domainsDraft = "*"
                    saveConfigDomains()
                }
                .font(.system(size: 9.5)).buttonStyle(.plain)
                .foregroundColor(Color(red: 0.00, green: 0.51, blue: 0.98))
            }
            HStack(spacing: 5) {
                TextField("如 google.com, outlook.com 或 *", text: $domainsDraft)
                    .softField()
                    .onSubmit { saveConfigDomains() }
                Button("保存为全局配置") { saveConfigDomains() }
                    .pillButton()
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.06)))
    }

    private var cookieListView: some View {
        Group {
            if loading && cookies.isEmpty {
                ProgressView("正在读取当前隔离页 Cookie...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if groupedCookies.isEmpty {
                VStack(spacing: 6) {
                    Text(cookies.isEmpty ? "当前隔离页暂无 Cookie" : "没有符合筛选条件的 Cookie")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                    if isFiltered && !cookies.isEmpty {
                        Button("重置筛选") {
                            filterMode = .all
                            searchText = ""
                            selectedDomain = ""
                        }
                        .pillButton()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(groupedCookies, id: \.domain) { group in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(group.domain)
                                        .font(.system(size: 11, weight: .semibold))
                                    Text("\(group.items.count) 条")
                                        .font(.system(size: 9.5))
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Button("导出此域") {
                                        exportCookieList(group.items, suggestedName: "\(group.domain).txt")
                                    }
                                    .font(.system(size: 9.5)).buttonStyle(.plain)
                                    .foregroundColor(Color(red: 0.00, green: 0.42, blue: 0.88))
                                    Button("清空此域") {
                                        confirmClear = .singleDomain(group.domain, group.items.count)
                                    }
                                    .font(.system(size: 9.5)).buttonStyle(.plain)
                                    .foregroundColor(Color(red: 0.85, green: 0.22, blue: 0.18))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.blue.opacity(0.06)))

                                ForEach(group.items) { c in
                                    cookieRow(c)
                                }
                            }
                        }
                    }
                    .padding(4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.gray.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.gray.opacity(0.14), lineWidth: 0.8))
    }

    private func cookieRow(_ c: IsolatedCookie) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(c.name)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                    Text(c.path)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(.secondary)
                    if c.httpOnly {
                        cookieBadge("HttpOnly", color: .purple)
                    }
                    if c.secure {
                        cookieBadge("Secure", color: .green)
                    }
                    if let ss = c.sameSite, !ss.isEmpty {
                        cookieBadge(ss, color: .blue)
                    }
                    Text(expiryLabel(c.expires))
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                }
                Text(c.value)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                Button("复制") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(c.value, forType: .string)
                    localStatus = "已复制 \(c.name) 的值"
                }
                .pillButton()
                Button("编辑") {
                    editorTarget = CookieEditorPayload(original: c, defaultDomain: c.domain)
                }
                .pillButton()
                Button("删除") {
                    deleteSingle(c)
                }
                .destructiveButton()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.10), lineWidth: 0.6))
    }

    private func cookieBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 8.5, weight: .medium))
            .foregroundColor(color.opacity(0.9))
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 3))
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            Button("导入文件") { importFromFile() }
                .pillButton()
            Button("粘贴 JSON") { showPasteSheet = true }
                .pillButton()
            Button("新增") {
                let d = !selectedDomain.isEmpty ? selectedDomain : (currentHost ?? "muse.ai")
                editorTarget = CookieEditorPayload(original: nil, defaultDomain: d)
            }
            .pillButton()

            Spacer()

            if isFiltered {
                Button("清空筛选 (\(filteredCookies.count))") {
                    confirmClear = .filtered(filteredCookies.count)
                }
                .destructiveButton()
                .disabled(filteredCookies.isEmpty)
            }
            Button("清空全部") {
                confirmClear = .all(cookies.count)
            }
            .destructiveButton()
            .disabled(cookies.isEmpty)

            if isFiltered {
                Button("导出筛选 (\(filteredCookies.count))") {
                    let suffix = filterMode == .domain && !selectedDomain.isEmpty ? selectedDomain : "filtered"
                    exportCookieList(filteredCookies, suggestedName: "\(safeFilename(title))_\(suffix).txt")
                }
                .pillButton()
                .disabled(filteredCookies.isEmpty)
            }
            Button("导出全部 (\(cookies.count))") {
                exportCookieList(cookies, suggestedName: "\(safeFilename(title)).txt")
            }
            .pillButton(primary: true)
            .disabled(cookies.isEmpty)
        }
    }

    private func expiryLabel(_ exp: Double) -> String {
        guard exp > 0 else { return "会话" }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df.string(from: Date(timeIntervalSince1970: exp))
    }

    private func safeFilename(_ raw: String) -> String {
        let s = raw.map { ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") ? $0 : "_" }
            .reduce("") { $0 + String($1) }
        return s.isEmpty ? "cookies" : s
    }

    private func reloadCookies() {
        loading = true
        session.exportCookies { list in
            self.cookies = list
            self.loading = false
            self.vm.cookieRevision += 1
        }
    }

    private func saveConfigDomains() {
        let raw = domainsDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            localStatus = "请至少填写一个域名，或填 * 表示全部域名"
            return
        }
        vm.saveCookieDomains(raw) { ok, ds, err in
            if ok, let ds = ds {
                domainsDraft = ds.joined(separator: ", ")
                localStatus = "已保存全局配置域名：\(domainsDraft)"
            } else {
                localStatus = err ?? "保存失败"
            }
        }
    }

    private func injectCookies(_ list: [IsolatedCookie], sourceLabel: String) {
        guard !list.isEmpty else {
            localStatus = "\(sourceLabel)：未找到有效 Cookie"
            return
        }
        session.injectCookies(list) { ok, fail in
            let msg = fail > 0
                ? "已从\(sourceLabel)注入 \(ok) 条 Cookie（失败 \(fail) 条），刷新页面即可生效"
                : "已从\(sourceLabel)注入 \(ok) 条 Cookie，刷新页面即可生效"
            self.localStatus = msg
            self.vm.status = msg
            self.reloadCookies()
        }
    }

    private func importFromFile() {
        let panel = NSOpenPanel()
        panel.title = "选择要注入当前隔离页的 Cookie 文件"
        panel.prompt = "导入并注入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText, .json]
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            guard let raw = try? String(contentsOf: url, encoding: .utf8) else {
                self.localStatus = "读取文件失败：\(url.lastPathComponent)"
                return
            }
            guard let parsed = IsolatedCookie.parseJSON(raw, defaultDomain: currentHost ?? "muse.ai") else {
                self.localStatus = "解析失败：文件中未找到合法 JSON Cookie 数组"
                return
            }
            self.injectCookies(parsed, sourceLabel: url.lastPathComponent)
        }
    }

    private func saveEditedCookie(original: IsolatedCookie?, updated: IsolatedCookie) {
        let doInject = {
            self.session.injectCookies([updated]) { ok, fail in
                if ok > 0 {
                    self.localStatus = "已保存 Cookie：\(updated.name)"
                } else {
                    self.localStatus = "保存失败（请检查域名或属性格式，fail=\(fail)）"
                }
                self.reloadCookies()
            }
        }
        if let orig = original, orig.id != updated.id {
            session.deleteCookie(orig) { doInject() }
        } else {
            doInject()
        }
    }

    private func deleteSingle(_ c: IsolatedCookie) {
        session.deleteCookie(c) {
            self.localStatus = "已删除 Cookie：\(c.name)"
            self.reloadCookies()
        }
    }

    private func clearByDomain(_ domain: String) {
        session.deleteCookies(matching: { IsolatedCookie.matchesDomain($0.domain, patterns: [domain]) }) { cnt in
            let msg = "已清空 \(domain) 下的 \(cnt) 条 Cookie"
            self.localStatus = msg
            self.vm.status = msg
            self.reloadCookies()
        }
    }

    private func clearFiltered() {
        let keys = Set(filteredCookies.map { $0.id })
        session.deleteCookies(matching: { keys.contains($0.id) }) { cnt in
            let msg = "已清空筛选出的 \(cnt) 条 Cookie"
            self.localStatus = msg
            self.vm.status = msg
            self.reloadCookies()
        }
    }

    private func clearAll() {
        session.deleteCookies(matching: { _ in true }) { cnt in
            let msg = "已清空当前隔离页的全部 \(cnt) 条 Cookie"
            self.localStatus = msg
            self.vm.status = msg
            self.reloadCookies()
        }
    }

    private func exportCookieList(_ list: [IsolatedCookie], suggestedName: String) {
        let panel = NSSavePanel()
        panel.title = "导出 Cookie 文件"
        panel.prompt = "导出"
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            do {
                try IsolatedCookie.serialize(list).write(to: url, atomically: true, encoding: .utf8)
                let msg = "已导出 \(list.count) 条 Cookie 到 \(url.lastPathComponent)"
                self.localStatus = msg
                self.vm.status = msg
            } catch {
                self.localStatus = "导出失败：\(error.localizedDescription)"
            }
        }
    }
}

private struct PasteCookieSheet: View {
    let defaultDomain: String
    let onImport: ([IsolatedCookie]) -> Void
    @Environment(\.presentationMode) private var presentationMode
    @State private var rawText = ""
    @State private var errorMsg: String?

    private var previewCount: Int? {
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return IsolatedCookie.parseJSON(rawText, defaultDomain: defaultDomain)?.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("粘贴 Cookie JSON 注入当前隔离页")
                .font(.system(size: 13, weight: .semibold))
            Text("支持标准 CDP / 本软件导出格式以及 Chrome 插件导出格式（含 expirationDate）。")
                .font(.system(size: 10))
                .foregroundColor(.secondary)

            TextEditor(text: $rawText)
                .font(.system(size: 10.5, design: .monospaced))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.gray.opacity(0.22), lineWidth: 0.8))

            HStack(spacing: 8) {
                if let err = errorMsg {
                    Text(err)
                        .font(.system(size: 10))
                        .foregroundColor(Color(red: 0.85, green: 0.22, blue: 0.18))
                } else if let cnt = previewCount {
                    Text("检测到 \(cnt) 条有效 Cookie")
                        .font(.system(size: 10))
                        .foregroundColor(Color(red: 0.00, green: 0.42, blue: 0.88))
                } else if !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("未检测到合法 JSON 数组")
                        .font(.system(size: 10))
                        .foregroundColor(Color(red: 0.85, green: 0.22, blue: 0.18))
                }
                Spacer()
                Button("取消") { presentationMode.wrappedValue.dismiss() }
                    .pillButton()
                Button("注入当前隔离页") {
                    guard let parsed = IsolatedCookie.parseJSON(rawText, defaultDomain: defaultDomain) else {
                        errorMsg = "JSON 解析失败，请检查格式"
                        return
                    }
                    guard !parsed.isEmpty else {
                        errorMsg = "没有可用的未过期 Cookie"
                        return
                    }
                    onImport(parsed)
                    presentationMode.wrappedValue.dismiss()
                }
                .pillButton(primary: true)
                .disabled((previewCount ?? 0) == 0)
            }
        }
        .padding(14)
        .frame(width: 520, height: 380)
    }
}

private struct CookieEditorSheet: View {
    let original: IsolatedCookie?
    let defaultDomain: String
    let onSave: (IsolatedCookie) -> Void
    @Environment(\.presentationMode) private var presentationMode

    @State private var name = ""
    @State private var value = ""
    @State private var domain = ""
    @State private var path = "/"
    @State private var isSession = false
    @State private var expiresDays = "30"
    @State private var httpOnly = false
    @State private var secure = true
    @State private var sameSite = "Lax"
    @State private var errorMsg: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(original == nil ? "新增 Cookie" : "编辑 Cookie")
                .font(.system(size: 13, weight: .semibold))

            VStack(alignment: .leading, spacing: 3) {
                Text("名称 (name)").font(.system(size: 10)).foregroundColor(.secondary)
                TextField("例如 SID", text: $name).softField()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("值 (value)").font(.system(size: 10)).foregroundColor(.secondary)
                TextField("Cookie 值", text: $value).softField()
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("域名 (domain)").font(.system(size: 10)).foregroundColor(.secondary)
                    TextField("例如 .google.com", text: $domain).softField()
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("路径 (path)").font(.system(size: 10)).foregroundColor(.secondary)
                    TextField("/", text: $path).softField().frame(width: 110)
                }
            }
            HStack(spacing: 12) {
                Toggle("HttpOnly", isOn: $httpOnly).font(.system(size: 11))
                Toggle("Secure", isOn: $secure).font(.system(size: 11))
                Picker("SameSite", selection: $sameSite) {
                    Text("默认").tag("")
                    Text("Lax").tag("Lax")
                    Text("Strict").tag("Strict")
                    Text("None").tag("None")
                }
                .font(.system(size: 11))
                .frame(width: 140)
            }
            HStack(spacing: 8) {
                Toggle("会话 Cookie（无过期时间）", isOn: $isSession).font(.system(size: 11))
                if !isSession {
                    Text("有效天数").font(.system(size: 10)).foregroundColor(.secondary)
                    TextField("30", text: $expiresDays).softField().frame(width: 60)
                }
            }

            if let err = errorMsg {
                Text(err)
                    .font(.system(size: 10))
                    .foregroundColor(Color(red: 0.85, green: 0.22, blue: 0.18))
            }

            Spacer(minLength: 2)
            HStack(spacing: 6) {
                Spacer()
                Button("取消") { presentationMode.wrappedValue.dismiss() }.pillButton()
                Button("保存并注入") { submit() }.pillButton(primary: true)
            }
        }
        .padding(14)
        .frame(width: 440, height: 340)
        .onAppear {
            if let orig = original {
                name = orig.name
                value = orig.value
                domain = orig.domain
                path = orig.path
                httpOnly = orig.httpOnly
                secure = orig.secure
                sameSite = orig.sameSite ?? ""
                if orig.expires > 0 {
                    isSession = false
                    let days = max(1, Int(ceil((orig.expires - Date().timeIntervalSince1970) / 86400.0)))
                    expiresDays = String(days)
                } else {
                    isSession = true
                }
            } else {
                domain = defaultDomain
            }
        }
    }

    private func submit() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMsg = "Cookie 名称不能为空"
            return
        }
        guard !trimmedDomain.isEmpty else {
            errorMsg = "域名不能为空"
            return
        }
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let exp: Double
        if isSession {
            exp = -1
        } else {
            let days = Double(expiresDays.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 30
            exp = Date().timeIntervalSince1970 + max(0.01, days) * 86400.0
        }
        let cookie = IsolatedCookie(
            name: trimmedName,
            value: value,
            domain: trimmedDomain,
            path: trimmedPath.isEmpty ? "/" : trimmedPath,
            expires: exp,
            secure: secure,
            httpOnly: httpOnly,
            sameSite: sameSite.isEmpty ? nil : sameSite
        )
        onSave(cookie)
        presentationMode.wrappedValue.dismiss()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        MihomoSidecarManager.shared.stop()
    }
}

@main
struct ShanghaoqiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var shortcutState = BuiltInShortcutState.shared

    var body: some Scene {
        WindowGroup { ContentView() }
            .windowStyle(.hiddenTitleBar)
            .commands {
                CommandGroup(after: .appInfo) {
                    Button("检查更新…") {
                        MacUpdater.shared.openDialog()
                    }
                    Divider()
                    Button("打开数据目录") {
                        NSWorkspace.shared.open(AppPaths.dataDir)
                    }
                }
                CommandMenu("账号") {
                    Button("刷新全部额度") {
                        shortcutState.onRefreshAllQuotas?()
                    }
                    Button("导入 txt…") {
                        shortcutState.onImportTxt?()
                    }
                    Divider()
                    Button("打开数据目录") {
                        NSWorkspace.shared.open(AppPaths.dataDir)
                    }
                }
                CommandMenu("内置页") {
                    Button("新建标签页") {
                        shortcutState.newTabInActiveSession()
                    }
                    .keyboardShortcut("t", modifiers: .command)
                    .disabled(!shortcutState.canNewTab)

                    Button("新建空白页") {
                        shortcutState.newBlankPage()
                    }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(shortcutState.isPopupFocused)

                    Button("定位地址栏") {
                        shortcutState.focusAddressBarInActiveSession()
                    }
                    .keyboardShortcut("l", modifiers: .command)
                    .disabled(!shortcutState.canControlMainSession)

                    Button("页面内查找…") {
                        shortcutState.toggleFindBarInActiveSession()
                    }
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(!shortcutState.canControlMainSession)

                    Divider()

                    Button("刷新当前页") {
                        shortcutState.reloadActivePage(force: false)
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!shortcutState.canReloadActivePage)

                    Button("强制刷新当前页") {
                        shortcutState.reloadActivePage(force: true)
                    }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(!shortcutState.canReloadActivePage)

                    Divider()

                    Button("放大") {
                        shortcutState.adjustZoom(delta: 0.1)
                    }
                    .keyboardShortcut("=", modifiers: .command)
                    .disabled(!shortcutState.canZoomActivePage)

                    Button("缩小") {
                        shortcutState.adjustZoom(delta: -0.1)
                    }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(!shortcutState.canZoomActivePage)

                    Button("实际大小") {
                        shortcutState.resetZoom()
                    }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(!shortcutState.canZoomActivePage)

                    Divider()

                    Button(shortcutState.isActivePageMuted ? "取消静音当前页" : "静音当前页") {
                        shortcutState.toggleMuteActivePage()
                    }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(!shortcutState.canMuteActivePage)

                    Button(shortcutState.isWebFullscreen ? "退出网页全屏" : "网页全屏") {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            shortcutState.toggleWebFullscreen()
                        }
                    }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(!shortcutState.canToggleWebFullscreen)
                }
                CommandGroup(replacing: .help) {
                    Button("打开 GitHub 主页") {
                        if let url = URL(string: "https://github.com/ioszhe/muse-switcher-mac") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
    }
}
