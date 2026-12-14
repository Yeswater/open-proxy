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
            let fallbackName = (proxies["自动选择"] as? [String: Any])?["now"] as? String ?? "一元自动"
            let fallbackNode = ((proxies[fallbackName] as? [String: Any])?["now"] as? String) ?? "—"
            let provider = fallbackName.contains("魔戒") ? "魔戒" : (fallbackName.contains("一元") ? "一元" : fallbackName)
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
            for name in ["config.yaml", "geosite.dat", "geoip.dat", "Country.mmdb", "meta.json", "subscription.txt"] {
                let dst = supportDir.appendingPathComponent(name)
                if !fm.fileExists(atPath: dst.path) {
                    guard let src = Bundle.main.resourceURL?.appendingPathComponent(name) else {
                        return "缺少内置资源：\(name)"
                    }
                    try fm.copyItem(at: src, to: dst)
                }
            }
            let providerDir = supportDir.appendingPathComponent("providers", isDirectory: true)
            try fm.createDirectory(at: providerDir, withIntermediateDirectories: true)
            for name in ["yiyuan.yaml", "mojie.yaml"] {
                let dst = providerDir.appendingPathComponent(name)
                if !fm.fileExists(atPath: dst.path),
                   let src = Bundle.main.resourceURL?.appendingPathComponent("providers/\(name)") {
                    try fm.copyItem(at: src, to: dst)
                }
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func startIfNeeded() {
        if let process, process.isRunning { return }
        if ClashAPI().reachable() { return }
        if isHelperInstalled {
            lastError = "全局接管助手正在启动，稍等一下…"
            return
        }
        if let error = bootstrap() {
            lastError = error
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
                if snapshot.engineReady {
                    self.engineError = nil
                    self.primaryLine = snapshot.primaryLine
                    self.aiLine = snapshot.aiLine
                    self.planLine = snapshot.planLine
                    if !self.didInitialAutoTakeover {
                        self.didInitialAutoTakeover = true
                        let wanted = UserDefaults.standard.object(forKey: "takeoverWanted") == nil
                            ? true
                            : UserDefaults.standard.bool(forKey: "takeoverWanted")
                        if wanted {
                            self.setMode(self.preferredMode)
                        }
                    }
                    self.autoUpdateIfDue()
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

    private func subscriptionIsDue() -> Bool {
        let file = appSupportDirectory().appendingPathComponent("meta.json")
        guard let data = try? Data(contentsOf: file),
              let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let last = (meta["lastUpdated"] as? NSNumber)?.doubleValue else { return false }
        return Date().timeIntervalSince1970 - last > 86400
    }

    private func autoUpdateIfDue() {
        guard busy == nil else { return }
        if let next = nextAutoUpdateCheck, Date() < next { return }
        if subscriptionIsDue() {
            updateSubscription(auto: true)
        } else {
            nextAutoUpdateCheck = Date().addingTimeInterval(3600)
        }
    }

    func updateSubscription(auto: Bool = false) {
        guard busy == nil else { return }
        busy = auto ? "正在自动更新订阅…" : "正在更新订阅…"
        let support = appSupportDirectory()
        let providerPath = support.appendingPathComponent("providers/yiyuan.yaml")
        let backupPath = support.appendingPathComponent("providers/yiyuan.yaml.bak")
        let bodyPath = support.appendingPathComponent("providers/yiyuan.tmp.yaml")
        let headerPath = support.appendingPathComponent("providers/yiyuan.headers.tmp")
        let urlPath = support.appendingPathComponent("subscription.txt")
        let metaPath = support.appendingPathComponent("meta.json")
        let api = self.api

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var failure: String?
            do {
                let url = try String(contentsOf: urlPath, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard url.hasPrefix("https://") || url.hasPrefix("http://") else {
                    throw APIError(message: "subscription.txt 里的订阅链接无效")
                }
                let fm = FileManager.default
                try fm.createDirectory(at: support.appendingPathComponent("providers"), withIntermediateDirectories: true)
                try? fm.removeItem(at: bodyPath)
                try? fm.removeItem(at: headerPath)

                var fetched = false
                for useProxy in [false, true] {
                    var args = ["--silent", "--show-error", "--location", "--max-time", "30",
                                "--user-agent", "clash.meta", "--dump-header", headerPath.path,
                                "--output", bodyPath.path]
                    if useProxy { args += ["-x", "http://127.0.0.1:7890"] }
                    args.append(url)
                    let result = SystemProxy.run("/usr/bin/curl", args)
                    if result.ok, let text = try? String(contentsOf: bodyPath, encoding: .utf8),
                       text.count > 1000, text.contains("proxies:") {
                        fetched = true
                        break
                    }
                }
                guard fetched else { throw APIError(message: "下载失败，或返回的不是 Clash 格式订阅") }

                if fm.fileExists(atPath: providerPath.path) {
                    try? fm.removeItem(at: backupPath)
                    try fm.copyItem(at: providerPath, to: backupPath)
                }
                try? fm.removeItem(at: providerPath)
                try fm.moveItem(at: bodyPath, to: providerPath)

                do {
                    try api.updateProvider("yiyuan")
                    let count = api.providerProxyCount("yiyuan") ?? 0
                    if count <= 0 { throw APIError(message: "节点重载后数量为 0") }
                } catch {
                    if fm.fileExists(atPath: backupPath.path) {
                        try? fm.removeItem(at: providerPath)
                        try? fm.copyItem(at: backupPath, to: providerPath)
                        try? api.updateProvider("yiyuan")
                    }
                    throw APIError(message: "节点重载失败，已保留旧节点：\(error.localizedDescription)")
                }

                var meta = (try? JSONSerialization.jsonObject(with: Data(contentsOf: metaPath)) as? [String: Any]) ?? [:]
                if let header = try? String(contentsOf: headerPath, encoding: .utf8) {
                    let pattern = "(upload|download|total|expire)=([0-9]+)"
                    if let regex = try? NSRegularExpression(pattern: pattern) {
                        let range = NSRange(location: 0, length: (header as NSString).length)
                        for match in regex.matches(in: header, range: range) {
                            guard match.numberOfRanges == 3,
                                  let keyRange = Range(match.range(at: 1), in: header),
                                  let valueRange = Range(match.range(at: 2), in: header),
                                  let value = Int(header[valueRange]) else { continue }
                            meta[String(header[keyRange])] = value
                        }
                    }
                }
                meta["lastUpdated"] = Int(Date().timeIntervalSince1970)
                meta["updateIntervalHours"] = 24
                let out = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
                try out.write(to: metaPath, options: .atomic)
                try? api.primeGroup("一元自动")
                try? api.primeGroup("AI 自动")
                try? fm.removeItem(at: headerPath)
            } catch {
                failure = error.localizedDescription
            }

            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = nil
                if let failure {
                    self.nextAutoUpdateCheck = Date().addingTimeInterval(3600)
                    self.notice = "更新订阅失败：\(failure)"
                } else {
                    self.nextAutoUpdateCheck = Date().addingTimeInterval(3600)
                    self.notice = "订阅已更新，节点列表与用量信息已刷新。"
                }
                self.refresh()
            }
        }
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

struct PanelView: View {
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
                engineDown
            }
        }
        .padding(20)
        .frame(width: 440, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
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
