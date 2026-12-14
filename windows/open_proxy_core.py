"""Core logic for the Windows build of open-proxy.

Only the standard library is used here so the subscription/transaction logic can
be unit tested on every platform. The Windows UI and tray live in
open_proxy.pyw.
"""

from __future__ import annotations

import base64
import json
import os
import re
import shutil
import socket
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Iterable

APP_TITLE = "顺路"
CONTROLLER_HOST = "127.0.0.1"
CONTROLLER_PORT = 19097
CONTROLLER_SECRET = "shunlu-local-7d0c9a2e"
PROXY_PORT = 7890
MAX_RESPONSE_BYTES = 8 * 1024 * 1024

_HTTP_SPAN = re.compile(
    r"""https?://[^\s<>"'，。；：！？、）】》」』“”‘’]+""",
    re.IGNORECASE,
)
_TRAILING_PUNCTUATION = ".,;:!?，。；：！？）】》」』)]"
_USAGE_KEYS = ("upload", "download", "total", "expire")


class SubscriptionError(Exception):
    """A user-facing error; messages must never include the full link."""


@dataclass(frozen=True)
class FetchResult:
    body: str
    userinfo: dict[str, int]
    profile_title: str | None
    effective_url: str
    used_flag_fallback: bool


@dataclass(frozen=True)
class ImportSummary:
    node_count: int
    name: str
    effective_address: str
    used_flag_fallback: bool


def _has_control(value: str) -> bool:
    return any(ord(char) < 32 or ord(char) == 127 for char in value)


def _extract_http_span(text: str) -> str | None:
    for match in _HTTP_SPAN.finditer(text):
        value = match.group(0)
        while value and value[-1] in _TRAILING_PUNCTUATION:
            value = value[:-1]
        if value:
            return value
    return None


def _candidate_span(text: str) -> str:
    stripped = text.strip()
    lower = stripped.lower()
    if lower.startswith("http://") or lower.startswith("https://"):
        value = stripped
    else:
        value = _extract_http_span(stripped) or stripped
    while value and value[-1] in _TRAILING_PUNCTUATION:
        value = value[:-1]
    return value


def parse_subscription_link(raw: str) -> str:
    """Validate a pasted subscription link and return its normalized form."""
    text = raw.strip()
    if not text:
        raise SubscriptionError("请先粘贴订阅链接，或填写站点地址和 Token。")
    candidate = _candidate_span(text)
    if "://" not in candidate:
        candidate = "https://" + candidate
    if any(char.isspace() for char in candidate) or _has_control(candidate):
        raise SubscriptionError("这不是有效的订阅链接，请检查地址是否完整。")
    try:
        parts = urllib.parse.urlsplit(candidate)
        _ = parts.hostname
        _ = parts.port
    except ValueError as exc:
        raise SubscriptionError("这不是有效的订阅链接，请检查地址是否完整。") from exc
    scheme = parts.scheme.lower()
    if scheme not in ("http", "https"):
        raise SubscriptionError("订阅链接只支持 http 或 https 地址。")
    if not parts.hostname:
        raise SubscriptionError("订阅链接缺少站点域名。")
    return urllib.parse.urlunsplit((scheme, parts.netloc, parts.path, parts.query, parts.fragment))


def build_subscription_link(server: str, token: str) -> str:
    """Build a common V2Board URL, or accept a complete link pasted in the site field."""
    server = server.strip()
    token = token.strip()
    if not server:
        raise SubscriptionError("站点地址无效，请填写类似 https://example.com:5000 的地址。")
    candidate = _candidate_span(server)
    if "://" not in candidate:
        candidate = "https://" + candidate
    if any(char.isspace() for char in candidate) or _has_control(candidate):
        raise SubscriptionError("站点地址无效，请填写类似 https://example.com:5000 的地址。")
    try:
        parts = urllib.parse.urlsplit(candidate)
        _ = parts.hostname
        _ = parts.port
    except ValueError as exc:
        raise SubscriptionError("站点地址无效，请填写类似 https://example.com:5000 的地址。") from exc
    if parts.scheme.lower() not in ("http", "https"):
        raise SubscriptionError("订阅链接只支持 http 或 https 地址。")
    if not parts.hostname:
        raise SubscriptionError("站点地址无效，请填写类似 https://example.com:5000 的地址。")
    if _has_control(token):
        raise SubscriptionError("订阅 Token 里有换行或控制字符，请重新从面板复制。")

    query = urllib.parse.parse_qsl(parts.query, keep_blank_values=True)
    has_token = any(name.lower() == "token" for name, _ in query)
    if parts.path not in ("", "/") and has_token:
        if not token:
            existing = next(
                (value for name, value in query if name.lower() == "token"), ""
            ).strip()
            if not existing:
                raise SubscriptionError(
                    "请填写订阅 Token。它通常在机场面板的「一键订阅」或「复制订阅地址」里，不是登录密码。"
                )
            return urllib.parse.urlunsplit(
                (parts.scheme, parts.netloc, parts.path, parts.query, parts.fragment)
            )
        adjusted = [
            (name, token if name.lower() == "token" else value) for name, value in query
        ]
        return urllib.parse.urlunsplit(
            (
                parts.scheme,
                parts.netloc,
                parts.path,
                urllib.parse.urlencode(adjusted),
                parts.fragment,
            )
        )
    if not token:
        raise SubscriptionError(
            "请填写订阅 Token。它通常在机场面板的「一键订阅」或「复制订阅地址」里，不是登录密码。"
        )
    base_path = parts.path.strip("/")
    if base_path.endswith("api/v1/client/subscribe"):
        path = "/" + base_path
    elif not base_path:
        path = "/api/v1/client/subscribe"
    else:
        path = "/" + base_path + "/api/v1/client/subscribe"
    return urllib.parse.urlunsplit(
        (parts.scheme, parts.netloc, path, urllib.parse.urlencode({"token": token}), "")
    )


def request_variants(link: str) -> list[str]:
    """Try the link as-is first, then a URL with ``flag=clash`` as a fallback."""
    parts = urllib.parse.urlsplit(link)
    query = urllib.parse.parse_qsl(parts.query, keep_blank_values=True)
    if any(name.lower() == "flag" and value.lower() == "clash" for name, value in query):
        return [link]
    adjusted = [(name, value) for name, value in query if name.lower() != "flag"]
    adjusted.append(("flag", "clash"))
    fallback = urllib.parse.urlunsplit(
        (
            parts.scheme,
            parts.netloc,
            parts.path,
            urllib.parse.urlencode(adjusted),
            parts.fragment,
        )
    )
    return [link, fallback] if fallback != link else [link]


def masked_address(link: str) -> str:
    """Return scheme/host/path with userinfo and the query (token) removed."""
    try:
        parts = urllib.parse.urlsplit(link)
        host = parts.hostname
        if not host:
            return "已配置的订阅"
        if ":" in host and not host.startswith("["):
            host = f"[{host}]"
        try:
            port = parts.port
        except ValueError:
            port = None
        netloc = host + (f":{port}" if port else "")
        return urllib.parse.urlunsplit((parts.scheme or "https", netloc, parts.path, "", ""))
    except ValueError:
        return "已配置的订阅"


# ---------------------------------------------------------------------------
# Response validation and headers


def is_clash_configuration(raw: str) -> bool:
    """Conservatively detect a top-level non-empty YAML ``proxies`` list."""
    text = raw[1:] if raw.startswith("\ufeff") else raw
    lines = text.splitlines()
    for index, line in enumerate(lines):
        if not line or line[0] in (" ", "\t") or ":" not in line:
            continue
        key, _, rest = line.partition(":")
        key = key.strip().strip("\"'")
        if key != "proxies":
            continue
        value = rest.split("#", 1)[0]
        compact = "".join(value.split())
        if compact:
            return compact not in ("[]", "{}", "null", "~")
        for next_line in lines[index + 1 :]:
            stripped = next_line.strip()
            if not stripped or stripped.startswith("#"):
                continue
            if next_line[0] not in (" ", "\t"):
                return False
            return stripped.startswith("-")
        return False
    return False


def looks_like_base64_subscription(raw: str) -> bool:
    compact = "".join(raw.split())
    if len(compact) < 40:
        return False
    value = compact.translate(str.maketrans("-_", "+/"))
    value += "=" * (-len(value) % 4)
    try:
        decoded = base64.b64decode(value, validate=False).decode("utf-8", errors="ignore")
    except Exception:
        return False
    return "://" in decoded


def looks_like_html(raw: str) -> bool:
    lower = raw.lower()
    return "<html" in lower or "<!doctype html" in lower or "<body" in lower


def invalid_response_reason(raw: str) -> str:
    trimmed = raw.strip()
    if not trimmed:
        return "订阅站点返回了空内容，请稍后重试。"
    if looks_like_base64_subscription(trimmed):
        return "返回的是 Base64 通用订阅，不是 Clash 配置。请在机场面板选择 Clash / Mihomo 格式后重试，或粘贴 Clash 订阅链接。"
    if looks_like_html(trimmed):
        return "返回的是网页而不是订阅配置。链接可能已失效或需要登录；请从面板重新复制 Clash 订阅地址。"
    return "返回内容不是 Clash 配置（需要包含非空的 proxies 列表）。请确认选择的是 Clash / Mihomo 订阅格式。"


def parse_userinfo(value: str | None) -> dict[str, int]:
    result: dict[str, int] = {}
    if not value:
        return result
    for pair in value.split(";"):
        if "=" not in pair:
            continue
        key, number = pair.split("=", 1)
        key = key.strip().lower()
        if key not in _USAGE_KEYS:
            continue
        try:
            result[key] = int(number.strip())
        except ValueError:
            continue
    return result


def decode_profile_title(value: str | None) -> str | None:
    if not value:
        return None
    value = value.strip()
    if len(value) >= 2 and value[0] == '"' and value[-1] == '"':
        value = value[1:-1]
    if value.lower().startswith("base64:"):
        try:
            decoded = base64.b64decode(value[7:].strip()).decode("utf-8")
        except Exception:
            return None
        value = decoded
    cleaned = "".join(
        " " if ord(char) < 32 or ord(char) == 127 else char for char in value
    ).strip()
    return cleaned[:80] or None


# ---------------------------------------------------------------------------
# Fetching


@dataclass
class _FetchFailure(Exception):
    message: str
    kind: str  # invalid | http | network
    status: int | None = None


class _SafeRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):  # type: ignore[override]
        scheme = urllib.parse.urlsplit(newurl).scheme.lower()
        if scheme not in ("http", "https"):
            raise SubscriptionError("订阅站点尝试跳转到不支持的协议，已停止下载。")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _http_message(code: int) -> str:
    if code in (401, 403):
        return (
            f"订阅链接无效、已过期，或 Token 不正确（HTTP {code}）。"
            "请回机场面板重新复制订阅地址。"
        )
    if code == 404:
        return "订阅地址不存在（HTTP 404）。请确认站点地址和 Token，或直接粘贴面板的完整订阅链接。"
    if code == 429:
        return "订阅请求太频繁（HTTP 429），请稍后再试。"
    if 500 <= code <= 599:
        return f"订阅站点暂时出错（HTTP {code}），请稍后重试。"
    return f"订阅站点返回 HTTP {code}，请检查订阅链接后重试。"


def _network_message(reason: object) -> str:
    if isinstance(reason, ssl.SSLError):
        return "订阅站点的 TLS 证书校验失败，请确认使用正确的域名和 HTTPS。"
    if isinstance(reason, socket.gaierror):
        return "找不到订阅站点，请检查域名拼写和网络。"
    if isinstance(reason, (TimeoutError, socket.timeout)):
        return "连接订阅站点超时，请检查网络后重试。"
    if isinstance(reason, ConnectionRefusedError):
        return "无法连接到订阅站点，请检查地址、端口和网络。"
    return "无法连接到订阅站点，请检查地址、端口和网络。"


def _fetch_once(link: str, timeout: float, used_flag_fallback: bool) -> FetchResult:
    if urllib.parse.urlsplit(link).hostname in ("127.0.0.1", "localhost", "::1"):
        opener = urllib.request.build_opener(
            urllib.request.ProxyHandler({}), _SafeRedirectHandler()
        )
    else:
        opener = urllib.request.build_opener(_SafeRedirectHandler())
    request = urllib.request.Request(
        link,
        headers={
            "User-Agent": "clash.meta",
            "Accept": "*/*",
            "Accept-Encoding": "identity",
        },
    )
    try:
        with opener.open(request, timeout=timeout) as response:
            data = response.read(MAX_RESPONSE_BYTES + 1)
            if len(data) > MAX_RESPONSE_BYTES:
                raise _FetchFailure("订阅文件超过 8 MB，已停止导入。", "invalid")
            text = data.decode("utf-8", errors="replace")
            if not is_clash_configuration(text):
                raise _FetchFailure(invalid_response_reason(text), "invalid")
            userinfo: dict[str, int] = {}
            for value in response.headers.get_all("Subscription-Userinfo") or []:
                userinfo.update(parse_userinfo(value))
            title = None
            for value in response.headers.get_all("Profile-Title") or []:
                parsed = decode_profile_title(value)
                if parsed:
                    title = parsed
            return FetchResult(
                body=text,
                userinfo=userinfo,
                profile_title=title,
                effective_url=link,
                used_flag_fallback=used_flag_fallback,
            )
    except _FetchFailure:
        raise
    except urllib.error.HTTPError as exc:
        code = exc.code
        exc.close()
        raise _FetchFailure(_http_message(code), "http", code) from exc
    except SubscriptionError as exc:
        raise _FetchFailure(str(exc), "invalid") from exc
    except urllib.error.URLError as exc:
        raise _FetchFailure(_network_message(exc.reason), "network") from exc
    except (TimeoutError, socket.timeout) as exc:
        raise _FetchFailure(_network_message(exc), "network") from exc
    except OSError as exc:
        raise _FetchFailure(_network_message(exc), "network") from exc
    except Exception as exc:  # keep unexpected parser errors away from the UI
        raise _FetchFailure("下载订阅失败，请检查网络和订阅链接。", "network") from exc


def fetch_subscription(link: str, timeout: float = 30.0) -> FetchResult:
    failures: list[_FetchFailure] = []
    for index, variant in enumerate(request_variants(link)):
        try:
            return _fetch_once(variant, timeout, index > 0)
        except _FetchFailure as failure:
            failures.append(failure)
            if failure.kind == "network":
                break
            if failure.status in (401, 403, 404, 429):
                break
    for kind in ("invalid", "http", "network"):
        for failure in failures:
            if failure.kind == kind:
                raise SubscriptionError(failure.message)
    raise SubscriptionError("没有拿到订阅内容，请检查链接后重试。")


# ---------------------------------------------------------------------------
# Transactional install


def _write_private(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_name(f".{path.name}.{uuid.uuid4().hex}.tmp")
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
    descriptor = os.open(temp, flags, 0o600)
    try:
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        if os.name != "nt":
            os.chmod(temp, 0o600)
        os.replace(temp, path)
    finally:
        try:
            temp.unlink(missing_ok=True)
        except OSError:
            pass


class SubscriptionStore:
    """Write a validated subscription and roll back all three files on error."""

    def __init__(self, support_dir: Path, reload_provider: Callable[[str], int]):
        self.support_dir = Path(support_dir)
        self.reload_provider = reload_provider
        self.provider_dir = self.support_dir / "providers"
        self.provider_path = self.provider_dir / "yiyuan.yaml"
        self.backup_path = self.provider_dir / "yiyuan.yaml.bak"
        self.subscription_path = self.support_dir / "subscription.txt"
        self.meta_path = self.support_dir / "meta.json"

    def install(
        self,
        payload: FetchResult,
        preserve_existing_name: bool,
        now: float | None = None,
    ) -> ImportSummary:
        if not is_clash_configuration(payload.body):
            raise SubscriptionError("返回内容不是有效的 Clash 配置，已取消导入。")

        old_provider = self.provider_path.read_bytes() if self.provider_path.is_file() else None
        old_subscription = (
            self.subscription_path.read_bytes() if self.subscription_path.is_file() else None
        )
        old_meta = self.meta_path.read_bytes() if self.meta_path.is_file() else None
        old_meta_object: dict[str, Any] = {}
        if old_meta:
            try:
                loaded = json.loads(old_meta.decode("utf-8"))
                if isinstance(loaded, dict):
                    old_meta_object = loaded
            except Exception:
                pass

        name = (
            payload.profile_title
            or (old_meta_object.get("name") if preserve_existing_name else None)
            or "我的订阅"
        )
        meta = dict(old_meta_object)
        for key in _USAGE_KEYS:
            meta.pop(key, None)
        meta.update(payload.userinfo)
        meta["name"] = name
        meta["lastUpdated"] = int(time.time() if now is None else now)
        meta["updateIntervalHours"] = 24

        try:
            self.provider_dir.mkdir(parents=True, exist_ok=True)
            if os.name != "nt":
                os.chmod(self.support_dir, 0o700)
                os.chmod(self.provider_dir, 0o700)
            _write_private(self.provider_path, payload.body.encode("utf-8"))
            _write_private(
                self.subscription_path,
                (payload.effective_url + "\n").encode("utf-8"),
            )
            _write_private(
                self.meta_path,
                (
                    json.dumps(meta, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
                ).encode("utf-8"),
            )
            count = self.reload_provider("yiyuan")
            if count <= 0:
                raise SubscriptionError("内核重载后节点数为 0，已恢复原配置。")
            if old_provider:
                try:
                    _write_private(self.backup_path, old_provider)
                except OSError:
                    pass
            return ImportSummary(
                node_count=count,
                name=str(name),
                effective_address=masked_address(payload.effective_url),
                used_flag_fallback=payload.used_flag_fallback,
            )
        except Exception as error:
            self._restore(self.provider_path, old_provider)
            self._restore(self.subscription_path, old_subscription)
            self._restore(self.meta_path, old_meta)
            try:
                self.reload_provider("yiyuan")
            except Exception:
                pass
            if isinstance(error, SubscriptionError):
                raise
            raise SubscriptionError(f"保存订阅或重载内核失败，已恢复原配置：{error}") from error

    @staticmethod
    def _restore(path: Path, data: bytes | None) -> None:
        try:
            if data is None:
                path.unlink(missing_ok=True)
            else:
                _write_private(path, data)
        except OSError:
            pass


def stored_subscription_link(support_dir: Path) -> str | None:
    path = Path(support_dir) / "subscription.txt"
    try:
        text = path.read_text(encoding="utf-8").strip()
    except OSError:
        return None
    if not text:
        return None
    try:
        return parse_subscription_link(text)
    except SubscriptionError:
        return None


def read_meta(support_dir: Path) -> dict[str, Any]:
    path = Path(support_dir) / "meta.json"
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
        return value if isinstance(value, dict) else {}
    except Exception:
        return {}


def format_plan_summary(meta: dict[str, Any]) -> str:
    def as_number(key: str) -> int:
        try:
            return int(meta.get(key, 0))
        except (TypeError, ValueError):
            return 0

    upload = as_number("upload")
    download = as_number("download")
    total = as_number("total")
    expire = as_number("expire")
    if not any((upload, download, total, expire)):
        return str(meta.get("name") or "")

    def size(value: int) -> str:
        amount = float(value)
        for unit in ("B", "KB", "MB", "GB", "TB"):
            if amount < 1024 or unit == "TB":
                return f"{amount:.0f} {unit}" if unit == "B" else f"{amount:.1f} {unit}"
            amount /= 1024
        return f"{value} B"

    parts = [str(meta.get("name") or "订阅")]
    if total:
        parts.append(f"已用 {size(upload + download)} / {size(total)}")
    if expire:
        parts.append("到期 " + time.strftime("%Y-%m-%d", time.localtime(expire)))
    return " · ".join(parts)


# ---------------------------------------------------------------------------
# Local mihomo controller and engine


class ClashAPI:
    def __init__(
        self,
        host: str = CONTROLLER_HOST,
        port: int = CONTROLLER_PORT,
        secret: str = CONTROLLER_SECRET,
    ):
        self.base = f"http://{host}:{port}"
        self.secret = secret

    def _request(self, path: str, method: str = "GET", timeout: float = 5.0) -> bytes:
        request = urllib.request.Request(
            self.base + path,
            method=method,
            headers={"Authorization": f"Bearer {self.secret}"},
        )
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return response.read()

    def reachable(self) -> bool:
        try:
            self._request("/version", timeout=0.7)
            return True
        except Exception:
            return False

    def version(self) -> str | None:
        try:
            payload = json.loads(self._request("/version", timeout=1.0).decode("utf-8"))
            return str(payload.get("version") or "")
        except Exception:
            return None

    def update_provider(self, name: str) -> None:
        encoded = urllib.parse.quote(name, safe="")
        self._request(f"/providers/proxies/{encoded}", method="PUT", timeout=15.0)

    def provider_proxy_count(self, name: str) -> int | None:
        encoded = urllib.parse.quote(name, safe="")
        try:
            payload = json.loads(
                self._request(f"/providers/proxies/{encoded}", timeout=5.0).decode("utf-8")
            )
            proxies = payload.get("proxies")
            return len(proxies) if isinstance(proxies, list) else None
        except Exception:
            return None


def default_support_dir() -> Path:
    override = os.environ.get("OPEN_PROXY_HOME")
    if override:
        return Path(override)
    if os.name == "nt":
        base = Path(os.environ.get("LOCALAPPDATA") or (Path.home() / "AppData" / "Local"))
        return base / "OpenProxy"
    return Path.home() / ".config" / "open-proxy"


def default_resource_root() -> Path:
    meipass = getattr(sys, "_MEIPASS", None)
    if meipass:
        return Path(meipass)
    return Path(__file__).resolve().parent.parent


class EngineManager:
    def __init__(
        self,
        support_dir: Path,
        resource_root: Path | None = None,
        api: ClashAPI | None = None,
    ):
        self.support_dir = Path(support_dir)
        self.resource_root = Path(resource_root) if resource_root else default_resource_root()
        self.resource_dir = self.resource_root / "resources"
        self.api = api or ClashAPI()
        self.process: subprocess.Popen[bytes] | None = None
        self.pid_path = self.support_dir / "engine.pid"

    def bootstrap(self) -> None:
        self.support_dir.mkdir(parents=True, exist_ok=True)
        if os.name != "nt":
            try:
                os.chmod(self.support_dir, 0o700)
            except OSError:
                pass
        for name in ("config.yaml", "geosite.dat", "geoip.dat", "Country.mmdb"):
            destination = self.support_dir / name
            if not destination.is_file():
                source = self.resource_dir / name
                if not source.is_file():
                    raise SubscriptionError(f"缺少内置资源：{name}")
                shutil.copyfile(source, destination)
        provider_dir = self.support_dir / "providers"
        provider_dir.mkdir(parents=True, exist_ok=True)
        if os.name != "nt":
            try:
                os.chmod(provider_dir, 0o700)
            except OSError:
                pass
        for name in ("yiyuan.yaml", "mojie.yaml"):
            path = provider_dir / name
            if not path.is_file():
                provider_dir.mkdir(parents=True, exist_ok=True)
                path.write_text("proxies: []\n", encoding="utf-8")
        for name, content in (("subscription.txt", ""), ("meta.json", "{}\n")):
            path = self.support_dir / name
            if not path.is_file():
                path.write_text(content, encoding="utf-8")
            if os.name != "nt":
                try:
                    os.chmod(path, 0o600)
                except OSError:
                    pass

    def _mihomo_binary(self) -> Path:
        override = os.environ.get("OPEN_PROXY_MIHOMO")
        if override:
            return Path(override)
        name = "mihomo.exe" if os.name == "nt" else "mihomo"
        return self.resource_dir / name

    def start(self) -> None:
        if self.api.reachable():
            return
        self.bootstrap()
        binary = self._mihomo_binary()
        if not binary.is_file():
            raise SubscriptionError("缺少内置 mihomo 内核。")
        creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0) if os.name == "nt" else 0
        log_path = self.support_dir / "engine.log"
        try:
            with log_path.open("ab") as log:
                self.process = subprocess.Popen(
                    [
                        str(binary),
                        "-d",
                        str(self.support_dir),
                        "-f",
                        str(self.support_dir / "config.yaml"),
                    ],
                    cwd=str(self.support_dir),
                    stdin=subprocess.DEVNULL,
                    stdout=log,
                    stderr=subprocess.STDOUT,
                    creationflags=creationflags,
                )
        except OSError as exc:
            raise SubscriptionError(f"无法启动内置 mihomo 内核：{exc}") from exc
        self.pid_path.write_text(str(self.process.pid), encoding="utf-8")
        deadline = time.monotonic() + 12.0
        while time.monotonic() < deadline:
            if self.api.reachable():
                return
            if self.process.poll() is not None:
                break
            time.sleep(0.2)
        self.stop()
        raise SubscriptionError("内置 mihomo 内核没有起来，请查看配置目录里的 engine.log。")

    def stop(self) -> None:
        process = self.process
        self.process = None
        if process is not None:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=3)
        else:
            try:
                pid = int(self.pid_path.read_text(encoding="utf-8").strip())
            except Exception:
                pid = 0
            if pid > 0 and pid != os.getpid():
                try:
                    os.kill(pid, 15)
                except OSError:
                    pass
        try:
            self.pid_path.unlink(missing_ok=True)
        except OSError:
            pass

    def reload_provider(self, name: str) -> int:
        self.api.update_provider(name)
        count = self.api.provider_proxy_count(name)
        if count is None:
            raise RuntimeError("无法从内核读取节点数量。")
        return count


# ---------------------------------------------------------------------------
# Windows system proxy (HKCU Internet Settings)


class WindowsSystemProxy:
    """Toggle the per-user Windows proxy with a restorable snapshot."""

    REG_PATH = r"Software\Microsoft\Windows\CurrentVersion\Internet Settings"
    VALUE_NAMES = ("ProxyEnable", "ProxyServer", "ProxyOverride")
    BYPASS = (
        "<local>;localhost;127.0.0.1;*.local;*.lan;"
        "192.168.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.2*;172.30.*;172.31.*"
    )

    def __init__(self, snapshot_path: Path):
        self.snapshot_path = Path(snapshot_path)

    @staticmethod
    def _require_windows() -> None:
        if os.name != "nt":
            raise SubscriptionError("系统代理开关仅支持 Windows。")

    def _read(self) -> dict[str, Any]:
        import winreg

        values: dict[str, Any] = {}
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, self.REG_PATH, 0, winreg.KEY_READ) as key:
            for name in self.VALUE_NAMES:
                try:
                    value, _ = winreg.QueryValueEx(key, name)
                except FileNotFoundError:
                    value = None
                values[name] = value
        return values

    def _write(self, values: dict[str, Any]) -> None:
        import winreg

        with winreg.OpenKey(
            winreg.HKEY_CURRENT_USER,
            self.REG_PATH,
            0,
            winreg.KEY_SET_VALUE,
        ) as key:
            for name, value in values.items():
                if value is None:
                    try:
                        winreg.DeleteValue(key, name)
                    except FileNotFoundError:
                        pass
                elif isinstance(value, int):
                    winreg.SetValueEx(key, name, 0, winreg.REG_DWORD, value)
                else:
                    winreg.SetValueEx(key, name, 0, winreg.REG_SZ, str(value))

    @staticmethod
    def _notify() -> None:
        import ctypes

        try:
            wininet = ctypes.windll.wininet
            wininet.InternetSetOptionW(None, 39, None, 0)
            wininet.InternetSetOptionW(None, 37, None, 0)
        except Exception:
            pass

    def enabled(self) -> bool:
        if os.name != "nt":
            return False
        try:
            values = self._read()
        except OSError:
            return False
        return values.get("ProxyEnable") == 1 and f"127.0.0.1:{PROXY_PORT}" in str(
            values.get("ProxyServer") or ""
        )

    def enable(self) -> None:
        self._require_windows()
        if not self.snapshot_path.is_file():
            snapshot = json.dumps(self._read(), ensure_ascii=False).encode("utf-8")
            _write_private(self.snapshot_path, snapshot)
        self._write(
            {
                "ProxyEnable": 1,
                "ProxyServer": f"127.0.0.1:{PROXY_PORT}",
                "ProxyOverride": self.BYPASS,
            }
        )
        self._notify()

    def disable(self) -> None:
        self._require_windows()
        if self.snapshot_path.is_file():
            try:
                snapshot = json.loads(self.snapshot_path.read_text(encoding="utf-8"))
                if not isinstance(snapshot, dict):
                    raise ValueError("invalid proxy snapshot")
                self._write({name: snapshot.get(name) for name in self.VALUE_NAMES})
            finally:
                self.snapshot_path.unlink(missing_ok=True)
        else:
            try:
                values = self._read()
            except OSError:
                values = {}
            if values.get("ProxyEnable") == 1 and f"127.0.0.1:{PROXY_PORT}" in str(
                values.get("ProxyServer") or ""
            ):
                self._write({"ProxyEnable": 0})
        self._notify()
