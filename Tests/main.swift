import Foundation

private var failures = 0
private var checks = 0

private func check(_ condition: @autoclosure () -> Bool, _ message: String,
                   file: StaticString = #filePath, line: UInt = #line) {
    checks += 1
    if !condition() {
        failures += 1
        print("FAIL \(file):\(line): \(message)")
    }
}

private func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String,
                                      file: StaticString = #filePath, line: UInt = #line) {
    checks += 1
    if actual != expected {
        failures += 1
        print("FAIL \(file):\(line): \(message)\n  actual:   \(actual)\n  expected: \(expected)")
    }
}

private func checkThrows<T>(_ expected: SubscriptionInputError, _ message: String,
                            file: StaticString = #filePath, line: UInt = #line,
                            _ body: () throws -> T) {
    checks += 1
    do {
        _ = try body()
        failures += 1
        print("FAIL \(file):\(line): \(message) — did not throw")
    } catch let error as SubscriptionInputError {
        if error != expected {
            failures += 1
            print("FAIL \(file):\(line): \(message) — got \(error), expected \(expected)")
        }
    } catch {
        failures += 1
        print("FAIL \(file):\(line): \(message) — unexpected error \(error)")
    }
}

// MARK: - Link construction

checkEqual(
    try SubscriptionLinks.link(server: "https://sub.example.com:8443", token: " tok123 ").absoluteString,
    "https://sub.example.com:8443/api/v1/client/subscribe?token=tok123",
    "site + token builds the V2Board subscription URL"
)
checkEqual(
    try SubscriptionLinks.link(server: "sub.example.com/", token: "abc").absoluteString,
    "https://sub.example.com/api/v1/client/subscribe?token=abc",
    "bare host defaults to HTTPS and drops a trailing slash"
)
checkEqual(
    try SubscriptionLinks.link(server: "http://127.0.0.1:5000/panel/", token: "abc").absoluteString,
    "http://127.0.0.1:5000/panel/api/v1/client/subscribe?token=abc",
    "subpath and HTTP are preserved"
)
checkEqual(
    try SubscriptionLinks.link(server: "https://example.com/api/v1/client/subscribe?token=old&flag=clash", token: "new").queryDictionary(),
    ["token": "new", "flag": "clash"],
    "a supplied token overrides a pasted endpoint link without losing other query items"
)
checkEqual(
    try SubscriptionLinks.link(server: "https://example.com/custom/sub?token=abc", token: "").absoluteString,
    "https://example.com/custom/sub?token=abc",
    "a complete link pasted into the site field is preserved"
)
checkEqual(
    try SubscriptionLinks.link(server: "https://example.com/api/v1/client/subscribe?token=abc", token: "").absoluteString,
    "https://example.com/api/v1/client/subscribe?token=abc",
    "standard endpoint link in the site field is preserved"
)
let encodedToken = try SubscriptionLinks.link(server: "example.com", token: "abc&x=1")
checkEqual(encodedToken.queryItems().first(where: { $0.0 == "token" })?.1, "abc&x=1",
           "token is query-encoded, not treated as extra parameters")
check(!encodedToken.absoluteString.contains("&x=1"), "raw token content must not become query structure")
checkThrows(.missingToken, "base site without token", { try SubscriptionLinks.link(server: "example.com", token: "  ") })
checkThrows(.missingToken, "endpoint link with an empty token", {
    try SubscriptionLinks.link(server: "https://example.com/api/v1/client/subscribe?token=", token: "")
})
checkThrows(.unsupportedScheme, "site field rejects ftp", {
    try SubscriptionLinks.link(server: "ftp://example.com", token: "abc")
})
checkThrows(.invalidServer, "empty site field", { try SubscriptionLinks.link(server: " ", token: "abc") })
checkThrows(.invalidToken, "token with a newline is rejected", {
    try SubscriptionLinks.link(server: "example.com", token: "abc\ndef")
})

// MARK: - Pasted links

checkEqual(
    try SubscriptionLinks.directLink(from: "  复制这个链接 https://sub.example.com/sub?token=abc，然后粘贴  ").absoluteString,
    "https://sub.example.com/sub?token=abc",
    "a URL enclosed in explanatory clipboard text is extracted"
)
checkEqual(
    try SubscriptionLinks.directLink(from: "sub.example.com/sub?token=abc").absoluteString,
    "https://sub.example.com/sub?token=abc",
    "a pasted link without a scheme defaults to HTTPS"
)
checkEqual(
    try SubscriptionLinks.directLink(from: "https://example.com/sub?token=abc.").absoluteString,
    "https://example.com/sub?token=abc",
    "trailing sentence punctuation is removed"
)
checkThrows(.emptyLink, "empty pasted link", { try SubscriptionLinks.directLink(from: " \n ") })
checkThrows(.unsupportedScheme, "direct link rejects file URLs", { try SubscriptionLinks.directLink(from: "file:///tmp/sub.yaml") })
checkThrows(.invalidLink, "whitespace inside a link is rejected", { try SubscriptionLinks.directLink(from: "https://example.com/a b") })

// MARK: - Request variants and display

let plainLink = try SubscriptionLinks.directLink(from: "https://example.com/api/v1/client/subscribe?token=secret")
let plainVariants = SubscriptionLinks.requestVariants(for: plainLink)
checkEqual(plainVariants.count, 2, "a plain link gets a flag=clash fallback")
checkEqual(plainVariants.first?.absoluteString, plainLink.absoluteString, "original link is tried first")
checkEqual(plainVariants.last?.queryItems().first(where: { $0.0 == "token" })?.1, "secret", "fallback keeps the token")
checkEqual(plainVariants.last?.queryItems().first(where: { $0.0 == "flag" })?.1, "clash", "fallback uses flag=clash")

let flagged = try SubscriptionLinks.directLink(from: "https://example.com/sub?flag=clash&token=secret")
checkEqual(SubscriptionLinks.requestVariants(for: flagged).count, 1, "an explicit flag=clash is not duplicated")
let otherFlag = try SubscriptionLinks.directLink(from: "https://example.com/sub?flag=v2ray&token=secret")
let otherVariants = SubscriptionLinks.requestVariants(for: otherFlag)
checkEqual(otherVariants.count, 2, "a different flag gets a Clash fallback")
checkEqual(otherVariants.last?.queryItems().first(where: { $0.0 == "flag" })?.1, "clash", "the fallback replaces another flag")

let sensitive = try SubscriptionLinks.directLink(
    from: "https://user:password@example.com:8443/api/v1/client/subscribe?token=supersecret#fragment"
)
let safeDisplay = SubscriptionLinks.displayAddress(for: sensitive)
checkEqual(safeDisplay, "https://example.com:8443/api/v1/client/subscribe", "display address only contains scheme/host/path")
check(!safeDisplay.contains("supersecret") && !safeDisplay.contains("password") && !safeDisplay.contains("user:"),
      "display address must not expose credentials")
let ipv6 = try SubscriptionLinks.directLink(from: "https://[2001:db8::1]:8443/sub?token=secret")
checkEqual(SubscriptionLinks.displayAddress(for: ipv6), "https://[2001:db8::1]:8443/sub",
           "display address keeps IPv6 brackets valid and removes the query")

let config = SubscriptionLinks.curlConfig(for: plainLink)
check(config?.hasPrefix("url = \"https://example.com/") == true, "curl config carries the URL through stdin")
check(config?.contains("token=secret") == true, "curl config contains the requested link")

// MARK: - Response validation

let validClash = """
port: 7890
proxies:
  - name: demo
    type: vmess
    server: example.invalid
proxy-groups: []
"""
check(SubscriptionFormat.isClashConfiguration(validClash), "top-level proxies block list is accepted")
check(!SubscriptionFormat.isClashConfiguration("proxies: []\n"), "empty inline proxies is rejected")
check(!SubscriptionFormat.isClashConfiguration("proxies:\n  # nothing here\nrules: []\n"), "empty block proxies is rejected")
check(!SubscriptionFormat.isClashConfiguration("proxy-groups:\n  proxies:\n    - name: nested\n"), "nested proxies is not a top-level list")
check(!SubscriptionFormat.isClashConfiguration("<html><body>login</body></html>"), "HTML is rejected")
check(SubscriptionFormat.isClashConfiguration("\u{FEFF}proxies:\r\n  - name: demo\r\n"), "BOM and CRLF subscriptions are accepted")
check(SubscriptionFormat.isClashConfiguration("rules: []\nproxies:\n    - name: demo\n"), "top-level proxies can appear after other keys")
check(SubscriptionFormat.isClashConfiguration("proxies: [{name: demo, type: ss}]\n"), "non-empty inline proxies is accepted")
check(!SubscriptionFormat.isClashConfiguration("proxies: null\n"), "null proxies is rejected")

let fakeBase64 = Data("vmess://eyJ2IjoiMiJ9\nss://YWVzLTEyOC1nY206cGFzcw==\n".utf8).base64EncodedString()
check(SubscriptionFormat.looksLikeBase64Subscription(fakeBase64), "base64-encoded node URI lists are detected")
check(!SubscriptionFormat.looksLikeBase64Subscription(validClash), "YAML is not mistaken for base64")
check(SubscriptionFormat.invalidResponseReason(for: fakeBase64).contains("Base64"), "base64 response gets a format hint")
check(SubscriptionFormat.invalidResponseReason(for: "<!doctype html><body>login</body>").contains("网页"), "HTML response gets a login/expiry hint")
check(SubscriptionFormat.invalidResponseReason(for: "  ").contains("空"), "empty response is described")
check(SubscriptionFormat.invalidResponseReason(for: "not: [valid").contains("Clash"), "generic invalid content points at Clash format")

// MARK: - Response headers

let headerDump = """
HTTP/1.1 302 Found
Location: https://example.com/sub

HTTP/1.1 200 OK
Subscription-Userinfo: upload=1; download=2; total=3; expire=4
subscription-userinfo: Upload=10; download = 20; total=30; expire=40
profile-title: plain title
"""
checkEqual(SubscriptionHeaders.userInfo(fromHeaderDump: headerDump),
           ["upload": 10, "download": 20, "total": 30, "expire": 40],
           "last userinfo header wins and names are case-insensitive")
checkEqual(SubscriptionHeaders.profileTitle(fromHeaderDump: headerDump), "plain title", "plain profile title is parsed")
checkEqual(SubscriptionHeaders.userInfo(fromHeaderDump: "subscription-userinfo: upload=x; total=12"), ["total": 12],
           "invalid userinfo fields are ignored")
check(SubscriptionHeaders.userInfo(fromHeaderDump: "X-Other: upload=1").isEmpty, "unrelated headers are ignored")
let base64Title = Data("我的机场".utf8).base64EncodedString()
let encodedTitleDump = "profile-title: base64:\(base64Title)\r\n"
checkEqual(SubscriptionHeaders.profileTitle(fromHeaderDump: encodedTitleDump), "我的机场", "base64 profile title is decoded")
checkEqual(SubscriptionHeaders.profileTitle(fromHeaderDump: "profile-title: \"My Airport\"\r\n"), "My Airport", "quoted title is unquoted")
checkEqual(SubscriptionHeaders.profileTitle(fromHeaderDump: "profile-title: base64:not-base64!"), nil,
           "invalid base64 title is ignored")
checkEqual(SubscriptionHeaders.profileTitle(fromHeaderDump: "profile-title: abc\nX-Other: def"), "abc",
           "a header line without a colon is ignored")
checkEqual(SubscriptionHeaders.profileTitle(fromHeaderDump: "profile-title: \r\n"), nil, "empty title is ignored")

// MARK: - Transactional install / rollback

func makeSupportFixture() -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("shunlu-installer-tests-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(
        at: root.appendingPathComponent("providers", isDirectory: true),
        withIntermediateDirectories: true
    )
    return root
}

func write(_ text: String, to url: URL) {
    try! Data(text.utf8).write(to: url)
}

func posixMode(_ url: URL) -> Int {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

func makeInstallPayload(body: String = validClash,
                        headers: String = "Subscription-Userinfo: upload=1; download=2; total=3; expire=4\r\n",
                        effective: String = "https://new.example/api/v1/client/subscribe?token=new-token&flag=clash",
                        usedFallback: Bool = true) -> SubscriptionFetchPayload {
    SubscriptionFetchPayload(
        body: body,
        headerDump: headers,
        effectiveURL: URL(string: effective)!,
        usedFlagClashFallback: usedFallback
    )
}

do {
    let support = makeSupportFixture()
    let provider = support.appendingPathComponent("providers/yiyuan.yaml")
    let subscription = support.appendingPathComponent("subscription.txt")
    let meta = support.appendingPathComponent("meta.json")
    write("proxies: []\n", to: provider)
    write("https://old.example/sub?token=old-token\n", to: subscription)
    write(#"{"name":"Old Plan","upload":9,"download":9,"total":99,"expire":99,"lastUpdated":1,"extra":"keep-me"}"#, to: meta)

    let titledHeaders = "Subscription-Userinfo: upload=10; download=20; total=30; expire=40\r\n"
        + "profile-title: base64:\(Data("我的机场".utf8).base64EncodedString())\r\n"
    var reloads: [String] = []
    let installer = SubscriptionInstaller(supportDir: support) { name in
        reloads.append(name)
        return 3
    }
    let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)
    let summary = try installer.install(payload: makeInstallPayload(headers: titledHeaders),
                                        preserveExistingName: false, now: fixedDate)
    checkEqual(summary.nodeCount, 3, "install returns the node count reported by the reload")
    checkEqual(summary.name, "我的机场", "install uses the decoded provider title")
    checkEqual(summary.effectiveAddress, "https://new.example/api/v1/client/subscribe",
               "summary exposes a token-free address")
    check(summary.usedFlagClashFallback, "summary records that flag=clash fallback was needed")
    checkEqual(reloads, ["yiyuan"], "successful install reloads the primary provider once")
    checkEqual(try String(contentsOf: provider, encoding: .utf8), validClash, "provider is replaced")
    checkEqual(try String(contentsOf: subscription, encoding: .utf8),
               "https://new.example/api/v1/client/subscribe?token=new-token&flag=clash\n",
               "effective subscription URL (including fallback flag) is persisted")
    let savedMeta = try JSONSerialization.jsonObject(with: Data(contentsOf: meta)) as! [String: Any]
    checkEqual(savedMeta["name"] as? String, "我的机场", "metadata name is from the new response")
    checkEqual(savedMeta["upload"] as? Int, 10, "metadata upload is updated")
    checkEqual(savedMeta["download"] as? Int, 20, "metadata download is updated")
    checkEqual(savedMeta["total"] as? Int, 30, "metadata total is updated")
    checkEqual(savedMeta["expire"] as? Int, 40, "metadata expiry is updated")
    checkEqual(savedMeta["lastUpdated"] as? Int, 1_800_000_000, "metadata lastUpdated is set")
    checkEqual(savedMeta["extra"] as? String, "keep-me", "unrelated existing metadata is preserved")
    checkEqual(try String(contentsOf: support.appendingPathComponent("providers/yiyuan.yaml.bak"), encoding: .utf8),
               "proxies: []\n", "previous provider is kept as a private backup")
    checkEqual(posixMode(provider), 0o600, "provider file is private")
    checkEqual(posixMode(subscription), 0o600, "subscription URL file is private")
    checkEqual(posixMode(meta), 0o600, "metadata file is private")
    checkEqual(posixMode(support.appendingPathComponent("providers/yiyuan.yaml.bak")), 0o600, "backup is private")
    checkEqual(posixMode(support), 0o700, "support directory is private")
    checkEqual(posixMode(support.appendingPathComponent("providers")), 0o700, "provider directory is private")
    try? FileManager.default.removeItem(at: support)
} catch {
    failures += 1
    print("FAIL installer success scenario threw: \(error)")
}

do {
    let support = makeSupportFixture()
    let meta = support.appendingPathComponent("meta.json")
    write(#"{"name":"Old Plan","upload":9,"download":9,"total":99,"expire":99,"lastUpdated":1}"#, to: meta)
    let installer = SubscriptionInstaller(supportDir: support) { _ in 2 }
    let summary = try installer.install(payload: makeInstallPayload(headers: ""),
                                        preserveExistingName: true)
    checkEqual(summary.name, "Old Plan", "updates without a profile title keep the old plan name")
    let savedMeta = try JSONSerialization.jsonObject(with: Data(contentsOf: meta)) as! [String: Any]
    check(savedMeta["upload"] == nil && savedMeta["total"] == nil,
          "stale usage metadata is removed when the new response has no userinfo")

    let replacement = try installer.install(payload: makeInstallPayload(
        headers: "profile-title: Replacement",
        effective: "https://replacement.example/sub?token=new"
    ), preserveExistingName: false)
    checkEqual(replacement.name, "Replacement", "a titled replacement gets the new title")
    let replacementSummary = try installer.install(payload: makeInstallPayload(
        headers: "",
        effective: "https://replacement.example/sub?token=new"
    ), preserveExistingName: false)
    checkEqual(replacementSummary.name, "我的订阅", "an untitled replacement does not inherit an old plan name")
    try? FileManager.default.removeItem(at: support)
} catch {
    failures += 1
    print("FAIL installer metadata scenario threw: \(error)")
}

do {
    let support = makeSupportFixture()
    let provider = support.appendingPathComponent("providers/yiyuan.yaml")
    let subscription = support.appendingPathComponent("subscription.txt")
    let meta = support.appendingPathComponent("meta.json")
    let oldProvider = "proxies:\n  - name: old-good\n    type: ss\n"
    let oldSubscription = "https://old.example/sub?token=old-token\n"
    let oldMeta = #"{"name":"Old Plan","upload":7,"lastUpdated":2}"#
    write(oldProvider, to: provider)
    write(oldSubscription, to: subscription)
    write(oldMeta, to: meta)

    var attempts = 0
    let failing = SubscriptionInstaller(supportDir: support) { _ in
        attempts += 1
        throw NSError(domain: "fake-mihomo", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "reload rejected"])
    }
    do {
        _ = try failing.install(payload: makeInstallPayload(), preserveExistingName: true)
        failures += 1
        print("FAIL install unexpectedly succeeded when reload failed")
    } catch let error as SubscriptionInstallError {
        checkEqual(error, .providerReload("reload rejected"), "reload failure is reported as a rollback error")
    } catch {
        failures += 1
        print("FAIL unexpected reload error: \(error)")
    }
    checkEqual(attempts, 2, "failed install reloads once to roll back")
    checkEqual(try String(contentsOf: provider, encoding: .utf8), oldProvider, "reload failure restores old provider")
    checkEqual(try String(contentsOf: subscription, encoding: .utf8), oldSubscription, "reload failure restores old URL")
    checkEqual(try String(contentsOf: meta, encoding: .utf8), oldMeta, "reload failure restores old metadata")
    try? FileManager.default.removeItem(at: support)
} catch {
    failures += 1
    print("FAIL installer rollback scenario threw: \(error)")
}

do {
    let support = makeSupportFixture()
    let provider = support.appendingPathComponent("providers/yiyuan.yaml")
    let subscription = support.appendingPathComponent("subscription.txt")
    let oldProvider = "proxies:\n  - name: old-good\n    type: ss\n"
    write(oldProvider, to: provider)
    write("https://old.example/sub?token=old-token\n", to: subscription)

    var attempts = 0
    let emptyReload = SubscriptionInstaller(supportDir: support) { _ in
        attempts += 1
        return 0
    }
    do {
        _ = try emptyReload.install(payload: makeInstallPayload(), preserveExistingName: true)
        failures += 1
        print("FAIL install accepted a zero-node provider")
    } catch let error as SubscriptionInstallError {
        checkEqual(error, .emptyProvider, "zero nodes produces the dedicated error")
    } catch {
        failures += 1
        print("FAIL unexpected zero-node error: \(error)")
    }
    checkEqual(attempts, 2, "zero-node result triggers rollback reload")
    checkEqual(try String(contentsOf: provider, encoding: .utf8), oldProvider, "zero-node provider is rolled back")
    checkEqual(try String(contentsOf: subscription, encoding: .utf8),
               "https://old.example/sub?token=old-token\n", "zero-node result restores old URL")
    try? FileManager.default.removeItem(at: support)
} catch {
    failures += 1
    print("FAIL installer zero-node scenario threw: \(error)")
}

do {
    let support = makeSupportFixture()
    let provider = support.appendingPathComponent("providers/yiyuan.yaml")
    write("proxies: []\n", to: provider)
    var reloadCalled = false
    let invalid = SubscriptionInstaller(supportDir: support) { _ in
        reloadCalled = true
        return 1
    }
    do {
        _ = try invalid.install(payload: makeInstallPayload(body: "proxies: []\n"), preserveExistingName: true)
        failures += 1
        print("FAIL invalid body was installed")
    } catch let error as SubscriptionInstallError {
        checkEqual(error, .invalidFormat, "empty proxies is rejected before any writes")
    } catch {
        failures += 1
        print("FAIL unexpected invalid-format error: \(error)")
    }
    check(!reloadCalled, "invalid format never calls the provider reload")
    checkEqual(try String(contentsOf: provider, encoding: .utf8), "proxies: []\n", "invalid format leaves provider untouched")
    try? FileManager.default.removeItem(at: support)
} catch {
    failures += 1
    print("FAIL installer invalid-format scenario threw: \(error)")
}

// MARK: - Result

if failures == 0 {
    print("PASS: \(checks) checks")
    exit(0)
} else {
    print("FAILED: \(failures) of \(checks) checks")
    exit(1)
}

private extension URL {
    func queryItems() -> [(String, String?)] {
        (URLComponents(url: self, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value) }
    }

    func queryDictionary() -> [String: String] {
        Dictionary(uniqueKeysWithValues: queryItems().map { ($0.0, $0.1 ?? "") })
    }
}
