"""Windows desktop/tray client for open-proxy.

Run from a source checkout with:
    python windows/open_proxy.pyw
Build the distributable with scripts/package_windows.py on Windows.
"""

from __future__ import annotations

import json
import os
import queue
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import tkinter as tk
from pathlib import Path
from tkinter import ttk

from open_proxy_core import (
    ClashAPI,
    EngineManager,
    SubscriptionError,
    SubscriptionStore,
    WindowsSystemProxy,
    build_subscription_link,
    default_support_dir,
    fetch_subscription,
    format_plan_summary,
    masked_address,
    parse_subscription_link,
    read_meta,
    stored_subscription_link,
)

APP_NAME = "顺路 · Open Proxy"


def app_root() -> Path:
    meipass = getattr(sys, "_MEIPASS", None)
    if meipass:
        return Path(meipass)
    return Path(__file__).resolve().parent.parent


def icon_path() -> Path:
    for candidate in (
        app_root() / "resources" / "AppIcon-1024.png",
        app_root() / "AppIcon-1024.png",
    ):
        if candidate.is_file():
            return candidate
    return app_root() / "AppIcon-1024.png"


def run_smoke_test(report_path: str | None) -> int:
    """Exercise the bundled resources + mihomo without opening a window."""
    support = Path(tempfile.mkdtemp(prefix="open-proxy-smoke-"))
    engine: EngineManager | None = None
    report: dict[str, object] = {"ok": False}
    try:
        engine = EngineManager(support)
        engine.bootstrap()
        engine.start()
        report = {
            "ok": engine.api.reachable(),
            "controller_version": engine.api.version(),
            "node_count": engine.api.provider_proxy_count("yiyuan"),
        }
    except Exception as exc:
        report = {"ok": False, "error": str(exc)}
    finally:
        if engine is not None:
            try:
                engine.stop()
            except Exception:
                pass
        shutil.rmtree(support, ignore_errors=True)
    if report_path:
        Path(report_path).write_text(
            json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
        )
    return 0 if report.get("ok") else 1


class OpenProxyApp:
    def __init__(self, root: tk.Tk):
        self.root = root
        self.support_dir = default_support_dir()
        self.api = ClashAPI()
        self.engine = EngineManager(self.support_dir, api=self.api)
        self.store = SubscriptionStore(self.support_dir, self.engine.reload_provider)
        self.system_proxy = WindowsSystemProxy(self.support_dir / "proxy-backup.json")
        self.proxy_owned = False
        self.ui_queue: queue.Queue = queue.Queue()
        self.tray = None
        self.quitting = False
        self.busy: str | None = None
        self.engine_starting = False
        self.engine_error: str | None = None
        self.engine_ready = False
        self.node_count = 0
        self.has_link = False
        self.current_view = "loading"
        self.setup_onboarding = True
        self.next_auto_check = 0.0
        self.action_buttons: list[ttk.Button] = []
        self.proxy_button: ttk.Button | None = None
        self.submit_button: ttk.Button | None = None

        self.status_text = tk.StringVar(value="正在启动内置 mihomo 内核…")
        self.notice_var = tk.StringVar(value="")
        self.form_error_var = tk.StringVar(value="")
        self.plan_text = tk.StringVar(value="")
        self.proxy_state_text = tk.StringVar(value="系统代理：未开启")
        self.proxy_button_text = tk.StringVar(value="启用系统代理")

        self.root.title(APP_NAME)
        self.root.geometry("760x780")
        self.root.minsize(700, 680)
        self.root.protocol("WM_DELETE_WINDOW", self.on_close)
        self._configure_style()
        self._build_shell()
        self._set_icon()
        self._show_loading()

        self.root.after(80, self._drain_events)
        self.root.after(120, self._start_engine_async)
        self.root.after(1400, self._poll_status)
        self.root.after(180, self._start_tray_if_available)

    # ------------------------------------------------------------------ layout

    def _configure_style(self) -> None:
        family = "Microsoft YaHei UI" if os.name == "nt" else "PingFang SC"
        self.root.option_add("*Font", (family, 10))
        style = ttk.Style(self.root)
        if os.name == "nt":
            try:
                style.theme_use("vista")
            except tk.TclError:
                pass
        style.configure("Title.TLabel", font=(family, 22, "bold"))
        style.configure("Subtitle.TLabel", foreground="#586174")
        style.configure("Section.TLabel", font=(family, 12, "bold"), foreground="#293548")
        style.configure("Primary.TButton", font=(family, 11, "bold"), padding=(14, 8))

    def _build_shell(self) -> None:
        self.header = ttk.Frame(self.root, padding=(20, 16, 20, 4))
        self.header.pack(side="top", fill="x")
        ttk.Label(self.header, text=APP_NAME, style="Title.TLabel").pack(anchor="w")
        ttk.Label(
            self.header,
            text="Windows 客户端 · 自带 mihomo · 系统代理",
            style="Subtitle.TLabel",
        ).pack(anchor="w", pady=(2, 0))

        self.footer = ttk.Frame(self.root, padding=(20, 8, 20, 14))
        self.footer.pack(side="bottom", fill="x")
        ttk.Label(
            self.footer,
            textvariable=self.status_text,
            style="Subtitle.TLabel",
        ).pack(anchor="w")
        tk.Label(
            self.footer,
            textvariable=self.notice_var,
            fg="#0b63ce",
            anchor="w",
            justify="left",
            wraplength=690,
        ).pack(anchor="w", fill="x", pady=(4, 0))

        self.content = ttk.Frame(self.root, padding=(20, 8, 20, 8))
        self.content.pack(side="top", fill="both", expand=True)

    def _set_icon(self) -> None:
        path = icon_path()
        if not path.is_file():
            return
        try:
            self._icon_image = tk.PhotoImage(file=str(path))
            self.root.iconphoto(True, self._icon_image)
        except Exception:
            pass

    def _clear_content(self) -> None:
        for child in self.content.winfo_children():
            child.destroy()
        self.action_buttons = []
        self.proxy_button = None
        self.submit_button = None
        self.tabs = None
        self.link_var = None
        self.server_var = None
        self.token_var = None
        self.link_entry = None

    def _action_button(self, parent: tk.Misc, text: str, command, **kwargs) -> ttk.Button:
        button = ttk.Button(parent, text=text, command=command, **kwargs)
        self.action_buttons.append(button)
        return button

    # ------------------------------------------------------------------- views

    def _show_loading(self) -> None:
        self.current_view = "loading"
        self._clear_content()
        frame = ttk.Frame(self.content)
        frame.pack(expand=True)
        ttk.Label(frame, text="正在启动内置 mihomo 内核并检查订阅…").pack()
        self.status_text.set("内置内核：启动中…")

    def _show_engine_error(self, error: str) -> None:
        self.current_view = "engine_error"
        self._clear_content()
        ttk.Label(self.content, text="内置 mihomo 内核没有起来", style="Section.TLabel").pack(
            anchor="w", pady=(10, 6)
        )
        tk.Label(
            self.content,
            text=error + "\n\n可以点「重试启动」；如果仍然失败，请打开配置目录查看 engine.log。",
            justify="left",
            wraplength=680,
        ).pack(anchor="w")
        row = ttk.Frame(self.content)
        row.pack(anchor="w", pady=(16, 0))
        self._action_button(row, "重试启动", self._retry_engine, style="Primary.TButton").pack(
            side="left"
        )
        self._action_button(row, "打开配置目录", self._open_support_dir).pack(
            side="left", padx=(8, 0)
        )
        self._action_button(row, "退出", self.quit_app).pack(side="left", padx=(8, 0))

    def _show_setup(self, onboarding: bool) -> None:
        self.current_view = "setup"
        self.setup_onboarding = onboarding
        self._clear_content()
        self.form_error_var.set("")
        self.link_var = tk.StringVar()
        self.server_var = tk.StringVar()
        self.token_var = tk.StringVar()

        ttk.Label(
            self.content,
            text="先接入你的机场订阅" if onboarding else "订阅设置",
            style="Title.TLabel",
        ).pack(anchor="w")
        subtitle = (
            "顺路还没有可用节点。拿到机场的 Clash 订阅链接后粘贴到下面，验证通过会自动加入并刷新线路。"
            if onboarding
            else "替换订阅时，新链接验证失败会完整恢复当前节点、provider 和订阅链接。"
        )
        ttk.Label(
            self.content, text=subtitle, style="Subtitle.TLabel", wraplength=680, justify="left"
        ).pack(anchor="w", pady=(4, 10))

        if not onboarding:
            current = stored_subscription_link(self.support_dir)
            if current:
                ttk.Label(
                    self.content,
                    text="当前订阅（Token 已隐藏）：" + masked_address(current),
                    style="Subtitle.TLabel",
                ).pack(anchor="w", pady=(0, 8))
            else:
                ttk.Label(
                    self.content,
                    text="当前还没有保存订阅链接。",
                    style="Subtitle.TLabel",
                ).pack(anchor="w", pady=(0, 8))

        self.tabs = ttk.Notebook(self.content)
        link_tab = ttk.Frame(self.tabs, padding=10)
        site_tab = ttk.Frame(self.tabs, padding=10)
        self.tabs.add(link_tab, text="粘贴订阅链接")
        self.tabs.add(site_tab, text="站点地址 + Token")
        self.tabs.pack(fill="x", pady=(0, 8))

        ttk.Label(link_tab, text="Clash 订阅链接").pack(anchor="w")
        self.link_entry = ttk.Entry(link_tab, textvariable=self.link_var)
        self.link_entry.pack(fill="x", pady=(4, 8))
        ttk.Label(
            link_tab,
            text="例如 https://…/api/v1/client/subscribe?token=…",
            style="Subtitle.TLabel",
        ).pack(anchor="w")
        paste_row = ttk.Frame(link_tab)
        paste_row.pack(anchor="w", pady=(8, 0))
        self._action_button(paste_row, "从剪贴板粘贴", self._paste_clipboard).pack(side="left")
        ttk.Label(
            paste_row,
            text="能识别带说明文字的整段内容",
            style="Subtitle.TLabel",
        ).pack(side="left", padx=(8, 0))

        ttk.Label(site_tab, text="站点地址").pack(anchor="w")
        ttk.Entry(site_tab, textvariable=self.server_var).pack(fill="x", pady=(4, 8))
        ttk.Label(site_tab, text="订阅 Token（不是登录密码）").pack(anchor="w")
        ttk.Entry(site_tab, textvariable=self.token_var, show="•").pack(fill="x", pady=(4, 8))
        ttk.Label(
            site_tab,
            text="会自动拼成「站点地址/api/v1/client/subscribe?token=…」，适用于常见 V2Board 面板。",
            style="Subtitle.TLabel",
            wraplength=620,
        ).pack(anchor="w")

        guide = ttk.LabelFrame(self.content, text="怎么获取订阅链接？", padding=10)
        guide.pack(fill="x", pady=(0, 8))
        guide_text = (
            "1. 登录机场面板，找到「一键订阅」「订阅地址」或「导入到 Clash」。\n"
            "2. 格式选 Clash / Mihomo / Meta，再点「复制订阅地址」。\n"
            "3. 链接通常包含 token，它等同于密码，不要分享给别人。\n"
            "4. 只看到站点和 Token？用「站点地址 + Token」标签页，App 会按常见 V2Board 规则拼接。"
        )
        tk.Label(
            guide,
            text=guide_text,
            justify="left",
            anchor="w",
            wraplength=650,
            fg="#36465c",
        ).pack(fill="x")

        tk.Label(
            self.content,
            textvariable=self.form_error_var,
            fg="#b42318",
            justify="left",
            anchor="w",
            wraplength=680,
        ).pack(fill="x", pady=(0, 6))

        buttons = ttk.Frame(self.content)
        buttons.pack(fill="x", pady=(0, 8))
        self.submit_button = self._action_button(
            buttons,
            "保存并替换" if not onboarding else "验证并加入",
            self._submit_setup,
            style="Primary.TButton",
        )
        self.submit_button.pack(side="left", fill="x", expand=True)
        if not onboarding:
            self._action_button(buttons, "取消", self._cancel_setup).pack(
                side="left", padx=(0, 8)
            )
        ttk.Label(
            self.content,
            text="链接只保存在本机当前用户的配置目录，只会向该机场发起请求。token 等同于密码，不要分享。",
            style="Subtitle.TLabel",
            wraplength=680,
            justify="left",
        ).pack(anchor="w")

    def _show_main(self) -> None:
        self.current_view = "main"
        self._clear_content()
        ttk.Label(
            self.content, textvariable=self.plan_text, style="Section.TLabel", wraplength=680
        ).pack(anchor="w", pady=(0, 10))

        card = ttk.LabelFrame(self.content, text="当前接管", padding=12)
        card.pack(fill="x", pady=(0, 10))
        ttk.Label(card, textvariable=self.proxy_state_text).pack(anchor="w")
        ttk.Label(
            card,
            text="开启后，浏览器和遵循 Windows 系统代理的其他 App 会走内置 mihomo。\n"
            "Windows 首版只提供系统代理，不包含全局 TUN。",
            style="Subtitle.TLabel",
            justify="left",
        ).pack(anchor="w", pady=(4, 10))
        self.proxy_button = self._action_button(
            card, "", self._toggle_proxy, style="Primary.TButton"
        )
        self.proxy_button.configure(textvariable=self.proxy_button_text)
        self.proxy_button.pack(anchor="w")

        row = ttk.Frame(self.content)
        row.pack(fill="x", pady=(0, 10))
        self._action_button(row, "更新订阅", lambda: self._start_update("manual")).pack(side="left")
        self._action_button(row, "订阅设置", lambda: self._open_settings()).pack(
            side="left", padx=(8, 0)
        )
        self._action_button(row, "打开配置目录", self._open_support_dir).pack(
            side="left", padx=(8, 0)
        )
        self._action_button(row, "退出", self.quit_app).pack(side="right")

        tk.Label(
            self.content,
            text="首次使用请按引导粘贴机场订阅链接。替换订阅失败时会恢复旧节点与旧链接。",
            fg="#586174",
            justify="left",
            anchor="w",
            wraplength=680,
        ).pack(anchor="w", pady=(4, 0))
        self._refresh_status_labels()

    # ------------------------------------------------------------------ state

    def _start_engine_async(self) -> None:
        if self.engine_starting:
            return
        self.engine_starting = True
        self.engine_error = None
        self.status_text.set("内置内核：启动中…")

        def worker() -> None:
            error: str | None = None
            try:
                self.engine.bootstrap()
                self.engine.start()
            except Exception as exc:
                error = str(exc)
            self.ui_queue.put(lambda: self._engine_started(error))

        threading.Thread(target=worker, daemon=True, name="open-proxy-engine").start()

    def _engine_started(self, error: str | None) -> None:
        self.engine_starting = False
        if error:
            self.engine_error = error
            self.engine_ready = False
            self._show_engine_error(error)
            self._refresh_status_labels()
            return
        self.engine_error = None
        self.engine_ready = True
        self._refresh_state()

    def _retry_engine(self) -> None:
        self.engine_error = None
        self._show_loading()
        self._start_engine_async()

    def _refresh_state(self) -> None:
        if self.engine_starting:
            return
        ready = self.api.reachable()
        self.engine_ready = ready
        if ready:
            count = self.api.provider_proxy_count("yiyuan")
            if count is not None:
                self.node_count = count
        self.has_link = stored_subscription_link(self.support_dir) is not None
        if self.busy is None:
            if self.current_view == "loading":
                self._show_main() if self.node_count > 0 else self._show_setup(True)
            elif (
                self.current_view == "setup"
                and self.setup_onboarding
                and self.node_count > 0
            ):
                self._show_main()
        self._refresh_status_labels()
        self._auto_update_if_due()

    def _refresh_status_labels(self) -> None:
        if self.engine_error:
            self.status_text.set("内置内核：启动失败")
        elif self.engine_starting:
            self.status_text.set("内置内核：启动中…")
        elif not self.engine_ready:
            self.status_text.set("内置内核：未响应")
        else:
            self.status_text.set(
                f"内置内核：运行中 · 主订阅已加载 {self.node_count} 个节点"
            )
        if self.current_view == "main":
            self.plan_text.set(format_plan_summary(read_meta(self.support_dir)))
            enabled = self.system_proxy.enabled() if os.name == "nt" else False
            self.proxy_state_text.set(
                "系统代理：已开启（127.0.0.1:7890）" if enabled else "系统代理：未开启"
            )
            self.proxy_button_text.set("关闭系统代理" if enabled else "启用系统代理")
            if self.proxy_button is not None and os.name != "nt":
                self.proxy_button.state(["disabled"])
                self.proxy_button_text.set("系统代理仅支持 Windows")

    def _poll_status(self) -> None:
        try:
            if not self.engine_starting and self.busy is None:
                self._refresh_state()
        finally:
            self.root.after(1400, self._poll_status)

    def _auto_update_if_due(self) -> None:
        if self.busy is not None or not self.engine_ready or self.node_count <= 0:
            return
        now = time.time()
        if now < self.next_auto_check:
            return
        self.next_auto_check = now + 3600
        if not self.has_link:
            return
        try:
            last_updated = int(read_meta(self.support_dir).get("lastUpdated", 0))
        except (TypeError, ValueError):
            last_updated = 0
        if now - last_updated <= 86400:
            return
        link = stored_subscription_link(self.support_dir)
        if link:
            self._begin_import(link, "auto")

    def _drain_events(self) -> None:
        try:
            while True:
                try:
                    action = self.ui_queue.get_nowait()
                except queue.Empty:
                    break
                try:
                    action()
                except Exception as exc:
                    self.notice_var.set(f"操作失败：{exc}")
        finally:
            if not self.quitting:
                self.root.after(80, self._drain_events)

    # ----------------------------------------------------------------- inputs

    def _paste_clipboard(self) -> None:
        try:
            text = self.root.clipboard_get()
        except tk.TclError:
            self.form_error_var.set("剪贴板里没有可用的文本。")
            return
        if not text.strip():
            self.form_error_var.set("剪贴板里没有可用的文本。")
            return
        if self.link_var is not None:
            self.link_var.set(text)
        if self.tabs is not None:
            self.tabs.select(0)
        self.form_error_var.set("")

    def _submit_setup(self) -> None:
        if self.busy is not None or self.tabs is None:
            return
        try:
            if self.tabs.index(self.tabs.select()) == 0:
                link = parse_subscription_link(self.link_var.get())
            else:
                link = build_subscription_link(self.server_var.get(), self.token_var.get())
        except SubscriptionError as exc:
            self.form_error_var.set(str(exc))
            return
        self.form_error_var.set("")
        context = "onboarding" if self.setup_onboarding else "settings"
        self._begin_import(link, context)

    def _begin_import(self, link: str, context: str) -> None:
        if self.busy is not None:
            return
        self.busy = "import"
        self.notice_var.set(
            {
                "onboarding": "正在验证并导入订阅…",
                "settings": "正在验证并替换订阅…",
                "manual": "正在更新订阅…",
                "auto": "正在自动更新订阅…",
            }.get(context, "正在处理订阅…")
        )
        self._set_actions_enabled(False)
        preserve_name = context in ("settings", "manual", "auto")

        def worker() -> None:
            try:
                payload = fetch_subscription(link)
                summary = self.store.install(payload, preserve_existing_name=preserve_name)
            except Exception as exc:
                self.ui_queue.put(lambda e=str(exc): self._import_failed(e, context))
                return
            self.ui_queue.put(lambda s=summary: self._import_succeeded(s, context))

        threading.Thread(target=worker, daemon=True, name="open-proxy-import").start()

    def _import_succeeded(self, summary, context: str) -> None:
        self.busy = None
        self.node_count = summary.node_count
        self.has_link = True
        self.next_auto_check = time.time() + 3600
        if context == "onboarding":
            self.notice_var.set(
                f"订阅已加入：{summary.name}，共 {summary.node_count} 个节点。"
            )
            self._show_main()
        elif context == "settings":
            self.notice_var.set("订阅已更新，节点列表与用量信息已刷新。")
            self._show_main()
        else:
            self.notice_var.set(
                "订阅已更新，节点列表与用量信息已刷新。"
                if context == "manual"
                else "自动更新完成，节点列表与用量信息已刷新。"
            )
            self._set_actions_enabled(True)
            self._refresh_status_labels()
        self._refresh_state()

    def _import_failed(self, error: str, context: str) -> None:
        self.busy = None
        self.next_auto_check = time.time() + 3600
        if context in ("onboarding", "settings") and self.current_view == "setup":
            self.form_error_var.set(error)
            self._set_actions_enabled(True)
        else:
            prefix = {
                "manual": "更新订阅失败：",
                "auto": "自动更新订阅失败：",
            }.get(context, "导入订阅失败：")
            self.notice_var.set(prefix + error)
            self._set_actions_enabled(True)
        self._refresh_status_labels()

    def _start_update(self, context: str) -> None:
        if self.busy is not None:
            return
        link = stored_subscription_link(self.support_dir)
        if not link:
            self.notice_var.set("还没有可用的订阅链接。请点「订阅设置」粘贴 Clash 订阅地址。")
            return
        self._begin_import(link, context)

    def _set_actions_enabled(self, enabled: bool) -> None:
        for button in list(self.action_buttons):
            try:
                button.state(["!disabled"] if enabled else ["disabled"])
            except tk.TclError:
                pass

    def _open_settings(self) -> None:
        if self.busy is not None:
            return
        self.notice_var.set("")
        self._show_setup(onboarding=False)

    def _cancel_setup(self) -> None:
        if self.busy is not None:
            return
        self._show_main()

    # ----------------------------------------------------------- system proxy

    def _toggle_proxy(self) -> None:
        if self.busy is not None or os.name != "nt":
            return
        try:
            if self.system_proxy.enabled():
                self.system_proxy.disable()
                self.proxy_owned = False
                self.notice_var.set("已关闭系统代理，并恢复原来的 Windows 系统代理设置。")
            else:
                if self.node_count <= 0:
                    self.notice_var.set("还没有可用节点，请先完成订阅导入。")
                    return
                self.system_proxy.enable()
                self.proxy_owned = True
                self.notice_var.set(
                    "已启用系统代理：浏览器等遵循系统代理的 App 会走内置 mihomo。"
                )
        except Exception as exc:
            self.notice_var.set(f"切换系统代理失败：{exc}")
        self._refresh_status_labels()

    def _open_support_dir(self) -> None:
        try:
            self.support_dir.mkdir(parents=True, exist_ok=True)
            if os.name == "nt":
                os.startfile(str(self.support_dir))  # type: ignore[attr-defined]
            elif sys.platform == "darwin":
                subprocess.Popen(["open", str(self.support_dir)])
            else:
                subprocess.Popen(["xdg-open", str(self.support_dir)])
        except Exception as exc:
            self.notice_var.set(f"打开配置目录失败：{exc}")

    # -------------------------------------------------------------------- tray

    def _start_tray_if_available(self) -> None:
        if os.name != "nt":
            return
        try:
            import pystray
            from PIL import Image

            path = icon_path()
            image = Image.open(path).convert("RGBA")
            image.thumbnail((64, 64), Image.Resampling.LANCZOS)
            menu = pystray.Menu(
                pystray.MenuItem(
                    "显示主窗口",
                    lambda icon, item: self.ui_queue.put(self._show_window),
                    default=True,
                ),
                pystray.MenuItem("退出", lambda icon, item: self.ui_queue.put(self.quit_app)),
            )
            self.tray = pystray.Icon("open-proxy", image, "顺路", menu)
            self.tray.run_detached()
        except Exception:
            self.tray = None

    def _show_window(self) -> None:
        self.root.deiconify()
        self.root.state("normal")
        self.root.lift()
        self.root.focus_force()

    def on_close(self) -> None:
        if self.tray is not None:
            self.root.withdraw()
        else:
            self.quit_app()

    def quit_app(self) -> None:
        if self.quitting:
            return
        self.quitting = True
        try:
            if os.name == "nt" and (
                self.proxy_owned or self.system_proxy.snapshot_path.is_file()
            ):
                self.system_proxy.disable()
        except Exception:
            pass
        try:
            self.engine.stop()
        except Exception:
            pass
        if self.tray is not None:
            try:
                self.tray.stop()
            except Exception:
                pass
        try:
            self.root.quit()
            self.root.destroy()
        except tk.TclError:
            pass


def main(argv: list[str] | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if "--smoke-test" in args:
        index = args.index("--smoke-test")
        report = args[index + 1] if index + 1 < len(args) else None
        return run_smoke_test(report)
    root = tk.Tk()
    OpenProxyApp(root)
    root.mainloop()
    return 0


if __name__ == "__main__":
    sys.exit(main())
