import AppKit
import Foundation
import SwiftUI

struct MacUpdateInfo: Identifiable, Equatable {
    let version: String
    let tagName: String
    let notes: String
    let zipURL: String
    let zipSize: Int64
    let htmlURL: String
    var id: String { tagName }
}

enum MacUpdateState: Equatable {
    case checking
    case upToDate
    case available(MacUpdateInfo)
    case downloading(MacUpdateInfo, Double)
    case installing(MacUpdateInfo)
    case error(String, MacUpdateInfo?)

    static func == (lhs: MacUpdateState, rhs: MacUpdateState) -> Bool {
        switch (lhs, rhs) {
        case (.checking, .checking), (.upToDate, .upToDate):
            return true
        case (.available(let a), .available(let b)):
            return a == b
        case (.downloading(let a, let ap), .downloading(let b, let bp)):
            return a == b && abs(ap - bp) < 0.001
        case (.installing(let a), .installing(let b)):
            return a == b
        case (.error(let am, let ai), .error(let bm, let bi)):
            return am == bm && ai == bi
        default:
            return false
        }
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate {
    var onProgress: ((Double) -> Void)?
    var onComplete: ((Result<URL, Error>) -> Void)?

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0.0), 1.0)
        DispatchQueue.main.async {
            self.onProgress?(ratio)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let err = NSError(
                domain: "MacUpdater",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "下载失败 (HTTP \(http.statusCode))"]
            )
            onComplete?(.failure(err))
            return
        }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("muse-update-dl-\(UUID().uuidString).zip")
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: location, to: dest)
            onComplete?(.success(dest))
        } catch {
            onComplete?(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error {
            onComplete?(.failure(error))
        }
    }
}

final class MacUpdater: ObservableObject {
    static let shared = MacUpdater()
    static let repo = "ioszhe/muse-switcher-mac"
    static let latestWebURL = "https://github.com/\(repo)/releases/latest"
    static let releaseTagAPIPrefix = "https://api.github.com/repos/\(repo)/releases/tags/"

    @Published var availableUpdate: MacUpdateInfo? = nil
    @Published var dialogState: MacUpdateState? = nil
    @Published var showSheet: Bool = false

    private var activeTask: URLSessionDownloadTask?
    private var activeSession: URLSession?
    private var didAutoCheck = false

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? "2.0.13"
    }

    static func normalizeVersion(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        return s
    }

    private static func parseParts(_ raw: String) -> [Int] {
        let core = normalizeVersion(raw)
            .components(separatedBy: "-").first?
            .components(separatedBy: "+").first ?? ""
        return core.split(separator: ".").map { Int($0) ?? 0 }
    }

    static func isNewer(remote: String, local: String) -> Bool {
        let r = parseParts(remote)
        let l = parseParts(local)
        let n = max(r.count, l.count)
        for i in 0..<n {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }

    func autoCheckOnce() {
        guard !didAutoCheck else { return }
        didAutoCheck = true
        checkLatest(silent: true)
    }

    func openDialog() {
        if let info = availableUpdate {
            dialogState = .available(info)
            showSheet = true
        } else {
            showSheet = true
            checkLatest(silent: false)
        }
    }

    func checkLatest(silent: Bool) {
        if !silent {
            dialogState = .checking
        }

        let localVer = currentVersion
        guard let url = URL(string: Self.latestWebURL) else {
            if !silent { dialogState = .error("更新地址无效", nil) }
            return
        }

        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue("Mozilla/5.0 (Macintosh) MuseSwitcher/\(localVer)", forHTTPHeaderField: "User-Agent")

        let delegate = NoRedirectDelegate()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        session.dataTask(with: req) { [weak self] _, resp, err in
            defer { session.finishTasksAndInvalidate() }
            guard let self = self else { return }

            if let err = err {
                if !silent {
                    DispatchQueue.main.async {
                        self.dialogState = .error("检查更新失败：\(err.localizedDescription)", nil)
                    }
                }
                return
            }

            guard let http = resp as? HTTPURLResponse else {
                if !silent {
                    DispatchQueue.main.async {
                        self.dialogState = .error("未收到有效响应", nil)
                    }
                }
                return
            }

            var tag = ""
            if (300...399).contains(http.statusCode),
               let loc = http.value(forHTTPHeaderField: "Location"),
               let r = loc.range(of: "/releases/tag/") {
                tag = String(loc[r.upperBound...])
                    .components(separatedBy: "?").first?
                    .components(separatedBy: "#").first?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            } else if http.statusCode == 200,
                      let finalURL = http.url?.absoluteString,
                      let r = finalURL.range(of: "/releases/tag/") {
                tag = String(finalURL[r.upperBound...])
                    .components(separatedBy: "?").first?
                    .components(separatedBy: "#").first?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            } else {
                if !silent {
                    DispatchQueue.main.async {
                        self.dialogState = .error("检查更新失败 (HTTP \(http.statusCode))", nil)
                    }
                }
                return
            }

            if tag.isEmpty {
                if !silent {
                    DispatchQueue.main.async {
                        self.dialogState = .error("未获取到最新版本号", nil)
                    }
                }
                return
            }

            let remoteVer = Self.normalizeVersion(tag)
            if !Self.isNewer(remote: remoteVer, local: localVer) {
                DispatchQueue.main.async {
                    self.availableUpdate = nil
                    if !silent {
                        self.dialogState = .upToDate
                    }
                }
                return
            }

            var zipURL = "https://github.com/\(Self.repo)/releases/download/\(tag)/muse-switcher-mac-\(tag).zip"
            var zipSize: Int64 = 0
            var notes = "检测到新版本 \(tag)，点击「一键更新」自动下载、替换并重启应用。"
            let htmlURL = "https://github.com/\(Self.repo)/releases/tag/\(tag)"

            // 可选补充更新说明与压缩包信息（忽略 API 限流错误）
            let sem = DispatchSemaphore(value: 0)
            if let apiURL = URL(string: "\(Self.releaseTagAPIPrefix)\(tag)") {
                var apiReq = URLRequest(url: apiURL, timeoutInterval: 5)
                apiReq.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                apiReq.setValue("MuseSwitcherMac/\(localVer)", forHTTPHeaderField: "User-Agent")
                URLSession.shared.dataTask(with: apiReq) { data, apiResp, _ in
                    defer { sem.signal() }
                    guard let apiHttp = apiResp as? HTTPURLResponse,
                          (200...299).contains(apiHttp.statusCode),
                          let data = data,
                          let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                        return
                    }
                    if let body = json["body"] as? String {
                        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { notes = trimmed }
                    }
                    if let assets = json["assets"] as? [[String: Any]] {
                        for a in assets {
                            let name = (a["name"] as? String ?? "").lowercased()
                            if name.hasSuffix(".zip") {
                                if let dl = a["browser_download_url"] as? String, !dl.isEmpty {
                                    zipURL = dl
                                }
                                if let sz = a["size"] as? NSNumber {
                                    zipSize = sz.int64Value
                                }
                                break
                            }
                        }
                    }
                }.resume()
                _ = sem.wait(timeout: .now() + 6.0)
            }

            let info = MacUpdateInfo(
                version: remoteVer,
                tagName: tag,
                notes: notes,
                zipURL: zipURL,
                zipSize: zipSize,
                htmlURL: htmlURL
            )
            DispatchQueue.main.async {
                self.availableUpdate = info
                if !silent {
                    self.dialogState = .available(info)
                }
            }
        }.resume()
    }

    func cancelDownload() {
        activeTask?.cancel()
        activeTask = nil
        activeSession?.invalidateAndCancel()
        activeSession = nil
        if case .downloading(let info, _) = dialogState {
            dialogState = .available(info)
        }
    }

    func startDownloadAndInstall(_ info: MacUpdateInfo) {
        guard let url = URL(string: info.zipURL) else {
            dialogState = .error("下载地址无效", info)
            return
        }

        // 检查目标 .app 所在目录是否可写
        let appURL = Bundle.main.bundleURL
        let parentURL = appURL.deletingLastPathComponent()
        let fm = FileManager.default
        if appURL.path.contains("/AppTranslocation/") || !fm.isWritableFile(atPath: parentURL.path) {
            dialogState = .error("当前应用位于只读目录（\(parentURL.path)），请先将「上号器2.0.app」拖入 /Applications 后再使用一键更新，或点击「浏览器打开」手动下载。", info)
            return
        }

        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
        dialogState = .downloading(info, 0)

        let delegate = DownloadProgressDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        activeSession = session

        delegate.onProgress = { [weak self] ratio in
            guard let self = self else { return }
            if case .downloading(let cur, _) = self.dialogState, cur.tagName == info.tagName {
                self.dialogState = .downloading(info, ratio)
            }
        }

        delegate.onComplete = { [weak self] result in
            session.finishTasksAndInvalidate()
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.activeTask = nil
                self.activeSession = nil
                switch result {
                case .failure(let err):
                    let nsErr = err as NSError
                    if nsErr.code == NSURLErrorCancelled {
                        self.dialogState = .available(info)
                    } else {
                        self.dialogState = .error("下载失败：\(err.localizedDescription)", info)
                    }
                case .success(let zipFile):
                    self.dialogState = .installing(info)
                    self.extractAndRelaunch(zipFile: zipFile, targetApp: appURL, info: info)
                }
            }
        }

        var req = URLRequest(url: url)
        req.setValue("MuseSwitcherMac/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: req)
        activeTask = task
        task.resume()
    }

    private func extractAndRelaunch(zipFile: URL, targetApp: URL, info: MacUpdateInfo) {
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let workDir = fm.temporaryDirectory.appendingPathComponent("muse_update_\(UUID().uuidString)")
            do {
                try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
                let extractProc = Process()
                extractProc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                extractProc.arguments = ["-x", "-k", zipFile.path, workDir.path]
                let errPipe = Pipe()
                extractProc.standardError = errPipe
                try extractProc.run()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                extractProc.waitUntilExit()
                try? fm.removeItem(at: zipFile)

                guard extractProc.terminationStatus == 0 else {
                    let msg = String(data: errData, encoding: .utf8) ?? ""
                    throw NSError(domain: "MacUpdater", code: 2, userInfo: [NSLocalizedDescriptionKey: "解压失败：\(msg)"])
                }

                guard let newApp = Self.findAppBundle(in: workDir) else {
                    throw NSError(domain: "MacUpdater", code: 3, userInfo: [NSLocalizedDescriptionKey: "更新包中未找到 .app 应用"])
                }

                let pid = ProcessInfo.processInfo.processIdentifier
                let scriptURL = fm.temporaryDirectory.appendingPathComponent("muse_self_update_\(pid).sh")
                let parentPath = targetApp.deletingLastPathComponent().path
                let stagePath = "\(parentPath)/.muse_update_stage_\(pid).app"
                let backupPath = fm.temporaryDirectory.appendingPathComponent("muse_update_backup_\(pid).app").path

                func shQuote(_ s: String) -> String {
                    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
                }

                let script = """
                #!/bin/sh
                PID=\(pid)
                SRC=\(shQuote(newApp.path))
                DST=\(shQuote(targetApp.path))
                STAGE=\(shQuote(stagePath))
                BACKUP=\(shQuote(backupPath))
                WORK=\(shQuote(workDir.path))
                SELF=\(shQuote(scriptURL.path))

                i=0
                while kill -0 "$PID" 2>/dev/null && [ $i -lt 30 ]; do
                  sleep 0.2
                  i=$((i + 1))
                done
                if kill -0 "$PID" 2>/dev/null; then
                  kill -TERM "$PID" 2>/dev/null || true
                  j=0
                  while kill -0 "$PID" 2>/dev/null && [ $j -lt 15 ]; do
                    sleep 0.2
                    j=$((j + 1))
                  done
                fi
                if kill -0 "$PID" 2>/dev/null; then
                  kill -KILL "$PID" 2>/dev/null || true
                  sleep 0.3
                fi

                rm -rf "$STAGE" "$BACKUP"
                if ! /usr/bin/ditto "$SRC" "$STAGE"; then
                  rm -rf "$WORK" "$SELF"
                  exit 1
                fi
                /usr/bin/xattr -cr "$STAGE" 2>/dev/null || true

                if [ -d "$DST" ]; then
                  mv "$DST" "$BACKUP" || { rm -rf "$STAGE" "$WORK" "$SELF"; exit 1; }
                fi
                if ! mv "$STAGE" "$DST"; then
                  if [ -d "$BACKUP" ]; then mv "$BACKUP" "$DST"; fi
                  rm -rf "$WORK" "$SELF"
                  exit 1
                fi
                touch "$DST"
                /usr/bin/open "$DST"
                rm -rf "$BACKUP" "$WORK" "$SELF"
                """

                try script.write(to: scriptURL, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

                let runner = Process()
                runner.executableURL = URL(fileURLWithPath: "/bin/sh")
                runner.arguments = [scriptURL.path]
                runner.standardInput = FileHandle.nullDevice
                runner.standardOutput = FileHandle.nullDevice
                runner.standardError = FileHandle.nullDevice
                try runner.run()

                DispatchQueue.main.async {
                    self.showSheet = false
                    for win in NSApp.windows {
                        for sheet in win.sheets {
                            win.endSheet(sheet)
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        NSApp.terminate(nil)
                    }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1.2) {
                        Darwin.exit(0)
                    }
                }
            } catch {
                try? fm.removeItem(at: workDir)
                try? fm.removeItem(at: zipFile)
                DispatchQueue.main.async {
                    self.dialogState = .error("安装失败：\(error.localizedDescription)", info)
                }
            }
        }
    }

    private static func findAppBundle(in dir: URL) -> URL? {
        let fm = FileManager.default
        if let top = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            if let match = top.first(where: { $0.pathExtension.lowercased() == "app" }) {
                return match
            }
        }
        guard let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return nil
        }
        for case let url as URL in en {
            if url.pathExtension.lowercased() == "app" {
                return url
            }
        }
        return nil
    }
}

struct MacUpdateSheet: View {
    @ObservedObject var updater: MacUpdater
    @Environment(\.dismiss) private var dismiss

    private func openURL(_ raw: String) {
        if let u = URL(string: raw) {
            NSWorkspace.shared.open(u)
        }
    }

    private func formatSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "" }
        let mb = Double(bytes) / (1024.0 * 1024.0)
        return String(format: " · %.1f MB", mb)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch updater.dialogState ?? .checking {
            case .checking:
                Text("检查更新").font(.system(size: 16, weight: .semibold))
                HStack(spacing: 10) {
                    ProgressView().scaleEffect(0.75)
                    Text("正在从 GitHub 获取最新版本（当前 v\(updater.currentVersion)）…")
                        .font(.system(size: 12.5))
                        .foregroundColor(.secondary)
                }
                HStack {
                    Spacer()
                    Button("关闭") { dismiss() }
                }

            case .upToDate:
                Text("已是最新版本").font(.system(size: 16, weight: .semibold))
                Text("当前版本 v\(updater.currentVersion) 已是最新版本。")
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                HStack {
                    Button("浏览器打开") { openURL(MacUpdater.latestWebURL) }
                    Spacer()
                    Button("好") { dismiss() }.keyboardShortcut(.defaultAction)
                }

            case .available(let info):
                Text("发现新版本 v\(info.version)").font(.system(size: 16, weight: .semibold))
                Text("当前 v\(updater.currentVersion) → 最新 v\(info.version)\(formatSize(info.zipSize))")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Color(red: 0.00, green: 0.42, blue: 0.88))
                ScrollView {
                    Text(info.notes)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 200)
                .padding(10)
                .background(Color.gray.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Button("浏览器打开") { openURL(info.htmlURL) }
                    Spacer()
                    Button("稍后") { dismiss() }
                    Button("一键更新") {
                        updater.startDownloadAndInstall(info)
                    }
                    .keyboardShortcut(.defaultAction)
                }

            case .downloading(let info, let progress):
                Text("正在下载 v\(info.version)").font(.system(size: 16, weight: .semibold))
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                Text("下载进度：\(Int((progress * 100).rounded()))%")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                HStack {
                    Spacer()
                    Button("取消") { updater.cancelDownload() }
                }

            case .installing(let info):
                Text("正在安装 v\(info.version)").font(.system(size: 16, weight: .semibold))
                HStack(spacing: 10) {
                    ProgressView().scaleEffect(0.75)
                    Text("正在解压并替换应用，完成后自动重启…")
                        .font(.system(size: 12.5))
                        .foregroundColor(.secondary)
                }

            case .error(let msg, let info):
                Text("检查 / 更新失败").font(.system(size: 16, weight: .semibold))
                Text(msg)
                    .font(.system(size: 12.5))
                    .foregroundColor(Color(red: 0.82, green: 0.22, blue: 0.18))
                    .textSelection(.enabled)
                HStack {
                    Button("浏览器打开") { openURL(info?.htmlURL ?? MacUpdater.latestWebURL) }
                    Spacer()
                    Button("关闭") { dismiss() }
                    Button("重试") {
                        if let info = info {
                            updater.startDownloadAndInstall(info)
                        } else {
                            updater.checkLatest(silent: false)
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
