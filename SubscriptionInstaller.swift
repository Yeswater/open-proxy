import Foundation

struct SubscriptionFetchPayload {
    let body: String
    let headerDump: String
    let effectiveURL: URL
    let usedFlagClashFallback: Bool
}

struct SubscriptionImportSummary {
    let nodeCount: Int
    let name: String
    let effectiveAddress: String
    let usedFlagClashFallback: Bool
}

enum SubscriptionInstallError: LocalizedError, Equatable {
    case invalidFormat
    case storage(String)
    case providerReload(String)
    case emptyProvider

    var errorDescription: String? {
        switch self {
        case .invalidFormat:
            return "返回内容不是有效的 Clash 配置，已取消导入。"
        case .storage(let detail):
            return "保存订阅文件失败（\(detail)），已恢复原配置。"
        case .providerReload(let detail):
            return "内核没有接受新订阅（\(detail)），已恢复原配置。"
        case .emptyProvider:
            return "内核重载后节点数为 0，已恢复原配置。"
        }
    }
}

/// Installs a validated subscription with a rollback-safe transaction:
/// download/validation happens outside this type; here the provider file,
/// subscription URL and metadata are written, reloaded, and verified. Any
/// failure restores all three files and asks mihomo to reload the old provider.
struct SubscriptionInstaller {
    let supportDir: URL
    let reloadProvider: (String) throws -> Int

    init(supportDir: URL, reloadProvider: @escaping (String) throws -> Int) {
        self.supportDir = supportDir
        self.reloadProvider = reloadProvider
    }

    func install(payload: SubscriptionFetchPayload, preserveExistingName: Bool,
                 now: Date = Date()) throws -> SubscriptionImportSummary {
        guard SubscriptionFormat.isClashConfiguration(payload.body) else {
            throw SubscriptionInstallError.invalidFormat
        }

        let fm = FileManager.default
        let providerDir = supportDir.appendingPathComponent("providers", isDirectory: true)
        let providerURL = providerDir.appendingPathComponent("yiyuan.yaml")
        let backupURL = providerDir.appendingPathComponent("yiyuan.yaml.bak")
        let subscriptionURL = supportDir.appendingPathComponent("subscription.txt")
        let metaURL = supportDir.appendingPathComponent("meta.json")

        let oldProvider = fm.contents(atPath: providerURL.path)
        let oldSubscription = fm.contents(atPath: subscriptionURL.path)
        let oldMeta = fm.contents(atPath: metaURL.path)
        var oldMetaObject: [String: Any] = [:]
        if let oldMeta,
           let object = try? JSONSerialization.jsonObject(with: oldMeta) as? [String: Any] {
            oldMetaObject = object
        }

        let title = SubscriptionHeaders.profileTitle(fromHeaderDump: payload.headerDump)
        let oldName = oldMetaObject["name"] as? String
        let name = title
            ?? (preserveExistingName ? oldName : nil)
            ?? "我的订阅"

        var meta = oldMetaObject
        for key in ["upload", "download", "total", "expire"] {
            meta.removeValue(forKey: key)
        }
        for (key, value) in SubscriptionHeaders.userInfo(fromHeaderDump: payload.headerDump) {
            meta[key] = value
        }
        meta["name"] = name
        meta["lastUpdated"] = Int(now.timeIntervalSince1970)
        meta["updateIntervalHours"] = 24

        let providerData = Data(payload.body.utf8)
        let subscriptionData = Data((payload.effectiveURL.absoluteString + "\n").utf8)
        let metaData: Data
        do {
            metaData = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
        } catch {
            throw SubscriptionInstallError.storage(error.localizedDescription)
        }

        do {
            try ensurePrivateDirectory(supportDir)
            try ensurePrivateDirectory(providerDir)
            try writePrivate(providerData, to: providerURL)
            try writePrivate(subscriptionData, to: subscriptionURL)
            try writePrivate(metaData, to: metaURL)

            let nodeCount = try reloadProvider("yiyuan")
            guard nodeCount > 0 else { throw SubscriptionInstallError.emptyProvider }

            if let oldProvider, !oldProvider.isEmpty {
                // Keep a private backup for manual recovery, matching the old
                // update flow. This is best effort and not part of the commit.
                try? writePrivate(oldProvider, to: backupURL)
            }
            return SubscriptionImportSummary(
                nodeCount: nodeCount,
                name: name,
                effectiveAddress: SubscriptionLinks.displayAddress(for: payload.effectiveURL),
                usedFlagClashFallback: payload.usedFlagClashFallback
            )
        } catch {
            restore(oldProvider, to: providerURL)
            restore(oldSubscription, to: subscriptionURL)
            restore(oldMeta, to: metaURL)
            _ = try? reloadProvider("yiyuan")

            if let installError = error as? SubscriptionInstallError {
                throw installError
            }
            if (error as NSError).domain == NSCocoaErrorDomain {
                throw SubscriptionInstallError.storage(error.localizedDescription)
            }
            throw SubscriptionInstallError.providerReload(error.localizedDescription)
        }
    }

    private func ensurePrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    private func writePrivate(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func restore(_ data: Data?, to url: URL) {
        if let data {
            try? writePrivate(data, to: url)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
