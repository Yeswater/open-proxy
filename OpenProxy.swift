import AppKit
import Foundation
import ServiceManagement
import SwiftUI

struct APIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct Snapshot {
    var engineReady = false
    var tunOn = false
    var nodeCount = 0
    var primaryLine = "—"
    var aiLine = "—"
    var planLine = ""
    var errorText: String?
}

func appSupportDirectory() -> URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    return base.appendingPathComponent("Shunlu", isDirectory: true)
}

struct ClashAPI {
    static let host = "127.0.0.1"
    static let port = 19097
    static let secret = "shunlu-local-7d0c9a2e"

    private func runCurl(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let message = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw APIError(message: message.isEmpty ? "命令退出码 \(process.terminationStatus)" : message)
        }
        return outData
    }

    private func apiURL(_ path: String) -> String {
        "http://\(ClashAPI.host):\(ClashAPI.port)\(path)"
    }

    private func get(_ path: String, timeout: String = "5") throws -> Data {
        try runCurl([
            "--silent", "--show-error", "--max-time", timeout,
            "-H", "Authorization: Bearer \(ClashAPI.secret)",
            apiURL(path)
        ])
    }

    func reachable() -> Bool {
        (try? get("/version", timeout: "2")) != nil
    }

    private static func cleanNode(_ name: String) -> String {
        var value = name
        if value.hasPrefix("魔戒｜") { value.removeFirst("魔戒｜".count) }
        if let pipe = value.firstIndex(of: "|") {
            value = String(value[..<pipe])
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func loadPlanLine() -> String {
        let file = appSupportDirectory().appendingPathComponent("meta.json")
        guard let data = try? Data(contentsOf: file),
              let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        guard let upload = (meta["upload"] as? NSNumber)?.doubleValue,
              let download = (meta["download"] as? NSNumber)?.doubleValue,
              let total = (meta["total"] as? NSNumber)?.doubleValue,
              let expire = (meta["expire"] as? NSNumber)?.doubleValue else { return "" }
        let name = meta["name"] as? String ?? "订阅"
        let used = ByteCountFormatter.string(fromByteCount: Int64(upload + download), countStyle: .binary)
        let whole = ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .binary)
        let date = Date(timeIntervalSince1970: expire)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return "\(name) · 已用 \(used) / \(whole) · 到期 \(formatter.string(from: date))"
    }

    func fetchSnapshot() -> Snapshot {
        var snapshot = Snapshot()
        do {
            if let configData = try? get("/configs"),
               let config = try? JSONSerialization.jsonObject(with: configData) as? [String: Any],
               let tun = config["tun"] as? [String: Any],
               let enabled = tun["enable"] as? Bool {
                snapshot.tunOn = enabled
            }
            let proxiesData = try get("/proxies")
            guard let root = try JSONSerialization.jsonObject(with: proxiesData) as? [String: Any],
                  let proxies = root["proxies"] as? [String: Any] else {
                snapshot.errorText = "无法解析内核响应"
                return snapshot
            }
            snapshot.engineReady = true
            snapshot.nodeCount = providerProxyCount("yiyuan") ?? 0
            let fallbackName = (proxies["自动选择"] as? [String: Any])?["now"] as? String ?? "一元自动"
            let fallbackNode = ((proxies[fallbackName] as? [String: Any])?["now"] as? String) ?? "—"
            let provider = fallbackName.contains("魔戒") ? "魔戒" : "主订阅"
            snapshot.primaryLine = "\(provider) · \(ClashAPI.cleanNode(fallbackNode))"

            let aiGroup = ((proxies["AI 服务"] as? [String: Any])?["now"] as? String) ?? "AI 自动"
            let aiNode = ((proxies[aiGroup] as? [String: Any])?["now"] as? String) ?? "—"
            snapshot.aiLine = ClashAPI.cleanNode(aiNode)
            snapshot.planLine = loadPlanLine()
        } catch {
            snapshot.errorText = error.localizedDescription
        }
        return snapshot
    }

    func primeGroup(_ group: String) throws {
        let encodedGroup = group.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? group
        let target = "https://www.gstatic.com/generate_204"
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        _ = try get("/group/\(encodedGroup)/delay?url=\(target)&timeout=5000", timeout: "55")
    }

    func updateProvider(_ name: String) throws {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
        _ = try runCurl([
            "--silent", "--show-error", "--fail", "--max-time", "15",
            "-H", "Authorization: Bearer \(ClashAPI.secret)",
            "-X", "PUT", apiURL("/providers/proxies/\(encoded)")
        ])
    }

    func patchTun(_ enabled: Bool) throws {
        let json = try JSONSerialization.data(withJSONObject: ["tun": ["enable": enabled]])
        let body = String(data: json, encoding: .utf8) ?? "{}"
        _ = try runCurl([
            "--silent", "--show-error", "--fail", "--max-time", "10",
            "-H", "Authorization: Bearer \(ClashAPI.secret)",
            "-X", "PATCH", "-H", "Content-Type: application/json",
            "--data-binary", body, apiURL("/configs")
        ])
    }

    func providerProxyCount(_ name: String) -> Int? {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
        guard let data = try? get("/providers/proxies/\(encoded)"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let proxies = object["proxies"] as? [Any] else { return nil }
        return proxies.count
    }

    func probe(_ urlString: String, mode: String) -> (code: Int, seconds: Double) {
        do {
            var args = ["--silent", "--show-error", "--max-time", "10"]
            if mode == "system" {
                args += ["-x", "http://127.0.0.1:7890"]
            } else if mode == "off" {
                args += ["--noproxy", "*"]
            }
            args += ["-o", "/dev/null", "-w", "%{http_code} %{time_total}", urlString]
            let data = try runCurl(args)
            let parts = (String(data: data, encoding: .utf8) ?? "").split(separator: " ")
            if parts.count >= 2, let code = Int(parts[0]), let seconds = Double(parts[1]) {
                return (code, seconds)
            }
        } catch {
            return (0, 0)
        }
        return (0, 0)
    }
}

enum SystemProxy {
    static let service = "Wi-Fi"
    static let host = "127.0.0.1"
    static let port = "7890"

    static func run(_ executable: String, _ arguments: [String]) -> (ok: Bool, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do {
            try process.run()
        } catch {
            return (false, error.localizedDescription)
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: outData, encoding: .utf8) ?? ""
        let errorText = String(data: errData, encoding: .utf8) ?? ""
        let combined = (text + "\n" + errorText).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus == 0, combined)
    }

    static func isActive() -> Bool {
        let result = run("/usr/sbin/scutil", ["--proxy"])
        let out = result.output
        return out.contains("HTTPEnable : 1")
            && out.contains("HTTPProxy : \(host)")
            && out.contains("HTTPPort : \(port)")
    }

    static func enable() -> String? {
        let commands: [[String]] = [
            ["-setwebproxy", service, host, port],
            ["-setsecurewebproxy", service, host, port],
            ["-setwebproxystate", service, "on"],
            ["-setsecurewebproxystate", service, "on"],
            ["-setproxybypassdomains", service, "127.0.0.1", "localhost", "*.local", "*.lan",
             "192.168.0.0/16", "10.0.0.0/8", "172.16.0.0/12", "169.254.0.0/16"]
        ]
        for args in commands {
            let result = run("/usr/sbin/networksetup", args)
            if !result.ok {
                return result.output.isEmpty ? "系统代理设置失败" : result.output
            }
        }
        return isActive() ? nil : "系统代理没有生效"
    }

    static func disable() -> String? {
        var errorText: String?
        for args in [["-setwebproxystate", service, "off"], ["-setsecurewebproxystate", service, "off"]] {
            let result = run("/usr/sbin/networksetup", args)
            if !result.ok { errorText = result.output }
        }
        return errorText
    }
}

struct SubscriptionFetcher {
    let supportDir: URL
    let allowProxyFallback: Bool

    private enum FailureKind {
        case network
        case http
        case invalidFormat
    }

    private struct FetchFailure: Error {
        let message: String
        let kind: FailureKind
        let httpCode: Int?
    }

    func fetch(link: URL) throws -> SubscriptionFetchPayload {
        let variants = SubscriptionLinks.requestVariants(for: link)
        var failures: [FetchFailure] = []

        for (index, variant) in variants.enumerated() {
            do {
                return try fetchOnce(variant, viaProxy: false, usedFlagFallback: index > 0)
            } catch let failure as FetchFailure {
                failures.append(failure)
                if failure.kind == .network { break }
                if let status = failure.httpCode, [401, 403, 404, 429].contains(status) { break }
            } catch {
                failures.append(FetchFailure(message: error.localizedDescription, kind: .network, httpCode: nil))
                break
            }
        }

        if allowProxyFallback,
           failures.contains(where: {
               $0.kind == .network || ($0.httpCode ?? 0) >= 500
           }) {
            for (index, variant) in variants.enumerated() {
                do {
                    return try fetchOnce(variant, viaProxy: true, usedFlagFallback: index > 0)
                } catch let failure as FetchFailure {
                    failures.append(failure)
                    if failure.kind == .network { break }
                    if let status = failure.httpCode, [401, 403, 404, 429].contains(status) { break }
                } catch {
                    failures.append(FetchFailure(message: error.localizedDescription, kind: .network, httpCode: nil))
                    break
                }
            }
        }

        if let invalid = failures.first(where: { $0.kind == .invalidFormat }) {
            throw APIError(message: invalid.message)
        }
        if let http = failures.first(where: { $0.kind == .http }) {
            throw APIError(message: http.message)
        }
        if let network = failures.first(where: { $0.kind == .network }) {
            throw APIError(message: network.message)
        }
        throw APIError(message: "没有拿到订阅内容，请检查链接后重试。")
    }

    private func fetchOnce(_ link: URL, viaProxy: Bool, usedFlagFallback: Bool) throws -> SubscriptionFetchPayload {
        guard let config = SubscriptionLinks.curlConfig(for: link) else {
            throw FetchFailure(message: "订阅链接格式无效。", kind: .invalidFormat, httpCode: nil)
        }

        let fm = FileManager.default
        let providerDir = supportDir.appendingPathComponent("providers", isDirectory: true)
        try? fm.createDirectory(at: providerDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportDir.path)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: providerDir.path)

        let identifier = UUID().uuidString
        let bodyURL = providerDir.appendingPathComponent(".subscription-body-\(identifier)")
        let headerURL = providerDir.appendingPathComponent(".subscription-headers-\(identifier)")
        defer {
            try? fm.removeItem(at: bodyURL)
            try? fm.removeItem(at: headerURL)
        }

        var arguments = [
            "--disable", "--silent", "--show-error", "--location", "--compressed",
            "--proto", "=https,http", "--proto-redir", "=https,http",
            "--connect-timeout", "8", "--max-time", "30", "--max-filesize", "8388608",
            "--user-agent", "clash.meta",
            "--dump-header", headerURL.path,
            "--output", bodyURL.path,
            "--write-out", "%{http_code}",
            "--config", "-"
        ]
        if viaProxy { arguments += ["--proxy", "http://127.0.0.1:7890"] }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = arguments
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw FetchFailure(message: "无法启动下载进程，请重试。", kind: .network, httpCode: nil)
        }
        input.fileHandleForWriting.write(Data(config.utf8))
        try? input.fileHandleForWriting.close()
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let exitCode = process.terminationStatus
        if exitCode != 0 {
            throw FetchFailure(message: SubscriptionFetcher.networkMessage(exitCode),
                               kind: .network, httpCode: nil)
        }
        let codeText = String(data: outputData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let httpCode = Int(codeText) else {
            throw FetchFailure(message: "订阅站点没有返回有效的 HTTP 响应，请稍后重试。",
                               kind: .network, httpCode: nil)
        }
        guard (200...299).contains(httpCode) else {
            throw FetchFailure(message: SubscriptionFetcher.httpMessage(httpCode),
                               kind: .http, httpCode: httpCode)
        }
        guard let data = fm.contents(atPath: bodyURL.path) else {
            throw FetchFailure(message: "订阅站点没有返回内容，请稍后重试。",
                               kind: .network, httpCode: nil)
        }
        guard data.count <= 8 * 1024 * 1024 else {
            throw FetchFailure(message: "订阅文件超过 8 MB，已停止导入。",
                               kind: .invalidFormat, httpCode: nil)
        }
        let text = String(decoding: data, as: UTF8.self)
        guard SubscriptionFormat.isClashConfiguration(text) else {
            throw FetchFailure(message: SubscriptionFormat.invalidResponseReason(for: text),
                               kind: .invalidFormat, httpCode: nil)
        }
        let headers = String(data: fm.contents(atPath: headerURL.path) ?? Data(), encoding: .utf8) ?? ""
        return SubscriptionFetchPayload(
            body: text,
            headerDump: headers,
            effectiveURL: link,
            usedFlagClashFallback: usedFlagFallback
        )
    }

    private static func httpMessage(_ code: Int) -> String {
        switch code {
        case 401, 403:
            return "订阅链接无效、已过期，或 Token 不正确（HTTP \(code)）。请回机场面板重新复制订阅地址。"
        case 404:
            return "订阅地址不存在（HTTP 404）。请确认站点地址和 Token，或直接粘贴面板的完整订阅链接。"
        case 429:
            return "订阅请求太频繁（HTTP 429），请稍后再试。"
        case 500...599:
            return "订阅站点暂时出错（HTTP \(code)），请稍后重试。"
        default:
            return "订阅站点返回 HTTP \(code)，请检查订阅链接后重试。"
        }
    }

    private static func networkMessage(_ code: Int32) -> String {
        switch code {
        case 6:
            return "找不到订阅站点，请检查域名拼写和网络。"
        case 7:
            return "无法连接到订阅站点，请检查地址、端口和网络。"
        case 28:
            return "连接订阅站点超时，请检查网络后重试。"
        case 35, 51, 53, 54, 58, 59, 60, 77, 83, 90, 91:
            return "订阅站点的 TLS 证书校验失败，请确认使用正确的域名和 HTTPS。"
        case 47:
            return "订阅站点重定向次数过多，请检查链接。"
        case 52:
            return "订阅站点没有返回内容，请稍后重试。"
        case 55, 56:
            return "下载订阅时网络中断，请重试。"
        case 63:
            return "订阅文件超过 8 MB，已停止导入。"
        default:
            return "下载订阅失败（curl \(code)），请检查网络和订阅链接。"
        }
    }
}

final class EngineManager {
    static let shared = EngineManager()
    static let helperPlistPath = "/Library/LaunchDaemons/app.shunlu.engine.plist"
    private var process: Process?
    private var logHandle: FileHandle?
    private let fm = FileManager.default
    var lastError: String?

    var supportDir: URL { appSupportDirectory() }
    var configURL: URL { supportDir.appendingPathComponent("config.yaml") }
    var pidURL: URL { supportDir.appendingPathComponent("engine.pid") }
    var logURL: URL { supportDir.appendingPathComponent("engine.log") }
    var isHelperInstalled: Bool { fm.fileExists(atPath: EngineManager.helperPlistPath) }

    private var mihomoURL: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("mihomo")
    }

    private func bootstrap() -> String? {
        do {
            try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportDir.path)

            let resources = Bundle.main.resourceURL
            func bundled(_ relativePath: String) -> URL? {
                guard let url = resources?.appendingPathComponent(relativePath),
                      fm.fileExists(atPath: url.path) else { return nil }
                return url
            }

            for name in ["config.yaml", "geosite.dat", "geoip.dat", "Country.mmdb"] {
                let dst = supportDir.appendingPathComponent(name)
                if !fm.fileExists(atPath: dst.path) {
                    guard let src = bundled(name) else {
                        return "缺少内置资源：\(name)"
                    }
                    try fm.copyItem(at: src, to: dst)
                }
            }

            // A clean checkout has no personal files. Seed optional files from
            // an existing local build when present, otherwise create safe empty
            // placeholders so mihomo can start and onboarding can take over.
            let subscriptionURL = supportDir.appendingPathComponent("subscription.txt")
            if !fm.fileExists(atPath: subscriptionURL.path) {
                if let src = bundled("subscription.txt") {
                    try fm.copyItem(at: src, to: subscriptionURL)
                } else {
                    try Data().write(to: subscriptionURL, options: .atomic)
                }
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: subscriptionURL.path)

            let metaURL = supportDir.appendingPathComponent("meta.json")
            if !fm.fileExists(atPath: metaURL.path) {
                if let src = bundled("meta.json") {
                    try fm.copyItem(at: src, to: metaURL)
                } else {
                    try Data("{}\n".utf8).write(to: metaURL, options: .atomic)
                }
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metaURL.path)

            let providerDir = supportDir.appendingPathComponent("providers", isDirectory: true)
            try fm.createDirectory(at: providerDir, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: providerDir.path)
            for name in ["yiyuan.yaml", "mojie.yaml"] {
                let dst = providerDir.appendingPathComponent(name)
                if !fm.fileExists(atPath: dst.path) {
                    if let src = bundled("providers/\(name)") {
                        try fm.copyItem(at: src, to: dst)
                    } else {
                        try Data("proxies: []\n".utf8).write(to: dst, options: .atomic)
                    }
                }
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dst.path)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func startIfNeeded() {
        if let process, process.isRunning { return }
        if let error = bootstrap() {
            lastError = error
            return
        }
        if ClashAPI().reachable() { return }
        if isHelperInstalled {
            lastError = "全局接管助手正在启动，稍等一下…"
            return
        }
        guard let executable = mihomoURL, fm.isExecutableFile(atPath: executable.path) else {
            lastError = "缺少内置 mihomo 内核"
            return
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-d", supportDir.path, "-f", configURL.path]
        process.currentDirectoryURL = supportDir
        if !fm.fileExists(atPath: logURL.path) {
            fm.createFile(atPath: logURL.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            _ = try? handle.seekToEnd()
            process.standardOutput = handle
            process.standardError = handle
            self.logHandle = handle
        }
        do {
            try process.run()
            self.process = process
            lastError = nil
            try? "\(process.processIdentifier)\n".write(to: pidURL, atomically: true, encoding: .utf8)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func stop() {
        if let process {
            if process.isRunning { process.terminate() }
            self.process = nil
        } else if !isHelperInstalled,
                  let pidText = try? String(contentsOf: pidURL, encoding: .utf8),
                  let pid = Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            if kill(pid, 0) == 0 { kill(pid, SIGTERM) }
        }
        try? fm.removeItem(at: pidURL)
        try? logHandle?.close()
        logHandle = nil
    }
}

struct DiagnosticItem: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let ok: Bool
}

final class ProxyModel: ObservableObject {
    @Published var engineReady = false
    @Published var tunOn = false
    @Published var proxyOn = false
    @Published var helperInstalled = false
    @Published var launchAtLogin = false
    @Published var primaryLine = "—"
    @Published var aiLine = "—"
    @Published var planLine = ""
    @Published var busy: String?
    @Published var diagnostics: [DiagnosticItem] = []
    @Published var notice: String?
    @Published var engineError: String?
    @Published var nodeCount = 0
    @Published var hasSubscriptionLink = false
    @Published var subscriptionAddress = ""

    private let api = ClashAPI()
    private var timer: Timer?
    private var loading = false
    private var didInitialAutoTakeover = false
    private var nextAutoUpdateCheck: Date?

    var activeMode: String {
        if tunOn { return "tun" }
        if proxyOn { return "system" }
        return "off"
    }

    var subscriptionReady: Bool { nodeCount > 0 }

    private var preferredMode: String {
        if let stored = UserDefaults.standard.string(forKey: "preferredMode") { return stored }
        return helperInstalled ? "tun" : "system"
    }

    init() {
        EngineManager.shared.startIfNeeded()
        let timer = Timer(timeInterval: 4.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.refresh() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in self?.refresh() }
    }

    deinit {
        timer?.invalidate()
    }

    func refresh() {
        if loading { return }
        loading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let snapshot = self.api.fetchSnapshot()
            let proxyOn = SystemProxy.isActive()
            DispatchQueue.main.async {
                self.loading = false
                self.engineReady = snapshot.engineReady
                self.proxyOn = proxyOn
                self.tunOn = snapshot.tunOn
                self.helperInstalled = EngineManager.shared.isHelperInstalled
                self.launchAtLogin = SMAppService.mainApp.status == .enabled
                self.nodeCount = snapshot.nodeCount
                let storedLink = self.storedSubscriptionLink()
                self.hasSubscriptionLink = storedLink != nil
                self.subscriptionAddress = storedLink.map { SubscriptionLinks.displayAddress(for: $0) } ?? ""
                if snapshot.engineReady {
                    self.engineError = nil
                    self.primaryLine = snapshot.primaryLine
                    self.aiLine = snapshot.aiLine
                    self.planLine = snapshot.planLine
                    if !self.didInitialAutoTakeover && snapshot.nodeCount > 0 {
                        self.didInitialAutoTakeover = true
                        let wanted = UserDefaults.standard.object(forKey: "takeoverWanted") == nil
                            ? true
                            : UserDefaults.standard.bool(forKey: "takeoverWanted")
                        if wanted {
                            self.setMode(self.preferredMode)
                        }
                    }
                    if snapshot.nodeCount > 0 {
                        self.autoUpdateIfDue()
                    }
                } else {
                    self.engineError = EngineManager.shared.lastError ?? snapshot.errorText ?? "内置内核没有响应"
                }
            }
        }
    }

    func runDiagnostics() {
        guard busy == nil else { return }
        busy = "正在体检…"
        let mode = self.activeMode
        let api = self.api
        let checks: [(String, String, [Int])] = [
            ("国内 · 百度", "https://www.baidu.com", Array(200...399)),
            ("海外 · Google", "https://www.google.com", Array(200...399)),
            ("AI · ChatGPT", "https://chatgpt.com", Array(200...399)),
            ("AI · OpenAI API", "https://api.openai.com/v1/models", [401] + Array(200...399))
        ]
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var items: [DiagnosticItem] = []
            for (title, url, expected) in checks {
                let result = api.probe(url, mode: mode)
                let ok = expected.contains(result.code)
                var detail = result.code == 0 ? "超时 / 不可达" : "\(Int((result.seconds * 1000).rounded())) ms"
                if result.code != 0 && !ok { detail += " · HTTP \(result.code)" }
                items.append(DiagnosticItem(title: title, detail: detail, ok: ok))
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = nil
                self.diagnostics = items
                self.notice = items.allSatisfy(\.ok)
                    ? "全绿。国内直连、海外与 AI 都正常。"
                    : "有项目没通过：可以先点「重新测速选线」再体检一次。"
            }
        }
    }

    func retest() {
        guard busy == nil else { return }
        busy = "正在重新测速选线…"
        let api = self.api
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var errors: [String] = []
            for group in ["一元自动", "AI 自动"] {
                do {
                    try api.primeGroup(group)
                } catch {
                    errors.append("\(group)：\(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = nil
                self.notice = errors.isEmpty
                    ? "测速完成，已按当前最佳延迟刷新线路。"
                    : "部分测速失败：\(errors.joined(separator: "；"))"
                self.refresh()
            }
        }
    }

    func setMode(_ mode: String) {
        if mode == "tun" && !helperInstalled {
            installHelper()
            return
        }
        guard busy == nil else { return }
        switch mode {
        case "tun": busy = "正在切到全局 TUN…"
        case "system": busy = "正在切到系统代理…"
        default: busy = "正在应急直连…"
        }
        let api = self.api
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var errorText: String?
            do {
                if mode == "tun" {
                    _ = SystemProxy.disable()
                    try api.patchTun(true)
                } else if mode == "system" {
                    try api.patchTun(false)
                    if let message = SystemProxy.enable() { throw APIError(message: message) }
                } else {
                    try api.patchTun(false)
                    if let message = SystemProxy.disable() { throw APIError(message: message) }
                }
            } catch {
                errorText = error.localizedDescription
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = nil
                if let errorText {
                    self.notice = "切换失败：\(errorText)"
                } else {
                    UserDefaults.standard.set(mode, forKey: "preferredMode")
                    UserDefaults.standard.set(mode != "off", forKey: "takeoverWanted")
                    switch mode {
                    case "tun": self.notice = "已切到全局 TUN：所有 App 都走内置 mihomo。"
                    case "system": self.notice = "已切到系统代理：浏览器等遵守系统设置的 App 走 mihomo。"
                    default: self.notice = "已应急直连：海外站点暂不可达；选「系统代理」或「全局 TUN」可以回来。"
                    }
                }
                self.refresh()
            }
        }
    }

    func installHelper() {
        guard busy == nil else { return }
        guard let scriptPath = Bundle.main.resourceURL?.appendingPathComponent("install-helper.sh").path else {
            notice = "缺少安装脚本"
            return
        }
        busy = "等待管理员授权…"
        let api = self.api
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let script = "do shell script \"/bin/bash " + scriptPath + " " + NSUserName()
                + "\" with administrator privileges with prompt \"顺路要安装全局 TUN 接管组件（只启动自带 mihomo），需要一次管理员授权。\""
            let result = SystemProxy.run("/usr/bin/osascript", ["-e", script])
            if !result.ok {
                DispatchQueue.main.async {
                    self?.busy = nil
                    self?.notice = "安装全局 TUN 组件失败：\(result.output)"
                    self?.refresh()
                }
                return
            }
            EngineManager.shared.stop()
            var ready = false
            for _ in 0..<60 {
                if api.reachable() { ready = true; break }
                Thread.sleep(forTimeInterval: 0.3)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = nil
                self.helperInstalled = EngineManager.shared.isHelperInstalled
                if ready {
                    UserDefaults.standard.set("tun", forKey: "preferredMode")
                    self.setMode("tun")
                } else {
                    self.notice = "TUN 组件已安装，但内置内核还没接管；稍后重试或点「配置与日志」看 engine-root.log。"
                    self.refresh()
                }
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            let status = SMAppService.mainApp.status
            self.launchAtLogin = status == .enabled
            if status == .requiresApproval {
                self.notice = "登录项需要你在「系统设置 → 通用 → 登录项与扩展」里允许顺路。"
            } else {
                self.notice = enabled ? "已开启登录时自启。" : "已关闭登录时自启。"
            }
        } catch {
            self.launchAtLogin = SMAppService.mainApp.status == .enabled
            self.notice = "设置登录项失败：\(error.localizedDescription)"
        }
    }

    private func storedSubscriptionLink() -> URL? {
        let file = appSupportDirectory().appendingPathComponent("subscription.txt")
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return try? SubscriptionLinks.directLink(from: text)
    }

    private func subscriptionIsDue() -> Bool {
        let file = appSupportDirectory().appendingPathComponent("meta.json")
        guard let data = try? Data(contentsOf: file),
              let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let last = (meta["lastUpdated"] as? NSNumber)?.doubleValue else { return false }
        return Date().timeIntervalSince1970 - last > 86400
    }

    private func autoUpdateIfDue() {
        guard busy == nil, nodeCount > 0, hasSubscriptionLink else { return }
        if let next = nextAutoUpdateCheck, Date() < next { return }
        if subscriptionIsDue() {
            updateSubscription(auto: true)
        } else {
            nextAutoUpdateCheck = Date().addingTimeInterval(3600)
        }
    }

    private enum SubscriptionImportPurpose: Equatable {
        case setup
        case manualUpdate
        case autoUpdate

        var busyText: String {
            switch self {
            case .setup: return "正在验证并导入订阅…"
            case .manualUpdate: return "正在更新订阅…"
            case .autoUpdate: return "正在自动更新订阅…"
            }
        }

        var failurePrefix: String {
            switch self {
            case .setup: return "加入订阅失败："
            case .manualUpdate, .autoUpdate: return "更新订阅失败："
            }
        }
    }

    func configureSubscription(link: URL,
                               replacingExisting: Bool = false,
                               completion: ((Result<SubscriptionImportSummary, Error>) -> Void)? = nil) {
        guard busy == nil else {
            completion?(.failure(APIError(message: "正在执行其他操作，请稍候再试。")))
            return
        }
        importSubscription(link: link, purpose: replacingExisting ? .manualUpdate : .setup,
                           preserveExistingName: replacingExisting, completion: completion)
    }

    func updateSubscription(auto: Bool = false) {
        guard busy == nil else { return }
        guard let link = storedSubscriptionLink() else {
            notice = "还没有找到可用的订阅链接。请点「订阅设置」粘贴 Clash 订阅地址。"
            return
        }
        importSubscription(link: link, purpose: auto ? .autoUpdate : .manualUpdate,
                           preserveExistingName: true)
    }

    private func importSubscription(link: URL, purpose: SubscriptionImportPurpose,
                                    preserveExistingName: Bool,
                                    completion: ((Result<SubscriptionImportSummary, Error>) -> Void)? = nil) {
        busy = purpose.busyText
        let support = appSupportDirectory()
        let api = self.api
        let allowProxyFallback = nodeCount > 0

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Result<SubscriptionImportSummary, Error>
            do {
                let payload = try SubscriptionFetcher(
                    supportDir: support,
                    allowProxyFallback: allowProxyFallback
                ).fetch(link: link)
                let installer = SubscriptionInstaller(supportDir: support) { name in
                    try api.updateProvider(name)
                    return api.providerProxyCount(name) ?? 0
                }
                result = .success(try installer.install(
                    payload: payload,
                    preserveExistingName: preserveExistingName
                ))
            } catch {
                result = .failure(error)
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = nil
                self.nextAutoUpdateCheck = Date().addingTimeInterval(3600)
                switch result {
                case .success(let summary):
                    self.nodeCount = summary.nodeCount
                    self.hasSubscriptionLink = true
                    self.subscriptionAddress = summary.effectiveAddress
                    if purpose == .setup {
                        self.notice = "订阅已加入：\(summary.name)，共 \(summary.nodeCount) 个节点。"
                    } else {
                        self.notice = "订阅已更新，节点列表与用量信息已刷新。"
                    }
                    self.refresh()
                    self.dispatchAfter(0.8) { [weak self] in self?.refresh() }
                    completion?(.success(summary))
                    self.primeGroupsAfterImport(api)
                case .failure(let error):
                    self.nextAutoUpdateCheck = Date().addingTimeInterval(3600)
                    self.notice = "\(purpose.failurePrefix)\(error.localizedDescription)"
                    self.refresh()
                    completion?(.failure(error))
                }
            }
        }
    }

    private func primeGroupsAfterImport(_ api: ClashAPI) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            try? api.primeGroup("一元自动")
            try? api.primeGroup("AI 自动")
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }
    }

    private func dispatchAfter(_ delay: TimeInterval, _ block: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block)
    }

    func startEngine() {
        EngineManager.shared.startIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.refresh() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in self?.refresh() }
    }

    func openConfigFolder() {
        NSWorkspace.shared.open(appSupportDirectory())
    }

    func quit() {
        NSApp.terminate(nil)
    }
}

struct RouteRowView: View {
    let icon: String
    let title: String
    let subtitle: String
    let value: String
    let tint: Color

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(subtitle).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 190, alignment: .trailing)
                .help(value)
        }
    }
}

struct DiagnosticRow: View {
    let item: DiagnosticItem
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: item.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(item.ok ? Color.green : Color.orange)
            Text(item.title).font(.callout)
            Spacer()
            Text(item.detail)
                .font(.caption.monospacedDigit())
                .foregroundStyle(item.ok ? Color.gray : Color.orange)
        }
    }
}

struct SubscriptionSetupView: View {
    @EnvironmentObject var model: ProxyModel
    let isOnboarding: Bool
    let onSuccess: (() -> Void)?
    let onCancel: (() -> Void)?

    @State private var inputMode = 0
    @State private var linkText = ""
    @State private var serverText = ""
    @State private var tokenText = ""
    @State private var errorText: String?

    private var isBusy: Bool { model.busy != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(isOnboarding ? "先接入你的机场订阅" : "订阅设置")
                    .font(.title3.weight(.bold))
                Text(isOnboarding
                     ? "顺路还没有可用节点。拿到机场的 Clash 订阅链接后，粘贴到下面；验证通过会自动加入节点并刷新线路。"
                     : "替换订阅时，新链接验证失败会完整恢复当前节点和链接。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !isOnboarding {
                currentSubscriptionSummary
            }

            Picker("订阅输入方式", selection: $inputMode) {
                Text("粘贴订阅链接").tag(0)
                Text("站点地址 + Token").tag(1)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .disabled(isBusy)

            if inputMode == 0 {
                directLinkInput
            } else {
                serverTokenInput
            }

            guideCard

            if let busy = model.busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.callout).foregroundStyle(.secondary)
                }
            }
            if let errorText {
                Text(errorText)
                    .font(.callout)
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if !isOnboarding {
                    Button("取消") { onCancel?() }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .keyboardShortcut(.cancelAction)
                        .disabled(isBusy)
                }
                Button(action: submit) {
                    Label(isOnboarding ? "验证并加入" : "保存并替换",
                          systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isBusy)
            }

            Text("链接只保存在本机（权限 0600），只会向该机场发起请求。链接里的 token 等同于密码，不要分享给别人。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var directLinkInput: some View {
        VStack(alignment: .leading, spacing: 7) {
            TextField("粘贴 Clash 订阅链接，例如 https://…/subscribe?token=…", text: $linkText)
                .textFieldStyle(.roundedBorder)
                .disabled(isBusy)
                .onSubmit(submit)
            HStack(spacing: 8) {
                Button("从剪贴板粘贴") { pasteClipboard() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBusy)
                Text("能识别带说明文字的整段内容").font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    private var serverTokenInput: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("站点地址，例如 https://example.com:5000", text: $serverText)
                .textFieldStyle(.roundedBorder)
                .disabled(isBusy)
            SecureField("订阅 Token（不是登录密码）", text: $tokenText)
                .textFieldStyle(.roundedBorder)
                .disabled(isBusy)
                .onSubmit(submit)
            Text("会自动拼成「站点地址/api/v1/client/subscribe?token=…」，适用于常见 V2Board 面板。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var guideCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("怎么获取订阅链接？", systemImage: "questionmark.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.blue)
            guideRow("1", "登录机场面板，找到「一键订阅」「订阅地址」或「导入到 Clash」。")
            guideRow("2", "格式选 Clash / Mihomo / Meta，再点「复制订阅地址」。")
            guideRow("3", "链接通常形如 https://…/api/v1/client/subscribe?token=…，其中的 token 等同于密码。")
            guideRow("4", "只看到站点和 Token？切到「站点地址 + Token」，会自动拼接常见的 V2Board 订阅地址。")
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func guideRow(_ number: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(number)
                .font(.caption2.monospacedDigit().weight(.bold))
                .foregroundStyle(.blue)
                .frame(width: 12, alignment: .leading)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var currentSubscriptionSummary: some View {
        if model.hasSubscriptionLink, !model.subscriptionAddress.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前订阅（Token 已隐藏）").font(.caption2).foregroundStyle(.secondary)
                    Text(model.subscriptionAddress)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.subscriptionAddress)
                }
                Spacer(minLength: 0)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            Label("还没有配置订阅链接；当前节点可能来自手工放置的 provider 文件。",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pasteClipboard() {
        guard let raw = NSPasteboard.general.string(forType: .string),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorText = "剪贴板里没有可用的文本。"
            return
        }
        linkText = raw
        errorText = nil
    }

    private func submit() {
        guard !isBusy else {
            errorText = "正在处理其他操作，请稍候再试。"
            return
        }
        errorText = nil
        let link: URL
        do {
            if inputMode == 0 {
                link = try SubscriptionLinks.directLink(from: linkText)
            } else {
                link = try SubscriptionLinks.link(server: serverText, token: tokenText)
            }
        } catch {
            errorText = error.localizedDescription
            return
        }
        model.configureSubscription(link: link, replacingExisting: !isOnboarding) { result in
            switch result {
            case .success:
                onSuccess?()
            case .failure(let error):
                errorText = error.localizedDescription
            }
        }
    }
}

struct SubscriptionSettingsSheet: View {
    @EnvironmentObject var model: ProxyModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SubscriptionSetupView(isOnboarding: false, onSuccess: { dismiss() }, onCancel: { dismiss() })
            .environmentObject(model)
            .padding(22)
            .frame(width: 480, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct PanelView: View {
    @State private var showSubscriptionSettings = false
    @EnvironmentObject var model: ProxyModel

    private var takeoverOn: Bool { model.tunOn || model.proxyOn }
    private var takeoverBadge: String {
        if model.tunOn { return "已接管 · TUN" }
        if model.proxyOn { return "已接管 · 代理" }
        return "未接管"
    }
    private var takeoverColor: Color { takeoverOn ? .green : .orange }
    private var modeHint: String {
        if model.tunOn { return "全局 TUN 已接管所有流量（包括终端 App）。" }
        if model.proxyOn { return "系统代理已开启：浏览器等生效；终端需单独设置代理。" }
        return "当前未接管。选「系统代理」或「全局 TUN」开始。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            header
            if model.engineReady {
                if model.subscriptionReady {
                    if !model.planLine.isEmpty {
                        Label(model.planLine, systemImage: "ticket.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    routeCard
                    actions
                    if let busy = model.busy {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(busy).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    if let notice = model.notice {
                        Text(notice)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !model.diagnostics.isEmpty {
                        diagnosticCard
                    }
                    footer
                } else {
                    subscriptionOnboarding
                }
            } else {
                engineDown
            }
        }
        .padding(20)
        .frame(width: 440, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showSubscriptionSettings) {
            SubscriptionSettingsSheet()
                .environmentObject(model)
        }
    }

    private var subscriptionOnboarding: some View {
        VStack(alignment: .leading, spacing: 12) {
            SubscriptionSetupView(isOnboarding: true, onSuccess: nil, onCancel: nil)
            HStack(spacing: 8) {
                Button("配置与日志") { model.openConfigFolder() }
                    .buttonStyle(.link)
                Spacer()
                Button("退出") { model.quit() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11)
                    .fill(LinearGradient(colors: [Color(red: 0.05, green: 0.56, blue: 0.74), Color(red: 0.04, green: 0.68, blue: 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 40, height: 40)
                Image(systemName: "paperplane.fill")
                    .foregroundStyle(.white)
                    .font(.system(size: 19, weight: .semibold))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("顺路").font(.system(size: 23, weight: .bold, design: .rounded))
                Text("独立版 · 自带 mihomo · 可切全局 TUN").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 5) {
                Image(systemName: takeoverOn ? "checkmark.circle.fill" : "pause.circle")
                Text(takeoverBadge)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(takeoverColor)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(takeoverColor.opacity(0.12), in: Capsule())
        }
    }

    private var routeCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("现在走哪条路")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            RouteRowView(icon: "globe.asia.australia.fill", title: "普通网站", subtitle: "自动挑最快的，挂了自动换", value: model.primaryLine, tint: .blue)
            Divider().padding(.leading, 36)
            RouteRowView(icon: "sparkles", title: "AI 网站", subtitle: "ChatGPT / Claude / Gemini", value: model.aiLine, tint: .purple)
            Divider().padding(.leading, 36)
            RouteRowView(icon: "house.fill", title: "国内网站", subtitle: "百度、淘宝、DeepSeek 不走代理", value: "直连", tint: .teal)
        }
        .padding(13)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var actions: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    model.runDiagnostics()
                } label: {
                    Label("一键体检", systemImage: "waveform.path.ecg")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.busy != nil)

                Button {
                    model.retest()
                } label: {
                    Label("重新测速选线", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(model.busy != nil)
            }
            HStack(spacing: 8) {
                Text("接管方式")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("接管方式", selection: Binding(
                    get: { model.activeMode },
                    set: { model.setMode($0) }
                )) {
                    Text("直连").tag("off")
                    Text("系统代理").tag("system")
                    Text("全局 TUN").tag("tun")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(model.busy != nil)
            }
            if !model.helperInstalled {
                HStack {
                    Button("安装全局 TUN 组件（需一次管理员授权）") { model.installHelper() }
                        .buttonStyle(.link)
                    Spacer()
                }
            }
        }
    }

    private var diagnosticCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("刚才的体检")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(model.diagnostics) { item in
                DiagnosticRow(item: item)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button("更新订阅") { model.updateSubscription() }
                    .buttonStyle(.link)
                    .disabled(model.busy != nil)
                Button("订阅设置") { showSubscriptionSettings = true }
                    .buttonStyle(.link)
                    .disabled(model.busy != nil)
                Button("配置与日志") { model.openConfigFolder() }
                    .buttonStyle(.link)
                Spacer()
                Toggle("登录时自启", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.checkbox)
                .font(.caption)
                .disabled(model.busy != nil)
                Button("退出") { model.quit() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            Text(modeHint)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var engineDown: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("内置 mihomo 内核没有起来").font(.headline)
            Text("顺路自带内核、规则、geo 数据和配置，不依赖 Clash Verge。它只在本机运行，并接管系统代理或全局 TUN。点「重试启动」；再不行就看日志。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = model.engineError {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("重试启动") { model.startEngine() }
                    .buttonStyle(.borderedProminent)
                Button("配置与日志") { model.openConfigFolder() }
                    .buttonStyle(.bordered)
                Spacer()
                Button("退出") { model.quit() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = ProxyModel()
    var window: NSWindow!
    var statusItem: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        let controller = NSHostingController(rootView: PanelView().environmentObject(model))
        let window = NSWindow(contentViewController: controller)
        window.title = "顺路"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(NSSize(width: 440, height: 620))
        window.center()
        self.window = window

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let image = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: "顺路") {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "顺路"
            }
            button.toolTip = "顺路"
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.setAccessibilityLabel("顺路")
        }
        self.statusItem = item

        showPanel()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "顺路")
        appMenu.addItem(withTitle: "关于顺路", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "隐藏顺路", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出顺路", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)
        NSApp.mainMenu = mainMenu
    }

    @objc func togglePanel(_ sender: Any?) {
        if window.isVisible && window.isKeyWindow {
            window.orderOut(nil)
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showPanel() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        _ = try? ClashAPI().patchTun(false)
        _ = SystemProxy.disable()
        EngineManager.shared.stop()
    }
}

@main
struct OpenProxyMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}
