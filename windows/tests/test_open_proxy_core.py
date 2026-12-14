from __future__ import annotations

import base64
import json
import os
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import open_proxy_core as core


VALID_YAML = """port: 7890
proxies:
  - name: Lab Demo 1
    type: ss
    server: 127.0.0.1
    port: 18388
    cipher: aes-128-gcm
    password: lab-password
  - name: Lab Demo 2
    type: ss
    server: 127.0.0.1
    port: 18389
    cipher: aes-128-gcm
    password: lab-password
proxy-groups: []
"""
BASE64_BODY = base64.b64encode(
    ("vmess://eyJ2IjoiMiJ9\n" * 4).encode()
).decode()


class _FixtureHandler(BaseHTTPRequestHandler):
    requests: list[tuple[str, str | None]] = []

    def do_GET(self) -> None:  # noqa: N802 - BaseHTTPRequestHandler API
        parsed = urlsplit(self.path)
        query = parse_qs(parsed.query)
        token = query.get("token", [""])[0]
        flag = query.get("flag", [""])[0]
        type(self).requests.append((self.path, self.headers.get("User-Agent")))
        if token == "good":
            if flag == "clash":
                body = VALID_YAML.encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/yaml; charset=utf-8")
                self.send_header(
                    "Subscription-Userinfo",
                    "upload=10; download=20; total=30; expire=1893456000",
                )
                self.send_header(
                    "profile-title",
                    "base64:" + base64.b64encode("测试订阅".encode()).decode(),
                )
            else:
                body = BASE64_BODY.encode()
                self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if token == "html":
            body = b"<!doctype html><html><body>Please login</body></html>"
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if token == "empty":
            body = b"proxies: []\n"
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if token == "bad":
            self.send_response(403)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(404)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, fmt: str, *args: object) -> None:
        pass


class TestLinks(unittest.TestCase):
    def test_direct_link_extracts_from_prose(self) -> None:
        value = core.parse_subscription_link(
            "  复制这个链接 https://sub.example.com/sub?token=abc，然后粘贴  "
        )
        self.assertEqual(value, "https://sub.example.com/sub?token=abc")

    def test_direct_link_defaults_to_https_and_trims_punctuation(self) -> None:
        self.assertEqual(
            core.parse_subscription_link("sub.example.com/sub?token=abc."),
            "https://sub.example.com/sub?token=abc",
        )

    def test_direct_link_rejects_bad_input(self) -> None:
        with self.assertRaisesRegex(core.SubscriptionError, "先粘贴"):
            core.parse_subscription_link("  ")
        with self.assertRaisesRegex(core.SubscriptionError, "只支持"):
            core.parse_subscription_link("file:///tmp/sub.yaml")
        with self.assertRaisesRegex(core.SubscriptionError, "有效"):
            core.parse_subscription_link("https://example.com/a b")

    def test_site_and_token_builds_v2board_link(self) -> None:
        self.assertEqual(
            core.build_subscription_link("https://sub.example.com:8443", " tok123 "),
            "https://sub.example.com:8443/api/v1/client/subscribe?token=tok123",
        )
        self.assertEqual(
            core.build_subscription_link("sub.example.com/", "abc"),
            "https://sub.example.com/api/v1/client/subscribe?token=abc",
        )
        self.assertEqual(
            core.build_subscription_link("http://127.0.0.1:5000/panel/", "abc"),
            "http://127.0.0.1:5000/panel/api/v1/client/subscribe?token=abc",
        )

    def test_site_field_accepts_complete_links_and_token_override(self) -> None:
        complete = "https://example.com/custom/sub?token=abc"
        self.assertEqual(core.build_subscription_link(complete, ""), complete)
        updated = core.build_subscription_link(
            "https://example.com/api/v1/client/subscribe?token=old&flag=clash", "new"
        )
        self.assertEqual(
            parse_qs(urlsplit(updated).query),
            {"token": ["new"], "flag": ["clash"]},
        )

    def test_build_link_encodes_token(self) -> None:
        link = core.build_subscription_link("example.com", "abc&x=1")
        self.assertEqual(parse_qs(urlsplit(link).query)["token"], ["abc&x=1"])

    def test_build_link_errors(self) -> None:
        with self.assertRaisesRegex(core.SubscriptionError, "Token"):
            core.build_subscription_link("example.com", " ")
        with self.assertRaisesRegex(core.SubscriptionError, "无效"):
            core.build_subscription_link(" ", "abc")
        with self.assertRaisesRegex(core.SubscriptionError, "只支持"):
            core.build_subscription_link("ftp://example.com", "abc")
        with self.assertRaisesRegex(core.SubscriptionError, "控制字符"):
            core.build_subscription_link("example.com", "abc\ndef")

    def test_request_variants(self) -> None:
        link = "https://example.com/sub?token=secret"
        variants = core.request_variants(link)
        self.assertEqual(len(variants), 2)
        self.assertEqual(variants[0], link)
        self.assertEqual(parse_qs(urlsplit(variants[1]).query)["flag"], ["clash"])
        self.assertEqual(parse_qs(urlsplit(variants[1]).query)["token"], ["secret"])
        explicit = "https://example.com/sub?token=secret&flag=clash"
        self.assertEqual(core.request_variants(explicit), [explicit])
        other = core.request_variants("https://example.com/sub?token=secret&flag=v2ray")
        self.assertEqual(len(other), 2)
        self.assertEqual(parse_qs(urlsplit(other[1]).query)["flag"], ["clash"])

    def test_masked_address_has_no_credentials(self) -> None:
        link = (
            "https://user:password@example.com:8443/api/v1/client/subscribe"
            "?token=supersecret#frag"
        )
        address = core.masked_address(link)
        self.assertEqual(address, "https://example.com:8443/api/v1/client/subscribe")
        for secret in ("supersecret", "password", "user:"):
            self.assertNotIn(secret, address)
        self.assertEqual(
            core.masked_address("https://[2001:db8::1]:8443/sub?token=secret"),
            "https://[2001:db8::1]:8443/sub",
        )


class TestResponseParsing(unittest.TestCase):
    def test_clash_configuration_detection(self) -> None:
        self.assertTrue(core.is_clash_configuration(VALID_YAML))
        self.assertFalse(core.is_clash_configuration("proxies: []\n"))
        self.assertFalse(core.is_clash_configuration("proxies:\n  # none\nrules: []\n"))
        self.assertFalse(core.is_clash_configuration("proxy-groups:\n  proxies:\n    - x\n"))
        self.assertFalse(core.is_clash_configuration("<html><body>x</body></html>"))
        self.assertTrue(core.is_clash_configuration("\ufeffproxies:\r\n  - name: demo\r\n"))
        self.assertTrue(core.is_clash_configuration("rules: []\nproxies:\n  - name: demo\n"))
        self.assertTrue(core.is_clash_configuration("proxies: [{name: demo}]\n"))
        self.assertFalse(core.is_clash_configuration("proxies: null\n"))

    def test_base64_and_html_detection(self) -> None:
        self.assertTrue(core.looks_like_base64_subscription(BASE64_BODY))
        self.assertFalse(core.looks_like_base64_subscription(VALID_YAML))
        self.assertIn("Base64", core.invalid_response_reason(BASE64_BODY))
        self.assertIn("网页", core.invalid_response_reason("<!doctype html><body>login"))
        self.assertIn("空", core.invalid_response_reason("  "))
        self.assertIn("Clash", core.invalid_response_reason("not: [valid"))

    def test_userinfo_and_title_parsing(self) -> None:
        self.assertEqual(
            core.parse_userinfo("Upload=10; download = 20; total=30; expire=40"),
            {"upload": 10, "download": 20, "total": 30, "expire": 40},
        )
        self.assertEqual(core.parse_userinfo("upload=x; total=12"), {"total": 12})
        self.assertEqual(core.parse_userinfo("other=1"), {})
        encoded = "base64:" + base64.b64encode("我的机场".encode()).decode()
        self.assertEqual(core.decode_profile_title(encoded), "我的机场")
        self.assertEqual(core.decode_profile_title('"My Airport"'), "My Airport")
        self.assertIsNone(core.decode_profile_title(" \r\n"))
        self.assertIsNone(core.decode_profile_title("base64:not-base64!"))

    def test_plan_summary(self) -> None:
        summary = core.format_plan_summary(
            {
                "name": "测试订阅",
                "upload": 1_073_741_824,
                "download": 2_147_483_648,
                "total": 10_737_418_240,
                "expire": 1_893_456_000,
            }
        )
        self.assertIn("测试订阅", summary)
        self.assertIn("3.0 GB", summary)
        self.assertIn("10.0 GB", summary)
        self.assertIn("到期", summary)


class TestFetch(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.server = HTTPServer(("127.0.0.1", 0), _FixtureHandler)
        cls.port = cls.server.server_address[1]
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls) -> None:
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=3)

    def setUp(self) -> None:
        _FixtureHandler.requests.clear()

    def _link(self, token: str) -> str:
        return f"http://127.0.0.1:{self.port}/api/v1/client/subscribe?token={token}"

    def test_fetch_retries_with_flag_clash_and_parses_headers(self) -> None:
        result = core.fetch_subscription(self._link("good"), timeout=5)
        self.assertTrue(result.used_flag_fallback)
        self.assertIn("flag=clash", result.effective_url)
        self.assertIn("proxies:", result.body)
        self.assertEqual(result.userinfo, {
            "upload": 10, "download": 20, "total": 30, "expire": 1893456000,
        })
        self.assertEqual(result.profile_title, "测试订阅")
        self.assertEqual(len(_FixtureHandler.requests), 2)
        first, second = _FixtureHandler.requests
        self.assertNotIn("flag=", first[0])
        self.assertIn("flag=clash", second[0])
        self.assertEqual(first[1], "clash.meta")

    def test_explicit_flag_does_not_query_twice(self) -> None:
        result = core.fetch_subscription(self._link("good") + "&flag=clash", timeout=5)
        self.assertFalse(result.used_flag_fallback)
        self.assertEqual(len(_FixtureHandler.requests), 1)

    def test_invalid_token_has_actionable_error(self) -> None:
        with self.assertRaisesRegex(core.SubscriptionError, "HTTP 403"):
            core.fetch_subscription(self._link("bad"), timeout=5)
        self.assertEqual(len(_FixtureHandler.requests), 1)

    def test_html_and_empty_proxies_are_rejected(self) -> None:
        with self.assertRaisesRegex(core.SubscriptionError, "网页"):
            core.fetch_subscription(self._link("html"), timeout=5)
        with self.assertRaisesRegex(core.SubscriptionError, "Clash"):
            core.fetch_subscription(self._link("empty"), timeout=5)


class TestInstaller(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="open-proxy-tests-")
        self.support = Path(self.temp.name)
        (self.support / "providers").mkdir()
        self.provider = self.support / "providers" / "yiyuan.yaml"
        self.subscription = self.support / "subscription.txt"
        self.meta = self.support / "meta.json"
        self.provider.write_text("proxies: []\n", encoding="utf-8")
        self.subscription.write_text("https://old.example/sub?token=old\n", encoding="utf-8")
        self.meta.write_text(
            json.dumps({"name": "Old Plan", "upload": 9, "total": 99, "extra": "keep"}),
            encoding="utf-8",
        )

    def tearDown(self) -> None:
        self.temp.cleanup()

    def _payload(
        self,
        body: str = VALID_YAML,
        userinfo: dict[str, int] | None = None,
        title: str | None = "新订阅",
        effective: str = "https://new.example/sub?token=new&flag=clash",
    ) -> core.FetchResult:
        return core.FetchResult(
            body=body,
            userinfo=userinfo if userinfo is not None else {
                "upload": 1, "download": 2, "total": 3, "expire": 4,
            },
            profile_title=title,
            effective_url=effective,
            used_flag_fallback=True,
        )

    def test_install_success_and_permissions(self) -> None:
        reloads: list[str] = []
        store = core.SubscriptionStore(self.support, lambda name: reloads.append(name) or 3)
        summary = store.install(self._payload(), preserve_existing_name=False, now=1_800_000_000)
        self.assertEqual(summary.node_count, 3)
        self.assertEqual(summary.name, "新订阅")
        self.assertEqual(
            summary.effective_address, "https://new.example/sub"
        )
        self.assertTrue(summary.used_flag_fallback)
        self.assertEqual(reloads, ["yiyuan"])
        self.assertEqual(self.provider.read_text(encoding="utf-8"), VALID_YAML)
        self.assertEqual(
            self.subscription.read_text(encoding="utf-8"),
            "https://new.example/sub?token=new&flag=clash\n",
        )
        meta = json.loads(self.meta.read_text(encoding="utf-8"))
        self.assertEqual(meta["name"], "新订阅")
        self.assertEqual(meta["upload"], 1)
        self.assertEqual(meta["lastUpdated"], 1_800_000_000)
        self.assertEqual(meta["extra"], "keep")
        self.assertEqual(
            (self.support / "providers" / "yiyuan.yaml.bak").read_text(encoding="utf-8"),
            "proxies: []\n",
        )
        if os.name != "nt":
            self.assertEqual(self.provider.stat().st_mode & 0o777, 0o600)
            self.assertEqual(self.subscription.stat().st_mode & 0o777, 0o600)

    def test_update_without_title_keeps_name_and_clears_stale_usage(self) -> None:
        store = core.SubscriptionStore(self.support, lambda name: 2)
        summary = store.install(
            self._payload(userinfo={}, title=None),
            preserve_existing_name=True,
        )
        self.assertEqual(summary.name, "Old Plan")
        meta = json.loads(self.meta.read_text(encoding="utf-8"))
        self.assertNotIn("upload", meta)
        self.assertNotIn("total", meta)
        replacement = store.install(
            self._payload(userinfo={}, title=None),
            preserve_existing_name=False,
        )
        self.assertEqual(replacement.name, "我的订阅")

    def test_reload_failure_rolls_back_all_files(self) -> None:
        old = {
            "provider": self.provider.read_bytes(),
            "subscription": self.subscription.read_bytes(),
            "meta": self.meta.read_bytes(),
        }
        attempts = []

        def reload(name: str) -> int:
            attempts.append(name)
            if len(attempts) == 1:
                raise RuntimeError("reload rejected")
            return 0

        store = core.SubscriptionStore(self.support, reload)
        with self.assertRaisesRegex(core.SubscriptionError, "已恢复原配置"):
            store.install(self._payload(), preserve_existing_name=True)
        self.assertEqual(len(attempts), 2)
        self.assertEqual(self.provider.read_bytes(), old["provider"])
        self.assertEqual(self.subscription.read_bytes(), old["subscription"])
        self.assertEqual(self.meta.read_bytes(), old["meta"])

    def test_zero_nodes_rolls_back(self) -> None:
        old_provider = self.provider.read_bytes()
        old_subscription = self.subscription.read_bytes()
        attempts = []
        store = core.SubscriptionStore(
            self.support, lambda name: attempts.append(name) or 0
        )
        with self.assertRaisesRegex(core.SubscriptionError, "节点数为 0"):
            store.install(self._payload(), preserve_existing_name=True)
        self.assertEqual(len(attempts), 2)
        self.assertEqual(self.provider.read_bytes(), old_provider)
        self.assertEqual(self.subscription.read_bytes(), old_subscription)

    def test_invalid_body_never_reloads_or_writes(self) -> None:
        old_provider = self.provider.read_bytes()
        old_subscription = self.subscription.read_bytes()
        calls = []
        store = core.SubscriptionStore(self.support, lambda name: calls.append(name) or 1)
        with self.assertRaisesRegex(core.SubscriptionError, "已取消导入"):
            store.install(self._payload(body="proxies: []\n"), preserve_existing_name=True)
        self.assertEqual(calls, [])
        self.assertEqual(self.provider.read_bytes(), old_provider)
        self.assertEqual(self.subscription.read_bytes(), old_subscription)

    def test_stored_link_and_meta_helpers(self) -> None:
        self.assertEqual(
            core.stored_subscription_link(self.support),
            "https://old.example/sub?token=old",
        )
        self.assertEqual(core.read_meta(self.support)["name"], "Old Plan")
        self.subscription.write_text("", encoding="utf-8")
        self.assertIsNone(core.stored_subscription_link(self.support))

    def test_bootstrap_creates_empty_placeholders(self) -> None:
        with tempfile.TemporaryDirectory(prefix="open-proxy-res-") as temp:
            root = Path(temp)
            resources = root / "resources"
            resources.mkdir()
            for name in ("config.yaml", "geosite.dat", "geoip.dat", "Country.mmdb"):
                (resources / name).write_bytes(b"fixture")
            support = root / "support"
            engine = core.EngineManager(support, resource_root=root)
            engine.bootstrap()
            self.assertTrue((support / "config.yaml").is_file())
            self.assertEqual(
                (support / "providers" / "yiyuan.yaml").read_text(encoding="utf-8"),
                "proxies: []\n",
            )
            self.assertEqual((support / "subscription.txt").read_text(encoding="utf-8"), "")
            self.assertEqual((support / "meta.json").read_text(encoding="utf-8"), "{}\n")


@unittest.skipUnless(os.name == "nt", "Windows registry test")
class TestZWindowsSystemProxy(unittest.TestCase):
    def test_enable_disable_restores_previous_settings(self) -> None:
        with tempfile.TemporaryDirectory(prefix="open-proxy-proxy-test-") as temp:
            proxy = core.WindowsSystemProxy(Path(temp) / "proxy-backup.json")
            original = proxy._read()
            try:
                proxy.enable()
                self.assertTrue(proxy.enabled())
                self.assertTrue(proxy.snapshot_path.is_file())
                snapshot_after_first = proxy.snapshot_path.read_bytes()
                proxy.enable()
                self.assertEqual(proxy.snapshot_path.read_bytes(), snapshot_after_first)
                proxy.disable()
                self.assertEqual(proxy._read(), original)
                self.assertFalse(proxy.snapshot_path.exists())
            finally:
                proxy._write(original)
                proxy._notify()
                try:
                    proxy.snapshot_path.unlink(missing_ok=True)
                except OSError:
                    pass


if __name__ == "__main__":
    unittest.main()
