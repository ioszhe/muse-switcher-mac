import Foundation
import SwiftUI
import CryptoKit
import Security
import zlib

// MARK: - WebDAV 配置（仅本地保存，不随同步包上传）
struct WebDavConfig: Codable, Equatable {
    var url: String = ""
    var username: String = ""
    var password: String = ""
    var remotePath: String = "MuseSwitcher/accounts.musesync"
    var syncPassword: String = ""
    var deviceName: String = WebDavConfig.defaultDeviceName
    var lastSyncAt: Int = 0

    static var defaultDeviceName: String {
        let n = (Host.current().localizedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? "Mac" : String(n.prefix(60))
    }

    var effectiveDeviceName: String {
        let n = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? Self.defaultDeviceName : String(n.prefix(60))
    }

    enum CodingKeys: String, CodingKey {
        case url, username, password, remotePath, syncPassword, deviceName, lastSyncAt
    }

    init(url: String = "", username: String = "", password: String = "",
         remotePath: String = "MuseSwitcher/accounts.musesync", syncPassword: String = "",
         deviceName: String = "", lastSyncAt: Int = 0) {
        self.url = url
        self.username = username
        self.password = password
        self.remotePath = remotePath
        self.syncPassword = syncPassword
        self.deviceName = deviceName.isEmpty ? Self.defaultDeviceName : deviceName
        self.lastSyncAt = lastSyncAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        remotePath = try c.decodeIfPresent(String.self, forKey: .remotePath) ?? "MuseSwitcher/accounts.musesync"
        syncPassword = try c.decodeIfPresent(String.self, forKey: .syncPassword) ?? ""
        let dn = try c.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        deviceName = dn.isEmpty ? Self.defaultDeviceName : dn
        lastSyncAt = try c.decodeIfPresent(Int.self, forKey: .lastSyncAt) ?? 0
    }

    static var fileURL: URL {
        AppPaths.dataDir.appendingPathComponent("webdav.json")
    }

    static func load() -> WebDavConfig {
        guard let data = try? Data(contentsOf: fileURL),
              let cfg = try? JSONDecoder().decode(WebDavConfig.self, from: data) else {
            return WebDavConfig()
        }
        return cfg
    }

    func save() throws {
        let fm = FileManager.default
        try? fm.createDirectory(at: AppPaths.dataDir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(self)
        let url = Self.fileURL
        try data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    var isReady: Bool {
        !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !remotePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        syncPassword.count >= 4
    }

    func normalizedBaseURL() -> URL? {
        var raw = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return nil }
        if !raw.contains("://") { raw = "https://" + raw }
        if !raw.hasSuffix("/") { raw += "/" }
        return URL(string: raw)
    }

    func pathSegments() -> [String] {
        let cleaned = remotePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        return cleaned.split(separator: "/").map { String($0) }.filter { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    func targetURL() -> URL? {
        guard let base = normalizedBaseURL() else { return nil }
        let segs = pathSegments()
        guard !segs.isEmpty else { return nil }
        var u = base
        for s in segs {
            u = u.appendingPathComponent(s, isDirectory: false)
        }
        return u
    }

    func parentDirURLs() -> [URL] {
        guard let base = normalizedBaseURL() else { return [] }
        let segs = pathSegments()
        guard segs.count > 1 else { return [] }
        var u = base
        var dirs: [URL] = []
        for s in segs.dropLast() {
            u = u.appendingPathComponent(s, isDirectory: true)
            dirs.append(u)
        }
        return dirs
    }
}

// MARK: - 跨端加密信封（Mac Swift 与 Android Kotlin 100% 互通）
// 格式: "MSYNC01\0" (8B) + salt (16B) + nonce (12B) + AES-256-GCM(gzip(json)) + tag (16B)
// KDF : PBKDF2-HMAC-SHA256, 100000 iterations, 32B key; AAD = magic
enum MuseSyncCryptoError: LocalizedError {
    case emptyPassword
    case badFormat
    case badKey
    case decryptFailed
    case compressFailed

    var errorDescription: String? {
        switch self {
        case .emptyPassword: return "请先设置至少 4 位的同步加密密码"
        case .badFormat: return "远端文件不是有效的 .musesync 同步包"
        case .badKey: return "密钥派生失败"
        case .decryptFailed: return "解密失败：同步加密密码不正确或文件已损坏"
        case .compressFailed: return "数据压缩/解压失败"
        }
    }
}

enum MuseSyncCrypto {
    static let magic = Data([0x4D, 0x53, 0x59, 0x4E, 0x43, 0x30, 0x31, 0x00]) // "MSYNC01\0"
    static let saltLen = 16
    static let nonceLen = 12
    static let tagLen = 16
    static let iterations: UInt32 = 100_000

    static func deriveKey(password: String, salt: Data) throws -> SymmetricKey {
        // 标准 RFC 2898 PBKDF2-HMAC-SHA256（dkLen = 32，单块 INT_32_BE(1)），与 Android PBKDF2WithHmacSHA256 完全一致
        let hmacKey = SymmetricKey(data: Data(password.utf8))
        var blockInput = Data(salt)
        blockInput.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        var u = Data(HMAC<SHA256>.authenticationCode(for: blockInput, using: hmacKey))
        var t = u
        for _ in 1..<iterations {
            u = Data(HMAC<SHA256>.authenticationCode(for: u, using: hmacKey))
            for i in 0..<32 {
                t[i] ^= u[i]
            }
        }
        return SymmetricKey(data: t)
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    static func gzip(_ input: Data) throws -> Data {
        var stream = z_stream()
        let initRc = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            15 + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initRc == Z_OK else { throw MuseSyncCryptoError.compressFailed }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16_384
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let ok: Bool = input.withUnsafeBytes { inBuf in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBuf.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            repeat {
                let status: Int32 = buffer.withUnsafeMutableBytes { outBuf in
                    stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return deflate(&stream, Z_FINISH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 { output.append(buffer, count: produced) }
                if status == Z_STREAM_ERROR { return false }
            } while stream.avail_out == 0
            return true
        }
        guard ok else { throw MuseSyncCryptoError.compressFailed }
        return output
    }

    static func gunzip(_ input: Data) throws -> Data {
        guard !input.isEmpty else { throw MuseSyncCryptoError.compressFailed }
        var stream = z_stream()
        let initRc = inflateInit2_(
            &stream,
            15 + 16,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initRc == Z_OK else { throw MuseSyncCryptoError.compressFailed }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 32_768
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let ok: Bool = input.withUnsafeBytes { inBuf in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBuf.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            var status: Int32 = Z_OK
            repeat {
                status = buffer.withUnsafeMutableBytes { outBuf in
                    stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 { output.append(buffer, count: produced) }
                if status == Z_NEED_DICT || status == Z_DATA_ERROR || status == Z_MEM_ERROR || status == Z_STREAM_ERROR {
                    return false
                }
            } while status != Z_STREAM_END && (stream.avail_out == 0 || stream.avail_in > 0)
            return status == Z_STREAM_END
        }
        guard ok else { throw MuseSyncCryptoError.compressFailed }
        return output
    }

    static func encrypt(jsonData: Data, password: String) throws -> Data {
        guard password.count >= 4 else { throw MuseSyncCryptoError.emptyPassword }
        let compressed = try gzip(jsonData)
        let salt = randomBytes(saltLen)
        let nonceBytes = randomBytes(nonceLen)
        let key = try deriveKey(password: password, salt: salt)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let sealed = try AES.GCM.seal(compressed, using: key, nonce: nonce, authenticating: magic)

        var out = Data()
        out.append(magic)
        out.append(salt)
        out.append(nonceBytes)
        out.append(sealed.ciphertext)
        out.append(sealed.tag)
        return out
    }

    static func decrypt(blob: Data, password: String) throws -> Data {
        guard password.count >= 4 else { throw MuseSyncCryptoError.emptyPassword }
        let minLen = magic.count + saltLen + nonceLen + tagLen
        guard blob.count > minLen, blob.prefix(magic.count) == magic else {
            throw MuseSyncCryptoError.badFormat
        }
        var idx = magic.count
        let salt = blob.subdata(in: idx..<(idx + saltLen))
        idx += saltLen
        let nonceBytes = blob.subdata(in: idx..<(idx + nonceLen))
        idx += nonceLen
        let cipherAndTag = blob.subdata(in: idx..<blob.count)
        let ciphertext = cipherAndTag.prefix(cipherAndTag.count - tagLen)
        let tag = cipherAndTag.suffix(tagLen)

        let key = try deriveKey(password: password, salt: salt)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        do {
            let compressed = try AES.GCM.open(box, using: key, authenticating: magic)
            return try gunzip(compressed)
        } catch let err as MuseSyncCryptoError {
            throw err
        } catch {
            throw MuseSyncCryptoError.decryptFailed
        }
    }
}

// MARK: - WebDAV HTTP 客户端
enum WebDavError: LocalizedError {
    case invalidURL
    case httpStatus(Int, String)
    case missingRemoteFile
    case custom(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "WebDAV 地址或远程路径无效"
        case .missingRemoteFile:
            return "远端尚无同步文件（请先在一台设备上点「推送」）"
        case .httpStatus(let code, let detail):
            if code == 401 { return "HTTP 401：用户名或应用密码错误（坚果云需使用「应用密码」）" }
            if code == 403 { return "HTTP 403：没有访问权限" }
            if code == 404 { return "HTTP 404：路径不存在" }
            if code == 409 { return "HTTP 409：远端目录冲突，请检查 WebDAV 地址" }
            return "HTTP \(code)\(detail.isEmpty ? "" : "：\(detail)")"
        case .custom(let msg):
            return msg
        }
    }
}

enum WebDavClient {
    private static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 60
        return URLSession(configuration: cfg)
    }

    private static func applyAuth(_ req: inout URLRequest, cfg: WebDavConfig) {
        let user = cfg.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !user.isEmpty || !cfg.password.isEmpty {
            let raw = "\(user):\(cfg.password)"
            let encoded = Data(raw.utf8).base64EncodedString()
            req.setValue("Basic \(encoded)", forHTTPHeaderField: "Authorization")
        }
        req.setValue("MuseSwitcher-Mac/2.0", forHTTPHeaderField: "User-Agent")
    }

    static func testConnection(cfg: WebDavConfig, completion: @escaping (Result<String, Error>) -> Void) {
        guard let base = cfg.normalizedBaseURL() else {
            completion(.failure(WebDavError.invalidURL))
            return
        }
        var req = URLRequest(url: base)
        req.httpMethod = "PROPFIND"
        req.setValue("0", forHTTPHeaderField: "Depth")
        applyAuth(&req, cfg: cfg)
        makeSession().dataTask(with: req) { _, resp, err in
            if let err = err {
                completion(.failure(err))
                return
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (200...299).contains(code) {
                completion(.success("连接成功（HTTP \(code)）"))
            } else {
                completion(.failure(WebDavError.httpStatus(code, "连接检查失败")))
            }
        }.resume()
    }

    static func download(cfg: WebDavConfig, completion: @escaping (Result<Data?, Error>) -> Void) {
        guard let url = cfg.targetURL() else {
            completion(.failure(WebDavError.invalidURL))
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        applyAuth(&req, cfg: cfg)
        makeSession().dataTask(with: req) { data, resp, err in
            if let err = err {
                completion(.failure(err))
                return
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 {
                completion(.success(nil))
                return
            }
            guard (200...299).contains(code), let data = data else {
                completion(.failure(WebDavError.httpStatus(code, "下载失败")))
                return
            }
            completion(.success(data))
        }.resume()
    }

    private static func ensureDirs(_ dirs: [URL], cfg: WebDavConfig, index: Int, completion: @escaping (Result<Void, Error>) -> Void) {
        if index >= dirs.count {
            completion(.success(()))
            return
        }
        var req = URLRequest(url: dirs[index])
        req.httpMethod = "MKCOL"
        applyAuth(&req, cfg: cfg)
        makeSession().dataTask(with: req) { _, resp, err in
            if let err = err {
                completion(.failure(err))
                return
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            // 201 Created, 405 Already exists, 301/302/409 often returned by WebDAV servers if dir exists
            if (200...399).contains(code) || code == 405 || code == 409 {
                ensureDirs(dirs, cfg: cfg, index: index + 1, completion: completion)
            } else {
                completion(.failure(WebDavError.httpStatus(code, "创建目录失败")))
            }
        }.resume()
    }

    static func upload(cfg: WebDavConfig, data: Data, completion: @escaping (Result<Void, Error>) -> Void) {
        guard let url = cfg.targetURL() else {
            completion(.failure(WebDavError.invalidURL))
            return
        }
        ensureDirs(cfg.parentDirURLs(), cfg: cfg, index: 0) { res in
            switch res {
            case .failure(let err):
                completion(.failure(err))
            case .success:
                var req = URLRequest(url: url)
                req.httpMethod = "PUT"
                req.httpBody = data
                req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                applyAuth(&req, cfg: cfg)
                makeSession().dataTask(with: req) { _, resp, err in
                    if let err = err {
                        completion(.failure(err))
                        return
                    }
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if (200...299).contains(code) {
                        completion(.success(()))
                    } else {
                        completion(.failure(WebDavError.httpStatus(code, "上传失败")))
                    }
                }.resume()
            }
        }
    }
}

// MARK: - 同步弹窗 UI
struct WebDavSyncSheet: View {
    @ObservedObject var vm: VM
    @Environment(\.dismiss) private var dismiss

    @State private var cfg = WebDavConfig.load()
    @State private var working = false
    @State private var message = ""
    @State private var isError = false
    @State private var showForceConfirm = false
    @State private var showPasswords = false

    private func formatTime(_ ts: Int) -> String {
        guard ts > 0 else { return "从未同步" }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    private func saveCfg() -> Bool {
        do {
            try cfg.save()
            return true
        } catch {
            isError = true
            message = "保存配置失败：\(error.localizedDescription)"
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("WebDAV 账号同步").font(.system(size: 16, weight: .semibold))
                    Text("Mac 与 Android 共用加密同步包（AES-256-GCM），密码仅保存在本机")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text("上次：\(formatTime(cfg.lastSyncAt))")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.blue.opacity(0.06), in: Capsule())
            }

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("WebDAV 地址").font(.system(size: 11, weight: .medium))
                        Spacer()
                        Button("填入坚果云模板") {
                            cfg.url = "https://dav.jianguoyun.com/dav/"
                            if cfg.remotePath.isEmpty { cfg.remotePath = "MuseSwitcher/accounts.musesync" }
                        }
                        .font(.system(size: 10))
                        .buttonStyle(.link)
                    }
                    TextField("https://dav.jianguoyun.com/dav/", text: $cfg.url)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("用户名").font(.system(size: 11, weight: .medium))
                        TextField("邮箱或账号", text: $cfg.username)
                            .textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("WebDAV 密码 / 应用密码").font(.system(size: 11, weight: .medium))
                        if showPasswords {
                            TextField("坚果云请填应用密码", text: $cfg.password)
                                .textFieldStyle(.roundedBorder)
                        } else {
                            SecureField("坚果云请填应用密码", text: $cfg.password)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("远程文件路径").font(.system(size: 11, weight: .medium))
                        TextField("MuseSwitcher/accounts.musesync", text: $cfg.remotePath)
                            .textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("本机名称（记录创建来源）").font(.system(size: 11, weight: .medium))
                        TextField("如 Mac mini / MacBook", text: $cfg.deviceName)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("同步加密密码（至少 4 位，两端必须一致）").font(.system(size: 11, weight: .medium))
                        Spacer()
                        Toggle("显示密码", isOn: $showPasswords)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 10))
                    }
                    if showPasswords {
                        TextField("用于加密 Cookie 与账号信息", text: $cfg.syncPassword)
                            .textFieldStyle(.roundedBorder)
                    } else {
                        SecureField("用于加密 Cookie 与账号信息", text: $cfg.syncPassword)
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))

            if !message.isEmpty {
                HStack(spacing: 6) {
                    if working { ProgressView().scaleEffect(0.6) }
                    Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundColor(isError ? .red : .green)
                        .opacity(working ? 0 : 1)
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundColor(isError ? .red : .primary)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background((isError ? Color.red : Color.blue).opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 8) {
                let missingCount = vm.accounts.filter { $0.type != "blank" && $0.createdBy.isEmpty }.count
                if missingCount > 0 {
                    Button("将 \(missingCount) 个无来源老账号标记为本机") {
                        guard saveCfg() else { return }
                        working = true; isError = false; message = "正在批量标记老账号来源..."
                        vm.backfillCreatedBy(deviceName: cfg.effectiveDeviceName) { ok, msg in
                            working = false
                            isError = !ok
                            message = msg
                        }
                    }
                    .disabled(working)
                    .font(.system(size: 11))
                    .help("将所有没有记录创建来源的老账号批量填入「\(cfg.effectiveDeviceName)」")
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Button("测试连接") {
                    guard saveCfg() else { return }
                    working = true; isError = false; message = "正在测试连接..."
                    WebDavClient.testConnection(cfg: cfg) { res in
                        DispatchQueue.main.async {
                            working = false
                            switch res {
                            case .success(let msg):
                                isError = false; message = msg
                            case .failure(let err):
                                isError = true; message = err.localizedDescription
                            }
                        }
                    }
                }
                .disabled(working || cfg.url.trimmingCharacters(in: .whitespaces).isEmpty)

                Button("保存配置") {
                    if saveCfg() {
                        isError = false; message = "已保存到本机（权限 600）"
                    }
                }
                .disabled(working)

                Spacer()

                Button("覆盖上传") {
                    showForceConfirm = true
                }
                .disabled(working || !cfg.isReady)
                .help("不拉取远端，直接用本机当前账号覆盖远端同步包")

                Button("拉取并合并") {
                    guard saveCfg() else { return }
                    working = true; isError = false; message = "正在从 WebDAV 拉取..."
                    vm.webDavPull(cfg: cfg) { ok, msg, ts in
                        working = false
                        isError = !ok
                        message = msg
                        if ok, let ts = ts {
                            cfg.lastSyncAt = ts
                            try? cfg.save()
                        }
                    }
                }
                .disabled(working || !cfg.isReady)

                Button("推送（合并上传）") {
                    guard saveCfg() else { return }
                    working = true; isError = false; message = "正在保存运行态 Cookie 并合并上传..."
                    vm.webDavPush(cfg: cfg, forceOverwrite: false) { ok, msg, ts in
                        working = false
                        isError = !ok
                        message = msg
                        if ok, let ts = ts {
                            cfg.lastSyncAt = ts
                            try? cfg.save()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(working || !cfg.isReady)
            }

            HStack {
                Text("提示：不会上传本机 WebDAV 密码、临时空白页与运行日志。拉取更新后，已打开且被更新的账号页会自动释放以便重载最新 Cookie。")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Spacer()
                Button("关闭") { dismiss() }
            }
        }
        .padding(18)
        .frame(width: 560)
        .alert("确认覆盖远端同步包？", isPresented: $showForceConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认覆盖", role: .destructive) {
                guard saveCfg() else { return }
                working = true; isError = false; message = "正在覆盖上传..."
                vm.webDavPush(cfg: cfg, forceOverwrite: true) { ok, msg, ts in
                    working = false
                    isError = !ok
                    message = msg
                    if ok, let ts = ts {
                        cfg.lastSyncAt = ts
                        try? cfg.save()
                    }
                }
            }
        } message: {
            Text("将直接用本机账号覆盖远端文件「\(cfg.remotePath)」，不合并远端独有账号。")
        }
    }
}

// MARK: - VM 同步方法
extension VM {
    private func persistAllLiveSessions(completion: @escaping () -> Void) {
        let liveSessions = BrowserPool.shared.sessions.values.filter { !$0.isBlank }
        guard !liveSessions.isEmpty else {
            completion()
            return
        }
        let group = DispatchGroup()
        for s in liveSessions {
            group.enter()
            s.autoPersistCookiesOnly { group.leave() }
        }
        group.notify(queue: .main) {
            completion()
        }
    }

    private func tempManifestURL(prefix: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)_\(UUID().uuidString).json")
    }

    private func applySyncMergeResult(_ obj: [String: Any]) -> (ok: Bool, summary: String, ts: Int) {
        guard obj["ok"] as? Bool == true else {
            return (false, obj["error"] as? String ?? "合并失败", 0)
        }
        if let changed = obj["changedEmails"] as? [String], !changed.isEmpty {
            for em in changed {
                if BrowserPool.shared.session(for: em) != nil {
                    BrowserPool.shared.release(em, persist: false)
                    if activeSessionKey == em { activeSessionKey = nil }
                }
            }
        }
        let added = obj["added"] as? Int ?? 0
        let updated = obj["updated"] as? Int ?? 0
        let removed = obj["removed"] as? Int ?? 0
        let skipped = obj["skipped"] as? Int ?? 0
        let orderChanged = obj["orderChanged"] as? Bool ?? false
        let ts = obj["lastSyncAt"] as? Int ?? Int(Date().timeIntervalSince1970)
        loadInitial()
        cookieRevision += 1
        let summary = "新增 \(added) · 更新 \(updated) · 删除 \(removed) · 无变化 \(skipped)\(orderChanged ? " · 顺序已更新" : "")"
        status = "同步完成：\(summary)"
        return (true, summary, ts)
    }

    func webDavPull(cfg: WebDavConfig, completion: @escaping (Bool, String, Int?) -> Void) {
        WebDavClient.download(cfg: cfg) { [weak self] res in
            switch res {
            case .failure(let err):
                DispatchQueue.main.async { completion(false, err.localizedDescription, nil) }
            case .success(let maybeData):
                guard let blob = maybeData else {
                    DispatchQueue.main.async { completion(false, WebDavError.missingRemoteFile.localizedDescription, nil) }
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let jsonData = try MuseSyncCrypto.decrypt(blob: blob, password: cfg.syncPassword)
                        guard let tmpURL = self?.tempManifestURL(prefix: "musesync_in") else { return }
                        try jsonData.write(to: tmpURL, options: .atomic)
                        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmpURL.path)
                        Backend.shared.call("sync_merge", ["manifestPath": tmpURL.path, "applyRemoteOrderIfUntracked": true]) { [weak self] bRes in
                            try? FileManager.default.removeItem(at: tmpURL)
                            guard let self = self else { return }
                            switch bRes {
                            case .failure(let err):
                                completion(false, "后端合并失败：\(err.localizedDescription)", nil)
                            case .success(let obj):
                                let r = self.applySyncMergeResult(obj)
                                completion(r.ok, r.ok ? "拉取成功（\(r.summary)）" : r.summary, r.ok ? r.ts : nil)
                            }
                        }
                    } catch {
                        DispatchQueue.main.async { completion(false, error.localizedDescription, nil) }
                    }
                }
            }
        }
    }

    private func exportAndUpload(cfg: WebDavConfig, prefixNote: String, bumpOrder: Bool = false, completion: @escaping (Bool, String, Int?) -> Void) {
        let tmpOut = tempManifestURL(prefix: "musesync_out")
        Backend.shared.call("sync_export", ["manifestPath": tmpOut.path, "bumpOrder": bumpOrder]) { [weak self] eRes in
            switch eRes {
            case .failure(let err):
                try? FileManager.default.removeItem(at: tmpOut)
                completion(false, "导出失败：\(err.localizedDescription)", nil)
            case .success(let obj):
                guard obj["ok"] as? Bool == true else {
                    try? FileManager.default.removeItem(at: tmpOut)
                    completion(false, obj["error"] as? String ?? "导出失败", nil)
                    return
                }
                let count = obj["count"] as? Int ?? 0
                let ts = obj["exportedAt"] as? Int ?? Int(Date().timeIntervalSince1970)
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { try? FileManager.default.removeItem(at: tmpOut) }
                    do {
                        let jsonData = try Data(contentsOf: tmpOut)
                        let encrypted = try MuseSyncCrypto.encrypt(jsonData: jsonData, password: cfg.syncPassword)
                        WebDavClient.upload(cfg: cfg, data: encrypted) { uRes in
                            DispatchQueue.main.async {
                                switch uRes {
                                case .failure(let err):
                                    completion(false, err.localizedDescription, nil)
                                case .success:
                                    let kb = String(format: "%.1f KB", Double(encrypted.count) / 1024.0)
                                    let msg = "\(prefixNote)已上传 \(count) 个账号（\(kb)）"
                                    self?.status = msg
                                    completion(true, msg, ts)
                                }
                            }
                        }
                    } catch {
                        DispatchQueue.main.async { completion(false, error.localizedDescription, nil) }
                    }
                }
            }
        }
    }

    func webDavPush(cfg: WebDavConfig, forceOverwrite: Bool, completion: @escaping (Bool, String, Int?) -> Void) {
        persistAllLiveSessions { [weak self] in
            guard let self = self else { return }
            if forceOverwrite {
                self.exportAndUpload(cfg: cfg, prefixNote: "覆盖上传成功：", bumpOrder: true, completion: completion)
                return
            }
            // 先拉取远端（若 404 则直接首次上传）→ 合并 → 再加密上传
            WebDavClient.download(cfg: cfg) { [weak self] dRes in
                guard let self = self else { return }
                switch dRes {
                case .failure(let err):
                    DispatchQueue.main.async { completion(false, err.localizedDescription, nil) }
                case .success(let maybeBlob):
                    guard let blob = maybeBlob else {
                        DispatchQueue.main.async {
                            self.exportAndUpload(cfg: cfg, prefixNote: "首次上传成功：", completion: completion)
                        }
                        return
                    }
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            let jsonData = try MuseSyncCrypto.decrypt(blob: blob, password: cfg.syncPassword)
                            let tmpIn = self.tempManifestURL(prefix: "musesync_push_in")
                            try jsonData.write(to: tmpIn, options: .atomic)
                            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmpIn.path)
                            Backend.shared.call("sync_merge", ["manifestPath": tmpIn.path]) { [weak self] mRes in
                                try? FileManager.default.removeItem(at: tmpIn)
                                guard let self = self else { return }
                                switch mRes {
                                case .failure(let err):
                                    completion(false, "合并失败：\(err.localizedDescription)", nil)
                                case .success(let obj):
                                    let r = self.applySyncMergeResult(obj)
                                    guard r.ok else {
                                        completion(false, r.summary, nil)
                                        return
                                    }
                                    self.exportAndUpload(cfg: cfg, prefixNote: "合并（\(r.summary)）并", completion: completion)
                                }
                            }
                        } catch {
                            DispatchQueue.main.async { completion(false, error.localizedDescription, nil) }
                        }
                    }
                }
            }
        }
    }
}
