import Foundation

enum SubscriptionInputError: LocalizedError, Equatable {
    case emptyLink
    case invalidLink
    case unsupportedScheme
    case missingHost
    case invalidServer
    case missingToken
    case invalidToken

    var errorDescription: String? {
        switch self {
        case .emptyLink:
            return "请先粘贴订阅链接，或填写站点地址和 Token。"
        case .invalidLink:
            return "这不是有效的订阅链接，请检查地址是否完整。"
        case .unsupportedScheme:
            return "订阅链接只支持 http 或 https 地址。"
        case .missingHost:
            return "订阅链接缺少站点域名。"
        case .invalidServer:
            return "站点地址无效，请填写类似 https://example.com:5000 的地址。"
        case .missingToken:
            return "请填写订阅 Token。它通常在机场面板的「一键订阅」或「复制订阅地址」里，不是登录密码。"
        case .invalidToken:
            return "订阅 Token 里有换行或控制字符，请重新从面板复制。"
        }
    }
}

/// Pure input parsing for onboarding and settings. Keeping this separate from the
/// UI makes the usual "site + token" URL construction easy to unit test.
enum SubscriptionLinks {
    static func directLink(from raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SubscriptionInputError.emptyLink }

        var candidate = candidateSpan(from: trimmed)
        if !candidate.contains("://") {
            candidate = "https://" + candidate
        }
        guard !candidate.contains(where: { $0.isWhitespace }),
              !candidate.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else {
            throw SubscriptionInputError.invalidLink
        }
        guard let components = URLComponents(string: candidate) else {
            throw SubscriptionInputError.invalidLink
        }
        let scheme = components.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else {
            throw SubscriptionInputError.unsupportedScheme
        }
        guard let host = components.host, !host.isEmpty else {
            throw SubscriptionInputError.missingHost
        }
        guard let url = components.url else { throw SubscriptionInputError.invalidLink }
        return url
    }

    /// Builds the standard V2Board-style subscription link from a site address
    /// and token. If the user pasted a complete subscription link into the site
    /// field, it is accepted as-is; a separately supplied token overrides its
    /// token query value.
    static func link(server rawServer: String, token rawToken: String) throws -> URL {
        let server = rawServer.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !server.isEmpty else { throw SubscriptionInputError.invalidServer }

        var candidate = candidateSpan(from: server)
        if !candidate.contains("://") {
            candidate = "https://" + candidate
        }
        guard !candidate.contains(where: { $0.isWhitespace }),
              !candidate.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else {
            throw SubscriptionInputError.invalidServer
        }
        guard let components = URLComponents(string: candidate) else {
            throw SubscriptionInputError.invalidServer
        }
        let scheme = components.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else {
            throw SubscriptionInputError.unsupportedScheme
        }
        guard let host = components.host, !host.isEmpty else {
            throw SubscriptionInputError.invalidServer
        }
        guard !token.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw SubscriptionInputError.invalidToken
        }

        let path = components.path
        let hasEndpointPath = !path.isEmpty && path != "/"
        let tokenItem = components.queryItems?.first(where: { $0.name.lowercased() == "token" })

        // The "site address" field can also take a full link copied from the
        // provider. Preserve it so non-V2Board panels keep working.
        if hasEndpointPath, let tokenItem {
            let resolved = token.isEmpty
                ? (tokenItem.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                : token
            guard !resolved.isEmpty else { throw SubscriptionInputError.missingToken }
            if token.isEmpty {
                guard let url = components.url else { throw SubscriptionInputError.invalidLink }
                return url
            }

            var adjusted = components
            adjusted.queryItems = (components.queryItems ?? []).map { item in
                item.name.lowercased() == "token" ? URLQueryItem(name: item.name, value: resolved) : item
            }
            guard let url = adjusted.url else { throw SubscriptionInputError.invalidLink }
            return url
        }

        guard !token.isEmpty else { throw SubscriptionInputError.missingToken }
        var result = components
        let basePath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if basePath.hasSuffix("api/v1/client/subscribe") {
            result.path = "/" + basePath
        } else if basePath.isEmpty {
            result.path = "/api/v1/client/subscribe"
        } else {
            result.path = "/" + basePath + "/api/v1/client/subscribe"
        }
        result.queryItems = [URLQueryItem(name: "token", value: token)]
        result.fragment = nil
        guard let url = result.url else { throw SubscriptionInputError.invalidLink }
        return url
    }

    /// First try the link exactly as given. Some V2Board deployments only return
    /// Clash YAML when the explicit flag is present, so keep that as a fallback.
    static func requestVariants(for link: URL) -> [URL] {
        var variants = [link]
        guard var components = URLComponents(url: link, resolvingAgainstBaseURL: false) else {
            return variants
        }
        let items = components.queryItems ?? []
        if items.contains(where: {
            $0.name.lowercased() == "flag" && ($0.value ?? "").lowercased() == "clash"
        }) {
            return variants
        }
        components.queryItems = items.filter { $0.name.lowercased() != "flag" }
            + [URLQueryItem(name: "flag", value: "clash")]
        if let fallback = components.url, fallback != link {
            variants.append(fallback)
        }
        return variants
    }

    /// A safe, token-free address for status text and UI.
    static func displayAddress(for link: URL) -> String {
        guard var components = URLComponents(url: link, resolvingAgainstBaseURL: false) else {
            return "已配置的订阅"
        }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        guard let host = components.host, !host.isEmpty,
              let address = components.string else { return "已配置的订阅" }
        return address
    }

    /// curl reads this from stdin (`--config -`), so the subscription token is
    /// not exposed in the process argument list.
    static func curlConfig(for link: URL) -> String? {
        let text = link.absoluteString
        guard !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "url = \"\(escaped)\"\n"
    }

    private static func extractHTTPSpan(from text: String) -> String? {
        let pattern = #"https?://[^\s<>"'，。；：！？、）】》」』“”‘’]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        for match in matches {
            var value = nsText.substring(with: match.range)
            while let scalar = value.unicodeScalars.last, trailingPunctuation.contains(scalar) {
                value.removeLast()
            }
            if !value.isEmpty { return value }
        }
        return nil
    }

    private static func candidateSpan(from text: String) -> String {
        let lower = text.lowercased()
        // If the field itself starts with a scheme, treat the whole string as
        // the URL. Extracting a prefix would silently accept malformed links
        // such as "https://example.com/a b".
        var value = lower.hasPrefix("http://") || lower.hasPrefix("https://")
            ? text
            : (extractHTTPSpan(from: text) ?? text)
        while let scalar = value.unicodeScalars.last, trailingPunctuation.contains(scalar) {
            value.removeLast()
        }
        return value
    }

    private static let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?，。；：！？）】》」』")
}

enum SubscriptionFormat {
    /// Conservative structural check. The authoritative node count still comes
    /// from mihomo after reloading the provider via its controller API.
    static func isClashConfiguration(_ raw: String) -> Bool {
        var text = raw
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let lines = text.components(separatedBy: .newlines)
        var index = 0
        while index < lines.count {
            let line = lines[index]
            guard !line.isEmpty, line.first != " ", line.first != "\t" else {
                index += 1
                continue
            }
            guard let colon = line.firstIndex(of: ":") else {
                index += 1
                continue
            }
            let key = line[..<colon]
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard key == "proxies" else {
                index += 1
                continue
            }
            var value = String(line[line.index(after: colon)...])
            if let comment = value.firstIndex(of: "#") {
                value = String(value[..<comment])
            }
            let compact = value.filter { !$0.isWhitespace }
            if !compact.isEmpty {
                return compact != "[]" && compact != "{}" && compact != "null" && compact != "~"
            }
            var next = index + 1
            while next < lines.count {
                let itemLine = lines[next]
                let trimmed = itemLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") {
                    next += 1
                    continue
                }
                guard itemLine.first == " " || itemLine.first == "\t" else { return false }
                return trimmed.hasPrefix("-")
            }
            return false
        }
        return false
    }

    static func looksLikeBase64Subscription(_ raw: String) -> Bool {
        let compact = raw.filter { !$0.isWhitespace }
        guard compact.count >= 40 else { return false }
        var value = compact
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = value.count % 4
        if remainder != 0 { value += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: value),
              let decoded = String(data: data, encoding: .utf8) else {
            return false
        }
        return decoded.contains("://")
    }

    static func looksLikeHTML(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        return lower.contains("<html") || lower.contains("<!doctype html") || lower.contains("<body")
    }

    static func invalidResponseReason(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "订阅站点返回了空内容，请稍后重试。"
        }
        if looksLikeBase64Subscription(trimmed) {
            return "返回的是 Base64 通用订阅，不是 Clash 配置。请在机场面板选择 Clash / Mihomo 格式后重试，或粘贴 Clash 订阅链接。"
        }
        if looksLikeHTML(trimmed) {
            return "返回的是网页而不是订阅配置。链接可能已失效或需要登录；请从面板重新复制 Clash 订阅地址。"
        }
        return "返回内容不是 Clash 配置（需要包含非空的 proxies 列表）。请确认选择的是 Clash / Mihomo 订阅格式。"
    }
}

enum SubscriptionHeaders {
    /// Parses `Subscription-Userinfo` across redirects; later values win.
    static func userInfo(fromHeaderDump dump: String) -> [String: Int] {
        let allowed: Set<String> = ["upload", "download", "total", "expire"]
        var result: [String: Int] = [:]
        for value in headerValues(named: "subscription-userinfo", in: dump) {
            for pair in value.split(separator: ";") {
                let parts = pair.split(separator: "=", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard allowed.contains(key),
                      let number = Int(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    continue
                }
                result[key] = number
            }
        }
        return result
    }

    static func profileTitle(fromHeaderDump dump: String) -> String? {
        var title: String?
        for rawValue in headerValues(named: "profile-title", in: dump) {
            var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            if value.lowercased().hasPrefix("base64:") {
                let encoded = String(value.dropFirst("base64:".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard let data = Data(base64Encoded: encoded),
                      let decoded = String(data: data, encoding: .utf8) else {
                    continue
                }
                value = decoded
            }
            let cleaned = value.unicodeScalars
                .map { scalar in
                    CharacterSet.newlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar)
                        ? " "
                        : String(scalar)
                }
                .joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            title = String(cleaned.prefix(80))
        }
        return title
    }

    private static func headerValues(named name: String, in dump: String) -> [String] {
        let target = name.lowercased()
        var values: [String] = []
        for rawLine in dump.components(separatedBy: .newlines) {
            guard let colon = rawLine.firstIndex(of: ":") else { continue }
            let key = rawLine[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard key == target else { continue }
            values.append(rawLine[rawLine.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return values
    }
}
