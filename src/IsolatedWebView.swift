import Foundation
import AppKit
import SwiftUI
import WebKit
import CryptoKit
import Network
import CFNetwork

struct LocalProxyCandidate: Identifiable, Hashable {
    let url: String
    let label: String
    let source: String // "system" | "clash" | "listener" | "history"
    var group: String = ""
    var region: String = ""
    var isReachable: Bool = true
    var id: String { "\(source)|\(url)|\(label)" }
}

// MARK: - 单账号本地代理配置（独立保存至 data/proxies.json，不修改 accounts.json 以兼容多端同步）
enum AccountProxyStore {
    static var mergedClashYAMLURL: URL {
        AppPaths.dataDir.deletingLastPathComponent().appendingPathComponent("clash_all_nodes.yaml")
    }

    static var mergedListenersJSONURL: URL {
        AppPaths.dataDir.appendingPathComponent("clash_listeners.json")
    }

    static var syncScriptURL: URL {
        AppPaths.dataDir.deletingLastPathComponent().appendingPathComponent("sync_clash_nodes.rb")
    }

    private static var fileURL: URL {
        AppPaths.dataDir.appendingPathComponent("proxies.json")
    }

    static func loadAll() -> [String: String] {
        guard let data = try? Data(contentsOf: fileURL),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return [:]
        }
        return dict
    }

    static func proxyString(for email: String) -> String {
        loadAll()[email]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func save(_ raw: String, for email: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var all = loadAll()
        if trimmed.isEmpty {
            all.removeValue(forKey: email)
        } else {
            all[email] = trimmed
        }
        try? FileManager.default.createDirectory(at: AppPaths.dataDir, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    static func remove(for email: String) {
        save("", for: email)
    }

    static func buildProxyConfiguration(from raw: String) -> (config: ProxyConfiguration?, error: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, nil) }

        let normalized = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard let comps = URLComponents(string: normalized),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host, !host.isEmpty,
              let portInt = comps.port, portInt > 0, portInt <= 65535,
              let port = NWEndpoint.Port(rawValue: UInt16(portInt)) else {
            return (nil, "格式无效，示例：http://127.0.0.1:7890 或 socks5://user:pass@host:port")
        }

        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
        var cfg: ProxyConfiguration
        switch scheme {
        case "http":
            cfg = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: nil)
        case "https":
            cfg = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: NWProtocolTLS.Options())
        case "socks5", "socks5h":
            cfg = ProxyConfiguration(socksv5Proxy: endpoint)
        default:
            return (nil, "仅支持 http / https / socks5 协议")
        }
        if let user = comps.user, !user.isEmpty {
            cfg.applyCredential(username: user, password: comps.password ?? "")
        }
        return (cfg, nil)
    }

    static func discoverLocalProxies(excludingEmail: String? = nil) -> [LocalProxyCandidate] {
        var results: [LocalProxyCandidate] = []
        var seenURLs = Set<String>()

        func appendUnique(url: String, label: String, source: String) {
            let clean = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, !seenURLs.contains(clean) else { return }
            seenURLs.insert(clean)
            results.append(LocalProxyCandidate(url: clean, label: label, source: source))
        }

        // 1. 系统代理（CFNetworkCopySystemProxySettings）
        if let rawDict = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] {
            if (rawDict[kCFNetworkProxiesHTTPEnable as String] as? NSNumber)?.intValue == 1,
               let host = rawDict[kCFNetworkProxiesHTTPProxy as String] as? String, !host.isEmpty,
               let port = (rawDict[kCFNetworkProxiesHTTPPort as String] as? NSNumber)?.intValue, port > 0 {
                appendUnique(url: "http://\(host):\(port)", label: "系统 HTTP", source: "system")
            }
            if (rawDict[kCFNetworkProxiesHTTPSEnable as String] as? NSNumber)?.intValue == 1,
               let host = rawDict[kCFNetworkProxiesHTTPSProxy as String] as? String, !host.isEmpty,
               let port = (rawDict[kCFNetworkProxiesHTTPSPort as String] as? NSNumber)?.intValue, port > 0 {
                appendUnique(url: "http://\(host):\(port)", label: "系统 HTTPS", source: "system")
            }
            if (rawDict[kCFNetworkProxiesSOCKSEnable as String] as? NSNumber)?.intValue == 1,
               let host = rawDict[kCFNetworkProxiesSOCKSProxy as String] as? String, !host.isEmpty,
               let port = (rawDict[kCFNetworkProxiesSOCKSPort as String] as? NSNumber)?.intValue, port > 0 {
                appendUnique(url: "socks5://\(host):\(port)", label: "系统 SOCKS5", source: "system")
            }
        }

        // 2. 本地 Clash Verge / Mihomo / ClashX 配置文件（仅读取端口与 listeners，不读取节点密码或订阅链接）
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let yamlPaths = [
            "\(home)/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml",
            "\(home)/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/config.yaml",
            "\(home)/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/verge.yaml",
            "\(home)/.config/clash/config.yaml",
            "\(home)/.config/mihomo/config.yaml",
            "\(home)/.config/clash.meta/config.yaml"
        ]

        var mixedPorts: [Int] = []
        var httpPorts: [Int] = []
        var socksPorts: [Int] = []
        struct RawListener {
            var name = ""
            var type = ""
            var port = 0
            var listen = "127.0.0.1"
            var proxy = ""
        }
        var listeners: [RawListener] = []

        func parseIntValue(_ line: String) -> Int? {
            guard let idx = line.firstIndex(of: ":") else { return nil }
            let raw = line[line.index(after: idx)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard let val = Int(raw), val > 0, val <= 65535 else { return nil }
            return val
        }

        func parseStrValue(_ line: String) -> String {
            guard let idx = line.firstIndex(of: ":") else { return "" }
            return line[line.index(after: idx)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }

        for path in yamlPaths {
            guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            var inListeners = false
            var curListener: RawListener?

            func flushListener() {
                if let l = curListener, l.port > 0, l.port <= 65535 {
                    listeners.append(l)
                }
                curListener = nil
            }

            for rawLine in content.components(separatedBy: .newlines) {
                let noComment: String = {
                    if let hash = rawLine.firstIndex(of: "#") {
                        return String(rawLine[..<hash])
                    }
                    return rawLine
                }()
                let trimmed = noComment.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { continue }
                let leadingSpaces = noComment.prefix { $0 == " " || $0 == "\t" }.count

                if leadingSpaces == 0 {
                    if inListeners {
                        flushListener()
                        inListeners = false
                    }
                    if trimmed.hasPrefix("listeners:") {
                        inListeners = true
                    } else if trimmed.hasPrefix("mixed-port:") || trimmed.hasPrefix("verge_mixed_port:") {
                        if let p = parseIntValue(trimmed), !mixedPorts.contains(p) { mixedPorts.append(p) }
                    } else if trimmed.hasPrefix("port:") || trimmed.hasPrefix("verge_port:") {
                        if let p = parseIntValue(trimmed), !httpPorts.contains(p) { httpPorts.append(p) }
                    } else if trimmed.hasPrefix("socks-port:") || trimmed.hasPrefix("verge_socks_port:") {
                        if let p = parseIntValue(trimmed), !socksPorts.contains(p) { socksPorts.append(p) }
                    }
                    continue
                }

                if inListeners {
                    func applyKV(_ kv: String, into item: inout RawListener) {
                        if kv.hasPrefix("name:") { item.name = parseStrValue(kv) }
                        else if kv.hasPrefix("type:") { item.type = parseStrValue(kv).lowercased() }
                        else if kv.hasPrefix("port:") { item.port = parseIntValue(kv) ?? item.port }
                        else if kv.hasPrefix("listen:") { item.listen = parseStrValue(kv) }
                        else if kv.hasPrefix("proxy:") { item.proxy = parseStrValue(kv) }
                    }
                    if trimmed.hasPrefix("- ") {
                        flushListener()
                        var next = RawListener()
                        let rest = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                        if rest.hasPrefix("{") && rest.hasSuffix("}") {
                            let inner = rest.dropFirst().dropLast()
                            for part in inner.split(separator: ",") {
                                applyKV(part.trimmingCharacters(in: .whitespaces), into: &next)
                            }
                        } else {
                            applyKV(rest, into: &next)
                        }
                        curListener = next
                    } else if var cur = curListener {
                        applyKV(trimmed, into: &cur)
                        curListener = cur
                    }
                }
            }
            flushListener()
        }

        // 1.5 多订阅合并节点元数据（data/clash_listeners.json，不含任何敏感凭证）
        if let metaData = try? Data(contentsOf: mergedListenersJSONURL),
           let metaArr = try? JSONSerialization.jsonObject(with: metaData) as? [[String: Any]] {
            // 先并发探测所有端口，避免 72 个关闭端口串行超时（72 * 120ms = 8.6s → < 200ms）
            var openSet = Set<Int>()
            let lock = NSLock()
            let probeGroup = DispatchGroup()
            let queue = DispatchQueue.global(qos: .utility)
            for item in metaArr {
                guard let port = item["port"] as? Int, port > 0, port <= 65535 else { continue }
                probeGroup.enter()
                queue.async {
                    let ok = isLocalPortReachable(host: "127.0.0.1", port: port, timeoutMs: 80)
                    if ok {
                        lock.lock()
                        openSet.insert(port)
                        lock.unlock()
                    }
                    probeGroup.leave()
                }
            }
            probeGroup.wait()

            for item in metaArr {
                guard let port = item["port"] as? Int,
                      let url = item["url"] as? String,
                      let name = item["name"] as? String else { continue }
                let group = (item["group"] as? String ?? "其他订阅").trimmingCharacters(in: .whitespacesAndNewlines)
                let region = (item["region"] as? String ?? "其他").trimmingCharacters(in: .whitespacesAndNewlines)
                let clean = url.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, !seenURLs.contains(clean) else { continue }
                seenURLs.insert(clean)
                results.append(LocalProxyCandidate(
                    url: clean,
                    label: name,
                    source: "listener",
                    group: group.isEmpty ? "其他订阅" : group,
                    region: region.isEmpty ? "其他" : region,
                    isReachable: openSet.contains(port)
                ))
            }
        }

        // 先放带节点名的 listeners（如果用户配了单订阅多端口且不在 clash_listeners.json 中）
        for l in listeners {
            let host = (l.listen.isEmpty || l.listen == "0.0.0.0" || l.listen == "::") ? "127.0.0.1" : l.listen
            guard isLocalPortReachable(host: host, port: l.port) else { continue }
            var tag = !l.proxy.isEmpty ? l.proxy : (!l.name.isEmpty ? l.name : "listener")
            if let dotRange = tag.range(of: " · 已用") {
                tag = String(tag[..<dotRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            if l.type == "socks" || l.type == "socks5" {
                let u = "socks5://\(host):\(l.port)"
                if !seenURLs.contains(u) {
                    seenURLs.insert(u)
                    results.append(LocalProxyCandidate(url: u, label: "\(tag) (SOCKS5)", source: "listener", group: "当前订阅", region: "节点", isReachable: true))
                }
            } else {
                let u = "http://\(host):\(l.port)"
                if !seenURLs.contains(u) {
                    seenURLs.insert(u)
                    results.append(LocalProxyCandidate(url: u, label: tag, source: "listener", group: "当前订阅", region: "节点", isReachable: true))
                }
            }
        }

        for p in mixedPorts where isLocalPortReachable(host: "127.0.0.1", port: p) {
            appendUnique(url: "http://127.0.0.1:\(p)", label: "Clash 混合 HTTP", source: "clash")
            appendUnique(url: "socks5://127.0.0.1:\(p)", label: "Clash 混合 SOCKS5", source: "clash")
        }
        for p in httpPorts where isLocalPortReachable(host: "127.0.0.1", port: p) {
            appendUnique(url: "http://127.0.0.1:\(p)", label: "Clash HTTP", source: "clash")
        }
        for p in socksPorts where isLocalPortReachable(host: "127.0.0.1", port: p) {
            appendUnique(url: "socks5://127.0.0.1:\(p)", label: "Clash SOCKS5", source: "clash")
        }

        // 3. 其他账号已配置过的代理（方便复用）
        let allSaved = loadAll()
        for (email, raw) in allSaved.sorted(by: { $0.key < $1.key }) {
            if let ex = excludingEmail, email == ex { continue }
            appendUnique(url: raw, label: "已用代理", source: "history")
        }

        return results
    }

    private static func isLocalPortReachable(host: String, port: Int, timeoutMs: Int32 = 120) -> Bool {
        guard port > 0, port <= 65535 else { return false }
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }

        let flags = fcntl(sock, F_GETFL, 0)
        _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        let targetHost = (host == "localhost") ? "127.0.0.1" : host
        guard inet_pton(AF_INET, targetHost, &addr.sin_addr) == 1 else { return false }

        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if res == 0 { return true }
        if errno != EINPROGRESS { return false }

        var pfd = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&pfd, 1, timeoutMs)
        guard ready > 0 else { return false }

        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(sock, SOL_SOCKET, SO_ERROR, &err, &len) == 0 else { return false }
        return err == 0
    }
}

// MARK: - 代理内核模式（本地 TUN / 内置 verge-mihomo sidecar）
enum ProxyEngineMode: String, CaseIterable, Identifiable {
    case system = "system"
    case sidecar = "sidecar"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "本地 TUN"
        case .sidecar: return "内置内核"
        }
    }
}

final class MihomoSidecarManager: ObservableObject {
    static let shared = MihomoSidecarManager()
    static let basePort = 27891
    static let accountSlotBasePort = 28001
    static let accountSlotCount = 64
    static let maxPort = 28200
    static let localTunProxyName = "LOCAL_TUN"

    private static let modeKey = "proxy.engineMode"
    private static let bypassTUNKey = "proxy.sidecarBypassTUN"
    private var hasLocalTunProxy = false
    private let slotLock = NSLock()

    enum State: Equatable {
        case stopped
        case starting
        case running(portCount: Int, interfaceName: String?)
        case failed(String)

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }
    }

    @Published private(set) var mode: ProxyEngineMode
    @Published private(set) var bypassTUN: Bool
    @Published private(set) var state: State = .stopped
    @Published private(set) var detectedInterface: String?
    @Published private(set) var binaryPath: String?

    private let queue = DispatchQueue(label: "muse.mihomo.sidecar", qos: .userInitiated)
    private var process: Process?
    private var intentionalStop = false

    private var supportDir: URL {
        AppPaths.dataDir.deletingLastPathComponent()
    }
    var workDir: URL {
        supportDir.appendingPathComponent("mihomo_sidecar", isDirectory: true)
    }
    var configURL: URL {
        workDir.appendingPathComponent("mihomo_sidecar.yaml")
    }
    var pidURL: URL {
        workDir.appendingPathComponent("sidecar.pid")
    }
    var logURL: URL {
        AppPaths.dataDir.appendingPathComponent("mihomo_sidecar.log")
    }
    var controlSocketPath: String {
        "/tmp/muse_mihomo_\(getuid()).sock"
    }
    private var accountPortsURL: URL {
        AppPaths.dataDir.appendingPathComponent("account_ports.json")
    }

    private init() {
        let bin = Self.findMihomoBinary()
        self.binaryPath = bin
        self.detectedInterface = Self.detectPhysicalInterface()

        if UserDefaults.standard.object(forKey: Self.bypassTUNKey) == nil {
            UserDefaults.standard.set(true, forKey: Self.bypassTUNKey)
        }
        self.bypassTUN = UserDefaults.standard.bool(forKey: Self.bypassTUNKey)

        if let saved = UserDefaults.standard.string(forKey: Self.modeKey),
           let parsed = ProxyEngineMode(rawValue: saved) {
            self.mode = parsed
        } else {
            let hasNodes = FileManager.default.fileExists(atPath: AccountProxyStore.mergedClashYAMLURL.path)
            self.mode = (bin != nil && hasNodes) ? .sidecar : .system
        }
    }

    static func isSidecarPortURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let normalized = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard let comps = URLComponents(string: normalized),
              let host = comps.host?.lowercased(),
              let port = comps.port else { return false }
        return (host == "127.0.0.1" || host == "localhost") && port >= basePort && port <= maxPort
    }

    static func findMihomoBinary() -> String? {
        let candidates = [
            "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo",
            "/opt/homebrew/bin/mihomo",
            "/usr/local/bin/mihomo"
        ]
        let fm = FileManager.default
        for p in candidates where fm.isExecutableFile(atPath: p) {
            return p
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        proc.arguments = ["mihomo"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        if (try? proc.run()) != nil {
            proc.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if proc.terminationStatus == 0, !out.isEmpty, fm.isExecutableFile(atPath: out) {
                return out
            }
        }
        return nil
    }

    static func detectPhysicalInterface() -> String? {
        // 1. 优先读取默认路由网卡（Clash Verge TUN 通常只注入 0/1 与 128/1，不会覆盖 default）
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/route")
        p.arguments = ["-n", "get", "default"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        if (try? p.run()) != nil {
            p.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            for line in out.components(separatedBy: .newlines) {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("interface:") {
                    let iface = t.replacingOccurrences(of: "interface:", with: "").trimmingCharacters(in: .whitespaces)
                    if isPhysicalNICName(iface) {
                        return iface
                    }
                }
            }
        }
        // 2. 兜底：从 ifconfig 找有 IPv4 地址的 en* 接口
        let ip = Process()
        ip.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
        let ipPipe = Pipe()
        ip.standardOutput = ipPipe
        ip.standardError = Pipe()
        if (try? ip.run()) != nil {
            ip.waitUntilExit()
            let out = String(data: ipPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            var cur = ""
            for line in out.components(separatedBy: .newlines) {
                if !line.hasPrefix("\t") && !line.hasPrefix(" "), let colon = line.firstIndex(of: ":") {
                    cur = String(line[..<colon])
                } else if isPhysicalNICName(cur), line.contains("inet ") {
                    return cur
                }
            }
        }
        return nil
    }

    private static func isPhysicalNICName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return false }
        let excludedPrefixes = ["utun", "lo", "bridge", "awdl", "llw", "ipsec", "ppp", "tun", "tap", "gif", "stf", "anpi"]
        return !excludedPrefixes.contains(where: { n.hasPrefix($0) })
    }

    private static func runSync(_ exe: String, _ args: [String]) -> (code: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            p.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (p.terminationStatus, out)
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    private static func isPortOpen(_ port: Int) -> Bool {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return res == 0
    }

    private func killStaleOwnedProcess() {
        let fm = FileManager.default
        guard let pidStr = try? String(contentsOf: pidURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              let pid = Int32(pidStr), pid > 0 else { return }
        let check = Self.runSync("/bin/ps", ["-p", "\(pid)", "-o", "command="])
        if check.code == 0, check.out.contains("mihomo_sidecar.yaml") {
            kill(pid, SIGTERM)
            usleep(250_000)
            if kill(pid, 0) == 0 {
                kill(pid, SIGKILL)
            }
        }
        try? fm.removeItem(at: pidURL)
    }

    private static func detectClashLocalMixedPort() -> Int? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates = [7897]
        let paths = [
            "\(home)/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml",
            "\(home)/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/verge.yaml"
        ]
        for path in paths {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            for raw in text.components(separatedBy: .newlines) {
                let t = raw.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("mixed-port:") || t.hasPrefix("verge_mixed_port:") {
                    if let idx = t.firstIndex(of: ":") {
                        let s = t[t.index(after: idx)...].trimmingCharacters(in: .whitespacesAndNewlines)
                        if let p = Int(s), p > 0, p <= 65535, !candidates.contains(p) {
                            candidates.insert(p, at: 0)
                        }
                    }
                }
            }
        }
        return candidates.first(where: { isPortOpen($0) })
    }

    func slotPort(for email: String) -> Int {
        slotLock.lock()
        defer { slotLock.unlock() }
        var mapping: [String: Int] = [:]
        if let data = try? Data(contentsOf: accountPortsURL),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Int] {
            mapping = dict
        }
        if let existing = mapping[email],
           existing >= Self.accountSlotBasePort,
           existing < Self.accountSlotBasePort + Self.accountSlotCount {
            return existing
        }
        let used = Set(mapping.values)
        var picked = Self.accountSlotBasePort
        for p in Self.accountSlotBasePort..<(Self.accountSlotBasePort + Self.accountSlotCount) {
            if !used.contains(p) {
                picked = p
                break
            }
        }
        mapping[email] = picked
        if let data = try? JSONSerialization.data(withJSONObject: mapping, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: accountPortsURL, options: .atomic)
        }
        return picked
    }

    func resolveNodeName(for rawProxyURL: String) -> String? {
        let trimmed = rawProxyURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return hasLocalTunProxy ? Self.localTunProxyName : "DIRECT"
        }
        guard let data = try? Data(contentsOf: AccountProxyStore.mergedListenersJSONURL),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        for item in arr {
            if let u = item["url"] as? String,
               u.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed,
               let name = item["name"] as? String, !name.isEmpty {
                return name
            }
        }
        return nil
    }

    private func curlUnix(_ method: String, path: String, jsonBody: Data? = nil) -> (status: Int, body: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        var args = [
            "--silent", "--show-error", "--max-time", "3",
            "--unix-socket", controlSocketPath,
            "-X", method,
            "-w", "\n%{http_code}"
        ]
        if let body = jsonBody, let bodyStr = String(data: body, encoding: .utf8) {
            args += ["-H", "Content-Type: application/json", "-d", bodyStr]
        }
        args.append("http://localhost\(path)")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            p.waitUntilExit()
            let raw = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let lines = raw.components(separatedBy: .newlines)
            let code = Int(lines.last?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
            let body = lines.dropLast().joined(separator: "\n")
            return (code, body)
        } catch {
            return (0, error.localizedDescription)
        }
    }

    private func closeConnections(forSlotPort slotPort: Int) {
        let res = curlUnix("GET", path: "/connections")
        guard res.status == 200,
              let data = res.body.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let conns = root["connections"] as? [[String: Any]] else { return }
        let targetName = "muse-acct-\(slotPort)"
        let targetPort = "\(slotPort)"
        for c in conns {
            guard let id = c["id"] as? String, !id.isEmpty,
                  let meta = c["metadata"] as? [String: Any] else { continue }
            let inName = meta["inboundName"] as? String ?? ""
            let inPort = "\(meta["inboundPort"] ?? "")"
            if inName == targetName || inPort == targetPort {
                _ = curlUnix("DELETE", path: "/connections/\(id)")
            }
        }
    }

    @discardableResult
    func selectNodeSync(slotPort: Int, nodeName: String, closeExisting: Bool = true) -> (Bool, String?) {
        guard state.isRunning else { return (false, "内置内核未运行") }
        let groupName = "muse-acct-\(slotPort)"
        guard let body = try? JSONSerialization.data(withJSONObject: ["name": nodeName]) else {
            return (false, "序列化节点参数失败")
        }
        let res = curlUnix("PUT", path: "/proxies/\(groupName)", jsonBody: body)
        if res.status == 200 || res.status == 204 {
            if closeExisting {
                closeConnections(forSlotPort: slotPort)
            }
            return (true, nil)
        }
        return (false, "切换失败 (HTTP \(res.status)): \(res.body)")
    }

    func selectNodeAsync(slotPort: Int, nodeName: String, closeExisting: Bool = true, completion: ((Bool, String?) -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let out = self.selectNodeSync(slotPort: slotPort, nodeName: nodeName, closeExisting: closeExisting)
            DispatchQueue.main.async {
                completion?(out.0, out.1)
            }
        }
    }

    private func buildConfig(interfaceName: String?) -> Result<Int, NSError> {
        let src = AccountProxyStore.mergedClashYAMLURL
        guard FileManager.default.fileExists(atPath: src.path) else {
            return .failure(NSError(domain: "MihomoSidecar", code: 1, userInfo: [NSLocalizedDescriptionKey: "未找到 clash_all_nodes.yaml，请先同步合并订阅节点"]))
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: workDir.path)
        let clashPort = Self.detectClashLocalMixedPort()
        self.hasLocalTunProxy = (clashPort != nil)

        let rubyScript = """
        require "yaml"
        src_path, out_path, base_port_str, iface, sock_path, slot_base_str, slot_count_str, clash_port_str = ARGV
        base_port = base_port_str.to_i
        slot_base = slot_base_str.to_i
        slot_count = slot_count_str.to_i
        clash_port = clash_port_str.to_i
        src = YAML.load_file(src_path)
        proxies = (src && src["proxies"]).is_a?(Array) ? src["proxies"].dup : []
        abort("NO_PROXIES") if proxies.empty?
        node_names = proxies.map { |p| p["name"] }
        if clash_port > 0
          proxies << { "name" => "LOCAL_TUN", "type" => "http", "server" => "127.0.0.1", "port" => clash_port }
        end
        default_choices = (clash_port > 0 ? ["LOCAL_TUN"] : ["DIRECT"]) + node_names + ["DIRECT"]
        default_choices.uniq!

        listeners = node_names.each_with_index.map do |nm, i|
          {
            "name" => "muse-sidecar-" + (i + 1).to_s,
            "type" => "mixed",
            "port" => base_port + i,
            "listen" => "127.0.0.1",
            "proxy" => nm
          }
        end
        proxy_groups = []
        slot_count.times do |i|
          sp = slot_base + i
          gn = "muse-acct-" + sp.to_s
          proxy_groups << { "name" => gn, "type" => "select", "proxies" => default_choices }
          listeners << { "name" => gn, "type" => "mixed", "port" => sp, "listen" => "127.0.0.1", "proxy" => gn }
        end
        cfg = {
          "allow-lan" => false,
          "mode" => "rule",
          "log-level" => "warning",
          "ipv6" => false,
          "external-controller-unix" => sock_path,
          "tun" => { "enable" => false },
          "dns" => {
            "enable" => true,
            "ipv6" => false,
            "enhanced-mode" => "normal",
            "default-nameserver" => ["223.5.5.5", "119.29.29.29"],
            "nameserver" => ["223.5.5.5", "119.29.29.29"],
            "proxy-server-nameserver" => ["223.5.5.5", "119.29.29.29"]
          },
          "proxies" => proxies,
          "proxy-groups" => proxy_groups,
          "listeners" => listeners,
          "rules" => ["MATCH,DIRECT"]
        }
        cfg["interface-name"] = iface if iface && !iface.empty?
        File.write(out_path, cfg.to_yaml)
        File.chmod(0600, out_path)
        puts node_names.size
        """
        let res = Self.runSync("/usr/bin/ruby", [
            "-ryaml", "-e", rubyScript,
            src.path, configURL.path,
            "\(Self.basePort)", interfaceName ?? "",
            controlSocketPath,
            "\(Self.accountSlotBasePort)", "\(Self.accountSlotCount)",
            "\(clashPort ?? 0)"
        ])
        if res.code != 0 {
            let msg = res.out.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(NSError(domain: "MihomoSidecar", code: 2, userInfo: [NSLocalizedDescriptionKey: msg.isEmpty ? "生成内核配置失败" : msg]))
        }
        let count = Int(res.out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return .success(count)
    }

    func setMode(_ newMode: ProxyEngineMode, completion: ((Bool, String?) -> Void)? = nil) {
        UserDefaults.standard.set(newMode.rawValue, forKey: Self.modeKey)
        DispatchQueue.main.async {
            self.mode = newMode
        }
        if newMode == .sidecar {
            start(completion: completion)
        } else {
            stopAsync {
                completion?(true, nil)
            }
        }
    }

    func setBypassTUN(_ enabled: Bool, completion: ((Bool, String?) -> Void)? = nil) {
        UserDefaults.standard.set(enabled, forKey: Self.bypassTUNKey)
        DispatchQueue.main.async {
            self.bypassTUN = enabled
        }
        if mode == .sidecar {
            restart(completion: completion)
        } else {
            completion?(true, nil)
        }
    }

    func startIfEnabled(completion: ((Bool, String?) -> Void)? = nil) {
        if mode == .sidecar {
            start(completion: completion)
        } else {
            completion?(true, nil)
        }
    }

    func restart(completion: ((Bool, String?) -> Void)? = nil) {
        queue.async { [weak self] in
            self?.stopOnQueue()
            self?.startOnQueue(completion: completion)
        }
    }

    func start(completion: ((Bool, String?) -> Void)? = nil) {
        queue.async { [weak self] in
            self?.startOnQueue(completion: completion)
        }
    }

    func stopAsync(completion: (() -> Void)? = nil) {
        queue.async { [weak self] in
            self?.stopOnQueue()
            DispatchQueue.main.async {
                completion?()
            }
        }
    }

    /// 应用退出时调用（同步终止，避免残留后台进程）
    func stop() {
        intentionalStop = true
        if let p = process, p.isRunning {
            p.terminate()
            let deadline = Date().addingTimeInterval(0.6)
            while p.isRunning && Date() < deadline {
                usleep(30_000)
            }
            if p.isRunning {
                kill(p.processIdentifier, SIGKILL)
            }
            process = nil
        }
        killStaleOwnedProcess()
        try? FileManager.default.removeItem(atPath: controlSocketPath)
        if Thread.isMainThread {
            state = .stopped
        } else {
            DispatchQueue.main.async { self.state = .stopped }
        }
    }

    private func stopOnQueue() {
        intentionalStop = true
        if let p = process, p.isRunning {
            p.terminate()
            let deadline = Date().addingTimeInterval(0.8)
            while p.isRunning && Date() < deadline {
                usleep(30_000)
            }
            if p.isRunning {
                kill(p.processIdentifier, SIGKILL)
            }
        }
        process = nil
        killStaleOwnedProcess()
        try? FileManager.default.removeItem(atPath: controlSocketPath)
        DispatchQueue.main.async {
            self.state = .stopped
        }
    }

    private func startOnQueue(completion: ((Bool, String?) -> Void)?) {
        if let p = process, p.isRunning, state.isRunning {
            DispatchQueue.main.async { completion?(true, nil) }
            return
        }
        intentionalStop = false
        DispatchQueue.main.async { self.state = .starting }

        killStaleOwnedProcess()

        guard let bin = Self.findMihomoBinary() else {
            let msg = "未找到 verge-mihomo / mihomo 内核（请确认已安装 Clash Verge）"
            DispatchQueue.main.async {
                self.binaryPath = nil
                self.state = .failed(msg)
                completion?(false, msg)
            }
            return
        }
        let bypass = UserDefaults.standard.bool(forKey: Self.bypassTUNKey)
        let detected = Self.detectPhysicalInterface()
        let iface = bypass ? detected : nil
        DispatchQueue.main.async {
            self.binaryPath = bin
            self.detectedInterface = detected
        }

        let portCount: Int
        switch buildConfig(interfaceName: iface) {
        case .success(let n):
            portCount = n
        case .failure(let err):
            let msg = err.localizedDescription
            DispatchQueue.main.async {
                self.state = .failed(msg)
                completion?(false, msg)
            }
            return
        }

        // 先用 -t 校验配置
        let testRes = Self.runSync(bin, ["-t", "-d", workDir.path, "-f", configURL.path])
        if testRes.code != 0 {
            let tail = testRes.out.components(separatedBy: .newlines).suffix(3).joined(separator: " ")
            let msg = "配置校验失败：\(tail)"
            DispatchQueue.main.async {
                self.state = .failed(msg)
                completion?(false, msg)
            }
            return
        }

        // 截断日志并启动子进程
        let fm = FileManager.default
        try? fm.removeItem(atPath: controlSocketPath)
        try? fm.createDirectory(at: AppPaths.dataDir, withIntermediateDirectories: true)
        fm.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let logHandle = try? FileHandle(forWritingTo: logURL)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = ["-d", workDir.path, "-f", configURL.path]
        proc.standardOutput = logHandle ?? Pipe()
        proc.standardError = logHandle ?? Pipe()
        proc.terminationHandler = { [weak self] terminated in
            guard let self = self else { return }
            try? logHandle?.close()
            if self.process === terminated {
                self.process = nil
            }
            try? FileManager.default.removeItem(at: self.pidURL)
            if !self.intentionalStop {
                let code = terminated.terminationStatus
                DispatchQueue.main.async {
                    self.state = .failed("内置内核已意外退出（code \(code)）")
                }
            }
        }

        do {
            try proc.run()
            self.process = proc
            try? "\(proc.processIdentifier)".write(to: pidURL, atomically: true, encoding: .utf8)
        } catch {
            let msg = "启动内置内核失败：\(error.localizedDescription)"
            DispatchQueue.main.async {
                self.state = .failed(msg)
                completion?(false, msg)
            }
            return
        }

        // 等待首个监听端口就绪（通常 < 100ms）
        let deadline = Date().addingTimeInterval(2.5)
        var ready = false
        while Date() < deadline {
            if !proc.isRunning { break }
            if Self.isPortOpen(Self.basePort) {
                ready = true
                break
            }
            usleep(60_000)
        }

        if ready && proc.isRunning {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: controlSocketPath)
            DispatchQueue.main.async {
                self.state = .running(portCount: portCount, interfaceName: iface)
                completion?(true, nil)
            }
        } else {
            let msg = "内置内核端口 :\(Self.basePort) 未就绪，请查看日志"
            stopOnQueue()
            DispatchQueue.main.async {
                self.state = .failed(msg)
                completion?(false, msg)
            }
        }
    }
}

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
    static let contextLinkHandlerName = "museContextLink"
    static let contextLinkScript = #"""
(function() {
  if (window.__museContextLinkInstalled) return;
  window.__museContextLinkInstalled = true;
  document.addEventListener('contextmenu', function(e) {
    var href = '';
    try {
      var target = e.target;
      var a = target && target.closest ? target.closest('a[href]') : null;
      if (a && a.href) href = String(a.href);
    } catch (_) {}
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.museContextLink) {
        window.webkit.messageHandlers.museContextLink.postMessage(href);
      }
    } catch (_) {}
  }, true);
})();
"""#

    weak var downloadManager: WebDownloadManager?
    weak var ownerSession: BrowserSession?
    var lastContextLinkURL: String = ""

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let isMediaMenu = menu.items.contains { item in
            let id = item.identifier?.rawValue.lowercased() ?? ""
            let title = item.title.lowercased()
            return id.contains("video") || id.contains("media")
                || title.contains("视频") || title.contains("video")
                || title.contains("画中画") || title.contains("picture in picture")
        }
        if isMediaMenu, downloadManager != nil {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "保存视频…", action: #selector(saveContextVideo(_:)), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }

        let link = lastContextLinkURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let isHTTPLink = link.lowercased().hasPrefix("http://") || link.lowercased().hasPrefix("https://")
        let pageURL = self.url?.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isHTTPPage = pageURL.lowercased().hasPrefix("http://") || pageURL.lowercased().hasPrefix("https://")

        var addedCustomItem = false
        func ensureSeparator() {
            if !addedCustomItem {
                menu.addItem(.separator())
                addedCustomItem = true
            }
        }

        if isHTTPLink {
            if ownerSession != nil {
                ensureSeparator()
                let openTabItem = NSMenuItem(title: "在新标签页中打开链接", action: #selector(openContextLinkInNewTab(_:)), keyEquivalent: "")
                openTabItem.target = self
                openTabItem.representedObject = link
                menu.addItem(openTabItem)
            }

            ensureSeparator()
            let openSysLinkItem = NSMenuItem(title: "在系统浏览器中打开链接", action: #selector(openContextURLInSystemBrowser(_:)), keyEquivalent: "")
            openSysLinkItem.target = self
            openSysLinkItem.representedObject = link
            menu.addItem(openSysLinkItem)

            if ownerSession != nil {
                ensureSeparator()
                let askMuseLinkItem = NSMenuItem(title: "复制链接并问 Muse", action: #selector(askMuseWithContextLink(_:)), keyEquivalent: "")
                askMuseLinkItem.target = self
                askMuseLinkItem.representedObject = link
                menu.addItem(askMuseLinkItem)
            }
        } else if isHTTPPage {
            ensureSeparator()
            let openSysPageItem = NSMenuItem(title: "在系统浏览器中打开当前页", action: #selector(openContextURLInSystemBrowser(_:)), keyEquivalent: "")
            openSysPageItem.target = self
            openSysPageItem.representedObject = pageURL
            menu.addItem(openSysPageItem)

            if let session = ownerSession, self !== session.museSidebarWebView {
                let askMusePageItem = NSMenuItem(title: "复制当前页链接并问 Muse", action: #selector(askMuseWithContextLink(_:)), keyEquivalent: "")
                askMusePageItem.target = self
                askMusePageItem.representedObject = pageURL
                menu.addItem(askMusePageItem)
            }
        }
    }

    @objc private func saveContextVideo(_ sender: Any?) {
        downloadManager?.downloadContextVideo(from: self)
    }

    @objc private func openContextLinkInNewTab(_ sender: NSMenuItem) {
        guard let urlStr = sender.representedObject as? String, !urlStr.isEmpty else { return }
        ownerSession?.newTab(url: urlStr, focusAddressBar: false)
    }

    @objc private func openContextURLInSystemBrowser(_ sender: NSMenuItem) {
        guard let urlStr = sender.representedObject as? String,
              let url = URL(string: urlStr),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return }
        NSWorkspace.shared.open(url)
        ownerSession?.onStatus?("已在系统浏览器中打开")
    }

    @objc private func askMuseWithContextLink(_ sender: NSMenuItem) {
        guard let urlStr = sender.representedObject as? String, !urlStr.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urlStr, forType: .string)
        ownerSession?.openMuseSidebar()
        ownerSession?.onStatus?("已复制链接并打开 Muse 侧边栏")
    }
}

final class ContextLinkMessageHandler: NSObject, WKScriptMessageHandler {
    static let shared = ContextLinkMessageHandler()

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == DownloadableWKWebView.contextLinkHandlerName,
              let wv = message.webView as? DownloadableWKWebView else { return }
        wv.lastContextLinkURL = (message.body as? String) ?? ""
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

// MARK: - 内置页快捷键与网页全屏状态协调器（主窗口 + 隔离弹窗共用）
final class BuiltInShortcutState: ObservableObject {
    static let shared = BuiltInShortcutState()

    @Published var isWebFullscreen = false
    @Published var activeSessionKey: String?
    @Published var isPopupFocused = false

    var onStatus: ((String) -> Void)?
    var onNewBlankPage: (() -> Void)?
    var onRefreshAllQuotas: (() -> Void)?
    var onImportTxt: (() -> Void)?
    private var escMonitor: Any?

    var hasActiveSession: Bool {
        guard let key = activeSessionKey else { return false }
        return BrowserPool.shared.session(for: key) != nil
    }

    var canReloadActivePage: Bool {
        isPopupFocused || hasActiveSession
    }

    var canNewTab: Bool {
        !isPopupFocused && hasActiveSession
    }

    var canControlMainSession: Bool {
        !isPopupFocused && hasActiveSession
    }

    var canZoomActivePage: Bool {
        isPopupFocused || hasActiveSession
    }

    var canToggleWebFullscreen: Bool {
        !isPopupFocused && (hasActiveSession || isWebFullscreen)
    }

    func syncActiveSession(_ key: String?) {
        activeSessionKey = key
        if key == nil || BrowserPool.shared.session(for: key) == nil {
            if isWebFullscreen {
                isWebFullscreen = false
            }
        }
    }

    func syncPopupFocus() {
        isPopupFocused = (PopupWindowController.activeController() != nil)
    }

    func reloadActivePage(force: Bool = false) {
        if let popup = PopupWindowController.activeController() {
            popup.reload(force: force)
            return
        }
        guard let key = activeSessionKey,
              let session = BrowserPool.shared.session(for: key) else { return }
        session.reload(force: force)
        onStatus?(force ? "正在强制刷新页面..." : "正在刷新页面...")
    }

    func toggleWebFullscreen() {
        guard !isPopupFocused else { return }
        if isWebFullscreen {
            isWebFullscreen = false
        } else if hasActiveSession {
            isWebFullscreen = true
        }
    }

    func newTabInActiveSession() {
        guard !isPopupFocused,
              let key = activeSessionKey,
              let session = BrowserPool.shared.session(for: key) else { return }
        session.newTab(focusAddressBar: true)
        onStatus?("已新建标签页")
    }

    func newBlankPage() {
        guard !isPopupFocused else { return }
        onNewBlankPage?()
    }

    var canMuteActivePage: Bool {
        !isPopupFocused && hasActiveSession
    }

    var isActivePageMuted: Bool {
        guard let key = activeSessionKey,
              let session = BrowserPool.shared.session(for: key) else { return false }
        return session.isMuted
    }

    func toggleMuteActivePage() {
        guard !isPopupFocused,
              let key = activeSessionKey,
              let session = BrowserPool.shared.session(for: key) else { return }
        session.toggleMute()
    }

    func focusAddressBarInActiveSession() {
        guard !isPopupFocused,
              let key = activeSessionKey,
              let session = BrowserPool.shared.session(for: key) else { return }
        session.requestFocusAddressBar()
    }

    func toggleFindBarInActiveSession() {
        guard !isPopupFocused,
              let key = activeSessionKey,
              let session = BrowserPool.shared.session(for: key) else { return }
        session.openFindBar()
    }

    func adjustZoom(delta: CGFloat) {
        if let popup = PopupWindowController.activeController() {
            let next = min(max(((popup.webView.pageZoom + delta) * 10).rounded() / 10, 0.5), 2.5)
            popup.webView.pageZoom = next
            return
        }
        guard let key = activeSessionKey,
              let session = BrowserPool.shared.session(for: key) else { return }
        let targetWV = session.utilityTargetWebView()
        let next = min(max(((targetWV.pageZoom + delta) * 10).rounded() / 10, 0.5), 2.5)
        targetWV.pageZoom = next
        onStatus?("缩放 \(Int((next * 100).rounded()))%")
    }

    func resetZoom() {
        if let popup = PopupWindowController.activeController() {
            popup.webView.pageZoom = 1.0
            return
        }
        guard let key = activeSessionKey,
              let session = BrowserPool.shared.session(for: key) else { return }
        session.utilityTargetWebView().pageZoom = 1.0
        onStatus?("缩放 100%")
    }

    func switchTabRelative(step: Int) {
        guard !isPopupFocused,
              let key = activeSessionKey,
              let session = BrowserPool.shared.session(for: key),
              session.tabs.count > 1 else { return }
        guard let idx = session.tabs.firstIndex(where: { $0.id == session.activeTabID }) else { return }
        let count = session.tabs.count
        let nextIdx = ((idx + step) % count + count) % count
        session.selectTab(session.tabs[nextIdx].id)
    }

    func selectTabByShortcutDigit(_ digit: Int) {
        guard !isPopupFocused,
              let key = activeSessionKey,
              let session = BrowserPool.shared.session(for: key),
              !session.tabs.isEmpty else { return }
        let targetIdx = (digit == 9) ? (session.tabs.count - 1) : (digit - 1)
        guard targetIdx >= 0 && targetIdx < session.tabs.count else { return }
        session.selectTab(session.tabs[targetIdx].id)
    }

    func startEscMonitor() {
        guard escMonitor == nil else { return }
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            guard let win = event.window, win === NSApp.keyWindow else { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

            // ⌘W：弹窗聚焦关弹窗；主窗口多 Tab 时关当前 Tab；其余放行系统关闭窗口
            if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
                guard win.attachedSheet == nil else { return event }
                if let popup = PopupWindowController.controller(for: win) {
                    DispatchQueue.main.async { popup.close() }
                    return nil
                }
                if let key = self.activeSessionKey,
                   let session = BrowserPool.shared.session(for: key),
                   session.tabs.count > 1 {
                    DispatchQueue.main.async {
                        session.closeTab(session.activeTabID)
                    }
                    return nil
                }
                return event
            }

            // ⌃Tab / ⌃⇧Tab：循环切换 Tab
            if event.keyCode == 48,
               mods.contains(.control),
               !mods.contains(.command),
               !mods.contains(.option),
               win.attachedSheet == nil,
               PopupWindowController.controller(for: win) == nil {
                if let key = self.activeSessionKey,
                   let session = BrowserPool.shared.session(for: key),
                   session.tabs.count > 1 {
                    let step = mods.contains(.shift) ? -1 : 1
                    DispatchQueue.main.async {
                        self.switchTabRelative(step: step)
                    }
                    return nil
                }
            }

            // ⌘1~⌘9：按索引切换 Tab（不在文本框编辑时）
            if mods == .command,
               win.attachedSheet == nil,
               PopupWindowController.controller(for: win) == nil,
               !(win.firstResponder is NSText),
               let ch = event.charactersIgnoringModifiers,
               ch.count == 1,
               let digit = Int(ch),
               (1...9).contains(digit) {
                if self.hasActiveSession {
                    DispatchQueue.main.async {
                        self.selectTabByShortcutDigit(digit)
                    }
                    return nil
                }
            }

            // ⌘⇧=（主键盘 ⌘+）放大页面
            if mods == [.command, .shift],
               win.attachedSheet == nil,
               (event.charactersIgnoringModifiers == "+" || event.charactersIgnoringModifiers == "=") {
                if self.canZoomActivePage {
                    DispatchQueue.main.async {
                        self.adjustZoom(delta: 0.1)
                    }
                    return nil
                }
            }

            // Esc：优先关闭查找条，其次退出网页全屏
            guard event.keyCode == 53, mods.isEmpty else { return event }
            guard win.attachedSheet == nil else { return event }
            guard PopupWindowController.controller(for: win) == nil else { return event }

            if let key = self.activeSessionKey,
               let session = BrowserPool.shared.session(for: key),
               session.isFindBarVisible {
                DispatchQueue.main.async {
                    session.closeFindBar()
                }
                return nil
            }

            guard self.isWebFullscreen else { return event }
            if win.firstResponder is NSText {
                return event
            }
            if let key = self.activeSessionKey,
               let session = BrowserPool.shared.session(for: key),
               session.webView.fullscreenState != .notInFullscreen {
                return event
            }
            DispatchQueue.main.async {
                withAnimation(.easeInOut(duration: 0.16)) {
                    self.isWebFullscreen = false
                }
            }
            return nil
        }
    }

    func stopEscMonitor() {
        if let m = escMonitor {
            NSEvent.removeMonitor(m)
            escMonitor = nil
        }
    }
}

// MARK: - 独立弹窗窗口（保留隔离 dataStore / window.opener，不刷新主网页）
final class PopupWindowController: NSObject, ObservableObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    private static let windowRegistry = NSMapTable<NSWindow, PopupWindowController>.weakToWeakObjects()

    static func controller(for window: NSWindow?) -> PopupWindowController? {
        guard let window = window else { return nil }
        return windowRegistry.object(forKey: window)
    }

    static func activeController() -> PopupWindowController? {
        controller(for: NSApp.keyWindow)
    }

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
        Self.windowRegistry.setObject(self, forKey: win)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        BuiltInShortcutState.shared.syncPopupFocus()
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

    func reload(force: Bool = false) {
        if webView.url != nil {
            BrowserSession.log("\(accountLabel): popup reload(force=\(force)) \(webView.url?.absoluteString ?? "")")
            if force {
                webView.reloadFromOrigin()
            } else {
                webView.reload()
            }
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

    func windowDidBecomeKey(_ notification: Notification) {
        BuiltInShortcutState.shared.syncPopupFocus()
    }

    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async {
            BuiltInShortcutState.shared.syncPopupFocus()
        }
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
        let oldWindow = window
        let callback = onClose
        onClose = nil
        window = nil
        if let w = oldWindow {
            Self.windowRegistry.removeObject(forKey: w)
        }
        DispatchQueue.main.async {
            BuiltInShortcutState.shared.syncPopupFocus()
        }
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
                .help("刷新（⌘R，强制刷新 ⌘⇧R）")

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

// MARK: - 单账号隔离会话内的单个标签页
final class BrowserTab: ObservableObject, Identifiable {
    let id = UUID()
    let webView: WKWebView

    @Published var title: String
    @Published var currentURL: String = ""
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var isNewTabPage: Bool

    var onStateChange: (() -> Void)?

    private var urlObservation: NSKeyValueObservation?
    private var titleObservation: NSKeyValueObservation?
    private var backObservation: NSKeyValueObservation?
    private var forwardObservation: NSKeyValueObservation?
    private var loadingObservation: NSKeyValueObservation?

    init(webView: WKWebView, isNewTabPage: Bool = false, initialTitle: String = "新标签页") {
        self.webView = webView
        self.isNewTabPage = isNewTabPage
        self.title = initialTitle

        urlObservation = webView.observe(\.url, options: [.initial, .new]) { [weak self] w, _ in
            let str = w.url?.absoluteString ?? ""
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.currentURL != str {
                    self.currentURL = str
                }
                if let scheme = w.url?.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                    self.isNewTabPage = false
                }
                self.onStateChange?()
            }
        }
        titleObservation = webView.observe(\.title, options: [.initial, .new]) { [weak self] w, _ in
            let t = (w.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                guard let self = self else { return }
                if !t.isEmpty {
                    self.title = t
                } else if self.isNewTabPage {
                    self.title = "新标签页"
                } else if let host = w.url?.host, !host.isEmpty {
                    self.title = host
                }
            }
        }
        backObservation = webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.canGoBack
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.canGoBack = v
                self.onStateChange?()
            }
        }
        forwardObservation = webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.canGoForward
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.canGoForward = v
                self.onStateChange?()
            }
        }
        loadingObservation = webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.isLoading
            DispatchQueue.main.async {
                self?.isLoading = v
            }
        }
    }

    var displayTitle: String {
        if isNewTabPage { return "新标签页" }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        if let u = URL(string: currentURL), let h = u.host, !h.isEmpty { return h }
        return isLoading ? "加载中…" : "新标签页"
    }

    func stop() {
        onStateChange = nil
        urlObservation?.invalidate()
        titleObservation?.invalidate()
        backObservation?.invalidate()
        forwardObservation?.invalidate()
        loadingObservation?.invalidate()
        urlObservation = nil
        titleObservation = nil
        backObservation = nil
        forwardObservation = nil
        loadingObservation = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: WebDownloadManager.handlerName)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: DownloadableWKWebView.contextLinkHandlerName)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
    }
}

// MARK: - 单账号隔离会话：按账号 UUID 持久化 WKWebsiteDataStore + 自动落盘 + 多标签页
final class BrowserSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    static let safariDesktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15"

    static let muteControlScript = """
    (function(){
      if (window.__museSetMuted) return;
      window.__museMuted = false;
      function applyMuteToEl(el, muted) {
        try {
          if (!el || (el.tagName !== 'AUDIO' && el.tagName !== 'VIDEO')) return;
          if (muted) {
            if (!el.dataset.__musePrevMuted) el.dataset.__musePrevMuted = el.muted ? '1' : '0';
            el.muted = true;
          } else if (el.dataset.__musePrevMuted !== undefined) {
            el.muted = (el.dataset.__musePrevMuted === '1');
            delete el.dataset.__musePrevMuted;
          } else {
            el.muted = false;
          }
        } catch (e) {}
      }
      function sweep(muted) {
        try {
          document.querySelectorAll('audio,video').forEach(function(el){ applyMuteToEl(el, muted); });
        } catch (e) {}
      }
      window.__museSetMuted = function(flag) {
        window.__museMuted = !!flag;
        sweep(window.__museMuted);
      };
      document.addEventListener('play', function(ev) {
        if (window.__museMuted && ev && ev.target) applyMuteToEl(ev.target, true);
      }, true);
      var obs = new MutationObserver(function(muts) {
        if (!window.__museMuted) return;
        for (var i = 0; i < muts.length; i++) {
          var added = muts[i].addedNodes;
          for (var j = 0; j < added.length; j++) {
            var n = added[j];
            if (!n || n.nodeType !== 1) continue;
            if (n.tagName === 'AUDIO' || n.tagName === 'VIDEO') applyMuteToEl(n, true);
            else if (n.querySelectorAll) n.querySelectorAll('audio,video').forEach(function(el){ applyMuteToEl(el, true); });
          }
        }
      });
      if (document.documentElement) obs.observe(document.documentElement, { childList: true, subtree: true });
      else document.addEventListener('DOMContentLoaded', function(){ obs.observe(document.documentElement, { childList: true, subtree: true }); });
    })();
    """

    let email: String
    let cookiePath: String?
    let isBlank: Bool
    let site: String
    let defaultURL: String
    private let dataStore: WKWebsiteDataStore
    private let storeID: UUID
    private var loginCheckWork: DispatchWorkItem?
    private var popups: [UUID: PopupWindowController] = [:]
    private weak var primaryTab: BrowserTab?
    private(set) var museSidebarWebView: WKWebView?
    private var museSidebarLoadingObs: NSKeyValueObservation?
    private var isRestoringTabs = false
    private(set) var appliedProxyRaw: String = ""
    private(set) var sidecarSlotPort: Int? = nil

    @Published private(set) var tabs: [BrowserTab] = []
    @Published var activeTabID: UUID = UUID()
    @Published var focusURLRequestID: Int = 0
    @Published var currentURL: String = ""
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isMuseSidebarOpen: Bool = false
    @Published var isMuseSidebarLoading: Bool = false
    @Published var isMuted: Bool = false
    @Published var isFindBarVisible: Bool = false
    @Published var findQuery: String = ""
    @Published var findMatchCase: Bool = false
    @Published var findStatusText: String = ""
    @Published var focusFindRequestID: Int = 0

    var onLoginChecked: ((Bool) -> Void)?
    var onError: ((String) -> Void)?
    var onStatus: ((String) -> Void)?
    var onGoogleUsageExtracted: (([String: Any]) -> Void)?

    lazy var downloadManager = WebDownloadManager(ownerSession: self)

    var activeTab: BrowserTab {
        if let found = tabs.first(where: { $0.id == activeTabID }) {
            return found
        }
        if let first = tabs.first {
            return first
        }
        let created = createTab(isNewTabPage: isBlank || defaultURL.isEmpty)
        tabs = [created]
        primaryTab = created
        activeTabID = created.id
        return created
    }

    var webView: WKWebView {
        activeTab.webView
    }

    private func makeConfiguredWebView() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = dataStore
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        cfg.userContentController.addUserScript(WKUserScript(
            source: WebDownloadManager.injectedScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        cfg.userContentController.add(WeakScriptMessageHandler(downloadManager), name: WebDownloadManager.handlerName)
        cfg.userContentController.addUserScript(WKUserScript(
            source: DownloadableWKWebView.contextLinkScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        cfg.userContentController.add(ContextLinkMessageHandler.shared, name: DownloadableWKWebView.contextLinkHandlerName)
        cfg.userContentController.addUserScript(WKUserScript(
            source: Self.muteControlScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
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
        wv.ownerSession = self
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.autoresizingMask = [.width, .height]
        return wv
    }

    private func createTab(isNewTabPage: Bool) -> BrowserTab {
        let wv = makeConfiguredWebView()
        let tab = BrowserTab(
            webView: wv,
            isNewTabPage: isNewTabPage,
            initialTitle: isNewTabPage ? "新标签页" : (site == "muse" ? "Muse" : (site == "google" ? "Google" : "新标签页"))
        )
        tab.onStateChange = { [weak self, weak tab] in
            guard let self = self, let tab = tab, tab.id == self.activeTabID else { return }
            self.syncToolbarFromActiveTab(tab)
        }
        return tab
    }

    private func syncToolbarFromActiveTab(_ tab: BrowserTab) {
        if currentURL != tab.currentURL {
            currentURL = tab.currentURL
        }
        if canGoBack != tab.canGoBack {
            canGoBack = tab.canGoBack
        }
        if canGoForward != tab.canGoForward {
            canGoForward = tab.canGoForward
        }
    }

    @discardableResult
    func newTab(url: String? = nil, focusAddressBar: Bool = true) -> BrowserTab {
        let target = url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let tab = createTab(isNewTabPage: target.isEmpty)
        tabs.append(tab)
        activeTabID = tab.id
        syncToolbarFromActiveTab(tab)
        if !target.isEmpty {
            _ = navigate(target, in: tab)
        } else if focusAddressBar {
            focusURLRequestID += 1
        }
        if !isRestoringTabs {
            saveTabsState()
        }
        Self.log("\(email): newTab id=\(tab.id.uuidString.prefix(8)) total=\(tabs.count) url=\(target)")
        return tab
    }

    func selectTab(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        activeTabID = tab.id
        syncToolbarFromActiveTab(tab)
        if !isRestoringTabs {
            saveTabsState()
        }
    }

    func closeTab(_ id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        if tabs.count <= 1 {
            let old = tabs[idx]
            if old.isNewTabPage && old.currentURL.isEmpty { return }
            let replacement = createTab(isNewTabPage: true)
            tabs = [replacement]
            primaryTab = replacement
            activeTabID = replacement.id
            syncToolbarFromActiveTab(replacement)
            focusURLRequestID += 1
            old.stop()
            saveTabsState()
            Self.log("\(email): reset last tab to new tab page")
            return
        }
        let removed = tabs.remove(at: idx)
        if primaryTab?.id == removed.id {
            primaryTab = tabs.first
        }
        if activeTabID == removed.id {
            let nextIdx = min(idx, tabs.count - 1)
            let nextTab = tabs[nextIdx]
            activeTabID = nextTab.id
            syncToolbarFromActiveTab(nextTab)
        }
        removed.stop()
        saveTabsState()
        Self.log("\(email): closeTab id=\(id.uuidString.prefix(8)) remaining=\(tabs.count)")
    }

    func requestFocusAddressBar() {
        focusURLRequestID += 1
    }

    func utilityTargetWebView() -> WKWebView {
        if let sideWV = museSidebarWebView,
           let responder = NSApp.keyWindow?.firstResponder as? NSView,
           responder === sideWV || responder.isDescendant(of: sideWV) {
            return sideWV
        }
        return activeTab.webView
    }

    func openFindBar() {
        isFindBarVisible = true
        focusFindRequestID += 1
    }

    func closeFindBar() {
        isFindBarVisible = false
        findStatusText = ""
    }

    func performFind(backwards: Bool = false) {
        let q = findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            findStatusText = ""
            return
        }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = findMatchCase
        config.wraps = true
        activeTab.webView.find(q, configuration: config) { [weak self] result in
            DispatchQueue.main.async {
                self?.findStatusText = result.matchFound ? "" : "无匹配"
            }
        }
    }

    private struct PersistedTabs: Codable {
        let activeIndex: Int
        let urls: [String]
    }

    private func tabsStateURL() -> URL {
        AppPaths.webDataDir(email).appendingPathComponent("tabs.json")
    }

    func saveTabsState() {
        guard !isBlank, !isRestoringTabs else { return }
        var urls: [String] = []
        var activeIdx = 0
        for tab in tabs {
            let raw = (tab.webView.url?.absoluteString ?? tab.currentURL).trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = raw.lowercased()
            guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { continue }
            if tab.id == activeTabID {
                activeIdx = urls.count
            }
            urls.append(raw)
        }
        let fileURL = tabsStateURL()
        guard !urls.isEmpty else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        let payload = PersistedTabs(activeIndex: min(activeIdx, max(0, urls.count - 1)), urls: urls)
        if let data = try? JSONEncoder().encode(payload) {
            try? FileManager.default.createDirectory(at: AppPaths.webDataDir(email), withIntermediateDirectories: true)
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    @discardableResult
    func restoreTabsStateIfAvailable() -> Bool {
        guard !isBlank else { return false }
        let fileURL = tabsStateURL()
        guard let data = try? Data(contentsOf: fileURL),
              let payload = try? JSONDecoder().decode(PersistedTabs.self, from: data) else {
            return false
        }
        let validURLs = payload.urls
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { u in
                let lower = u.lowercased()
                return lower.hasPrefix("http://") || lower.hasPrefix("https://")
            }
        guard !validURLs.isEmpty else { return false }
        isRestoringTabs = true
        let first = primaryTab ?? activeTab
        _ = navigate(validURLs[0], in: first)
        for u in validURLs.dropFirst() {
            _ = newTab(url: u, focusAddressBar: false)
        }
        let targetIdx = min(max(0, payload.activeIndex), tabs.count - 1)
        if targetIdx >= 0 && targetIdx < tabs.count {
            selectTab(tabs[targetIdx].id)
        }
        isRestoringTabs = false
        Self.log("\(email): restored \(validURLs.count) tabs (activeIndex=\(targetIdx))")
        return true
    }

    func ensureMuseSidebarWebView() -> WKWebView {
        if let existing = museSidebarWebView {
            return existing
        }
        let wv = makeConfiguredWebView()
        museSidebarWebView = wv
        museSidebarLoadingObs = wv.observe(\.isLoading, options: [.initial, .new]) { [weak self] w, _ in
            let loading = w.isLoading
            DispatchQueue.main.async {
                self?.isMuseSidebarLoading = loading
            }
        }
        if let url = URL(string: "https://muse.ai/") {
            Self.log("\(email): load muse sidebar \(url.absoluteString)")
            wv.load(URLRequest(url: url))
        }
        return wv
    }

    func openMuseSidebar() {
        _ = ensureMuseSidebarWebView()
        isMuseSidebarOpen = true
    }

    func toggleMuseSidebar() {
        let next = !isMuseSidebarOpen
        if next {
            _ = ensureMuseSidebarWebView()
        }
        isMuseSidebarOpen = next
    }

    func expandMuseSidebarToMainTab() {
        let raw = (museSidebarWebView?.url?.absoluteString ?? "https://muse.ai/").trimmingCharacters(in: .whitespacesAndNewlines)
        let target = raw.isEmpty ? "https://muse.ai/" : raw
        let normalized = target.hasSuffix("/") ? String(target.dropLast()) : target
        if let existing = tabs.first(where: {
            let u = ($0.webView.url?.absoluteString ?? $0.currentURL).trimmingCharacters(in: .whitespacesAndNewlines)
            let normU = u.hasSuffix("/") ? String(u.dropLast()) : u
            return !normU.isEmpty && normU == normalized
        }) {
            selectTab(existing.id)
        } else {
            _ = newTab(url: target, focusAddressBar: false)
        }
        isMuseSidebarOpen = false
        onStatus?("已在主标签页打开 Muse")
    }

    func goHomeMuseSidebar() {
        let wv = ensureMuseSidebarWebView()
        if let url = URL(string: "https://muse.ai/") {
            Self.log("\(email): muse sidebar home \(url.absoluteString)")
            wv.load(URLRequest(url: url))
        }
    }

    func reloadMuseSidebar() {
        guard let wv = museSidebarWebView else {
            _ = ensureMuseSidebarWebView()
            return
        }
        if wv.url != nil {
            wv.reload()
        } else {
            goHomeMuseSidebar()
        }
    }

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
        _ = reloadProxyConfig()
        let firstTab = createTab(isNewTabPage: isBlank || self.defaultURL.isEmpty)
        self.tabs = [firstTab]
        self.primaryTab = firstTab
        self.activeTabID = firstTab.id
    }

    @discardableResult
    func reloadProxyConfig() -> String? {
        let raw = AccountProxyStore.proxyString(for: email)
        let sidecar = MihomoSidecarManager.shared
        if sidecar.mode == .sidecar,
           sidecar.state.isRunning,
           let targetNode = sidecar.resolveNodeName(for: raw) {
            let slot = sidecar.slotPort(for: email)
            let sw = sidecar.selectNodeSync(slotPort: slot, nodeName: targetNode, closeExisting: true)
            if sw.0, let port = NWEndpoint.Port(rawValue: UInt16(slot)) {
                let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host("127.0.0.1"), port: port)
                dataStore.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: nil)]
                sidecarSlotPort = slot
                appliedProxyRaw = raw
                Self.log("\(email): bound sidecar slot :\(slot) -> \(targetNode)")
                return nil
            } else {
                Self.log("\(email): sidecar slot switch failed: \(sw.1 ?? "unknown"), falling back")
            }
        }
        sidecarSlotPort = nil
        let parsed = AccountProxyStore.buildProxyConfiguration(from: raw)
        if let err = parsed.error {
            Self.log("\(email): invalid proxy config '\(raw)': \(err)")
            return err
        }
        if let cfg = parsed.config {
            dataStore.proxyConfigurations = [cfg]
            appliedProxyRaw = raw
            Self.log("\(email): applied proxy config")
        } else {
            dataStore.proxyConfigurations = []
            appliedProxyRaw = ""
        }
        return nil
    }

    func applyMuteState(to webView: WKWebView) {
        let js = "if(window.__museSetMuted){window.__museSetMuted(\(isMuted ? "true" : "false"));}"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        for tab in tabs {
            applyMuteState(to: tab.webView)
        }
        if let side = museSidebarWebView {
            applyMuteState(to: side)
        }
        onStatus?(muted ? "已静音当前账号音视频元素" : "已取消静音")
    }

    func toggleMute() {
        setMuted(!isMuted)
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
        let tab = primaryTab ?? activeTab
        tab.isNewTabPage = false
        tab.currentURL = url.absoluteString
        if tab.id == activeTabID {
            currentURL = url.absoluteString
        }
        Self.log("\(email): load \(url.absoluteString)")
        tab.webView.load(URLRequest(url: url))
    }

    func loadDefault() {
        let target = defaultURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let tab = primaryTab ?? activeTab
        guard !target.isEmpty else {
            tab.isNewTabPage = true
            Self.log("\(email): no defaultURL for site=\(site), stay blank")
            return
        }
        if !navigate(target, in: tab) && site == "muse" {
            loadMuse()
        }
    }

    @discardableResult
    func navigate(_ input: String, in targetTab: BrowserTab? = nil) -> Bool {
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
        let tab = targetTab ?? activeTab
        tab.isNewTabPage = false
        tab.currentURL = url.absoluteString
        if tab.id == activeTabID {
            currentURL = url.absoluteString
        }
        Self.log("\(email): navigate \(url.absoluteString) (tab=\(tab.id.uuidString.prefix(8)))")
        tab.webView.load(URLRequest(url: url))
        return true
    }

    func reload(force: Bool = false) {
        let tab = activeTab
        if tab.isNewTabPage && tab.webView.url == nil {
            return
        }
        if tab.webView.url != nil {
            Self.log("\(email): reload(force=\(force)) \(tab.webView.url?.absoluteString ?? "") (tab=\(tab.id.uuidString.prefix(8)))")
            if force {
                tab.webView.reloadFromOrigin()
            } else {
                tab.webView.reload()
            }
        } else if !tab.currentURL.isEmpty {
            _ = navigate(tab.currentURL, in: tab)
        } else if !isBlank {
            loadDefault()
        }
    }

    func goBack() {
        let tab = activeTab
        if tab.webView.canGoBack { tab.webView.goBack() }
    }

    func goForward() {
        let tab = activeTab
        if tab.webView.canGoForward { tab.webView.goForward() }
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

    private func museWebView(preferring target: WKWebView? = nil) -> WKWebView? {
        if let target = target,
           let host = target.url?.host?.lowercased(),
           host.contains("muse.ai") {
            return target
        }
        if let host = activeTab.webView.url?.host?.lowercased(), host.contains("muse.ai") {
            return activeTab.webView
        }
        if let tabWV = tabs.first(where: { ($0.webView.url?.host?.lowercased() ?? "").contains("muse.ai") })?.webView {
            return tabWV
        }
        if let sideWV = museSidebarWebView,
           let host = sideWV.url?.host?.lowercased(),
           host.contains("muse.ai") {
            return sideWV
        }
        return nil
    }

    // 自动持久化：实时 cookie 写回 txt + 仅在 muse.ai 域名下把 localStorage 写回 data/webdata/<账号>/
    func autoPersist(from preferredWebView: WKWebView? = nil, completion: (() -> Void)? = nil) {
        guard !isBlank else { completion?(); return }
        autoPersistCookiesOnly { [weak self] in
            guard let self = self else { completion?(); return }
            guard let museWV = self.museWebView(preferring: preferredWebView) else {
                completion?()
                return
            }
            museWV.evaluateJavaScript("JSON.stringify(Object.fromEntries(Object.entries(localStorage)))") { res, _ in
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
        guard let museWV = museWebView() else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        museWV.evaluateJavaScript("JSON.stringify(Object.fromEntries(Object.entries(localStorage)))") { res, _ in
            let valid: String?
            if let json = res as? String, !json.isEmpty, json != "{}" {
                valid = json
            } else {
                valid = nil
            }
            DispatchQueue.main.async { completion(valid) }
        }
    }

    private func updateTabURL(for webView: WKWebView) {
        guard let u = webView.url?.absoluteString, !u.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if let tab = self.tabs.first(where: { $0.webView === webView }) {
                tab.currentURL = u
                if let scheme = webView.url?.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                    tab.isNewTabPage = false
                }
                if tab.id == self.activeTabID {
                    self.currentURL = u
                }
            } else if webView === self.activeTab.webView {
                self.currentURL = u
            }
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        updateTabURL(for: webView)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        updateTabURL(for: webView)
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

    private func shouldOpenInPopup(url: URL?, windowFeatures: WKWindowFeatures) -> Bool {
        // 1. JS window.open() 空白窗（常用于支付/SSO/下载中转，必须保留 window.opener）
        guard let url = url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return true
        }
        // 2. 显式指定了小尺寸的弹窗
        if let w = windowFeatures.width?.doubleValue, w > 0, w < 1050 {
            return true
        }
        if let h = windowFeatures.height?.doubleValue, h > 0, h < 850 {
            return true
        }
        // 3. 常见 OAuth / SSO / 账户中心域名与路径
        let host = url.host?.lowercased() ?? ""
        let path = url.path.lowercased()
        let oauthHosts = [
            "accounts.google.com", "accountscenter.meta.com", "auth.meta.com",
            "login.microsoftonline.com", "login.live.com", "appleid.apple.com",
            "facebook.com", "instagram.com", "meta.com"
        ]
        if oauthHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            if host.contains("meta.com") || host.contains("accounts.google.com")
                || host.contains("login.") || host.contains("appleid.")
                || path.contains("oauth") || path.contains("login") || path.contains("signin") || path.contains("auth") {
                return true
            }
        }
        if path.contains("/oauth") || path.contains("/signin") || path.contains("/v3/signin") {
            return true
        }
        return false
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        let targetURL = navigationAction.request.url
        if shouldOpenInPopup(url: targetURL, windowFeatures: windowFeatures) {
            return openPopup(configuration: configuration, initialURL: targetURL)
        }
        if let urlStr = targetURL?.absoluteString, !urlStr.isEmpty {
            Self.log("\(email): open target=_blank in newTab \(urlStr)")
            newTab(url: urlStr, focusAddressBar: false)
        }
        return nil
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
        updateTabURL(for: webView)
        if isMuted {
            applyMuteState(to: webView)
        }
        if let u = webView.url?.absoluteString, !u.isEmpty {
            if !isBlank && site == "google" && u.lowercased().contains("gemini.google.com/usage") {
                scheduleUsageCapture(attempt: 1, targetWebView: webView)
            }
        }
        autoPersist(from: webView)
        if tabs.contains(where: { $0.webView === webView }) {
            saveTabsState()
        }
        if primaryTab?.webView === webView {
            loginCheckWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.checkLogin(attempt: 1) }
            loginCheckWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
        }
    }

    private func scheduleUsageCapture(attempt: Int, targetWebView: WKWebView? = nil) {
        guard attempt <= 8 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 1 ? 1.8 : 1.0)) { [weak self] in
            guard let self = self else { return }
            let wv = targetWebView ?? self.activeTab.webView
            let cur = wv.url?.absoluteString.lowercased() ?? ""
            guard cur.contains("gemini.google.com/usage") else { return }
            GeminiUsageProbe.extractFromWebView(wv) { [weak self] parsed in
                guard let self = self else { return }
                if let parsed = parsed {
                    self.onGoogleUsageExtracted?(parsed)
                } else {
                    self.scheduleUsageCapture(attempt: attempt + 1, targetWebView: wv)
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
        let targetWV = primaryTab?.webView ?? activeTab.webView
        targetWV.evaluateJavaScript(js) { [weak self] res, err in
            guard let self = self else { return }
            let ok = (res as? Bool) ?? false
            let url = targetWV.url?.absoluteString ?? ""
            if ok || attempt >= 3 {
                Self.log("\(self.email): loginOk=\(ok) site=\(self.site) attempt=\(attempt) url=\(url) err=\(err?.localizedDescription ?? "")")
                if ok { self.autoPersist(from: targetWV) }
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
        if persist && !isBlank { saveTabsState() }
        let activePopups = Array(popups.values)
        popups.removeAll()
        for p in activePopups { p.close() }
        if persist && !isBlank { autoPersist() }
        museSidebarLoadingObs?.invalidate()
        museSidebarLoadingObs = nil
        if let sideWV = museSidebarWebView {
            sideWV.configuration.userContentController.removeScriptMessageHandler(forName: WebDownloadManager.handlerName)
            sideWV.configuration.userContentController.removeScriptMessageHandler(forName: DownloadableWKWebView.contextLinkHandlerName)
            sideWV.navigationDelegate = nil
            sideWV.uiDelegate = nil
            sideWV.stopLoading()
            sideWV.removeFromSuperview()
            museSidebarWebView = nil
        }
        let allTabs = tabs
        tabs.removeAll()
        primaryTab = nil
        for tab in allTabs {
            tab.stop()
        }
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
        if let old = sessions.removeValue(forKey: email) {
            old.stop()
        }
        let s = BrowserSession(email: email, cookiePath: cookiePath, site: site, defaultURL: defaultURL)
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
                } else if !s.restoreTabsStateIfAvailable() {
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

// MARK: - SwiftUI 承载 WKWebView（支持单 Tab 或当前激活 Tab）
struct IsolatedBrowserView: NSViewRepresentable {
    let session: BrowserSession?
    let webView: WKWebView?

    init(session: BrowserSession?, webView: WKWebView? = nil) {
        self.session = session
        self.webView = webView
    }

    func makeNSView(context: Context) -> NSView {
        guard let target = webView ?? session?.webView else {
            let v = NSView()
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            return v
        }
        target.removeFromSuperview()
        return target
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        nsView.removeFromSuperview()
    }
}
