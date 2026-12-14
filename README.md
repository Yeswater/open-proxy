# open-proxy

一个**自带 mihomo 内核的 macOS 菜单栏代理控制 App**：不依赖 Clash Verge 之类的客户端，自己管理内核、TUN、系统代理、分流规则、订阅更新和登录自启。

> 界面里的 App 名仍显示为「顺路」；项目、仓库和 Swift 源码入口名为 **open-proxy**。
> 内部 bundle id（`app.shunlu.menubar`）与数据目录（`~/Library/Application Support/Shunlu`）沿用早期版本，避免已有安装的偏好、TUN helper 和登录项失效。

## 功能

- **三档接管方式**：`直连` / `系统代理` / `全局 TUN`
  - 全局 TUN：安装自己的 LaunchDaemon helper（`app.shunlu.engine`），由 root 运行 App 内置的 mihomo 并创建 utun；终端在内的所有 App 都生效。
  - 系统代理：无需权限，把 macOS Wi-Fi 的 HTTP/HTTPS 代理切到 `127.0.0.1:7890`（带本地/私网绕过），适合浏览器等 App。
  - 直连：应急时一键关闭两者，国内站点仍然可用。
- **智能分流**：GEOSITE/GEOIP 国内域名直连；`自动选择` 为 Fallback[一元自动 → 魔戒自动]；AI 服务单独走只含日美节点的 `AI 自动` 分组；广告拦截；共 537 条规则。
- **订阅自动更新**：`更新订阅` 一键拉取（`curl -A clash.meta`）、校验、原子替换 provider、`PUT /providers/proxies/yiyuan` 重载；失败回滚；解析 `subscription-userinfo` 更新流量/到期；每 24 小时自动检查。
- **一键体检**：国内百度、海外 Google、ChatGPT、OpenAI API 四项，按当前生效路径实际探测。
- **重新测速选线**：对 `一元自动` / `AI 自动` 执行 URL-test。
- **原生 AppKit 菜单栏**：状态窗 + 菜单栏图标（`NSStatusItem`；不依赖 SwiftUI MenuBarExtra，避免其场景冲突）。
- **登录时自启**：macOS `SMAppService.mainApp`，界面里有可撤销的复选框。
- 显示订阅已用流量 / 总量 / 到期日、当前普通线路与 AI 线路。
- 正常退出自动关闭 TUN 与系统代理，但保留 root helper 待命；下次打开自动恢复上次选择的接管方式。

## 工作原理（简述）

- 单文件 Swift：`OpenProxy.swift`（SwiftUI 视图 + AppKit 窗口/菜单栏 + Clash API via `/usr/bin/curl`）。
- 内核：`/Applications/顺路.app/Contents/Resources/mihomo`，配置与数据在 `~/Library/Application Support/Shunlu/`。
- Controller：`127.0.0.1:19097`，混合端口 `127.0.0.1:7890`（`config.yaml` 中 `allow-lan: false`）。
- TUN helper：`/Library/LaunchDaemons/app.shunlu.engine.plist`，`app.shunlu.engine`，RunAtLoad + KeepAlive。
- 配置采用 mihomo `proxy-providers`（file 类型）：`一元自动` 用 `yiyuan`、`AI 自动` 用 `yiyuan` 并过滤日美、`魔戒自动` 用 `mojie`。

## 构建

要求 macOS 13+（当前仅在 macOS 26.6.2 / arm64 / Swift 6.3.2 实测）。

```sh
git clone https://github.com/Yeswater/open-proxy.git
cd open-proxy
```

仓库**不包含** mihomo 二进制、geo 数据、订阅链接、节点凭据和用量信息；需要在 `resources/` 放入自己的输入（均已在 `.gitignore`）：

| 文件 | 说明 |
|---|---|
| `resources/mihomo` | mihomo v1.19.33 macOS arm64 二进制（可执行） |
| `resources/geosite.dat`, `geoip.dat`, `Country.mmdb` | mihomo geo 数据 |
| `resources/subscription.txt` | 一元订阅 URL（一行），从 `subscription.example.txt` 复制后填写 |
| `resources/providers/yiyuan.yaml` | 主 provider 的初始 Clash YAML；详见 `resources/providers/README.md` |
| `resources/providers/mojie.yaml` | 第二 provider（备用；默认配置需要）。不用的话请同步删除 config.yaml 里的引用 |
| `resources/meta.json` | 从 `meta.example.json` 复制；首次启动/更新订阅会补全用量 |

```sh
./build.sh
open "/Applications/顺路.app"
```

首次进入 App 后点击「安装全局 TUN 组件」并输入一次管理员密码（安装自己的 `app.shunlu.engine`）。之后可以在界面三档切换；退出 App 不会卸载 helper。

> 目前的分组名（`一元机场`、`一元自动`、`魔戒自动`、`自动选择`、`AI 自动`、`AI 服务`）和 provider 名（`yiyuan`、`mojie`）在源码与 `config.yaml` 中写死，这是一个面向双 provider 个人用法的模板。换别的机场名/结构时需同步改配置与源码里的引用。

## 隐私与安全

- **不要把 `resources/subscription.txt`、`resources/providers/*.yaml`、`resources/meta.json`、节点截图或日志提交到仓库**；它们含机场 token、服务器地址、密码、UUID 或用量。`.gitignore` 已覆盖。
- TUN helper 会以 **root** 运行你的 `config.yaml` 里的 mihomo 并创建系统路由；请先审阅源码/配置再安装。卸载命令：
  ```sh
  osascript -e 'do shell script "launchctl bootout system/app.shunlu.engine; rm -f /Library/LaunchDaemons/app.shunlu.engine.plist" with administrator privileges'
  ```
- 本地 controller 使用源码中的固定 dev secret，绑定 `127.0.0.1`。这是本地工具，不要把它暴露到公网。
- 无遥测、无服务器；全部状态在 `~/Library/Application Support/Shunlu/`。
- 这是个人实验项目，不是经过审计的商业客户端。请自行评估订阅来源、节点可信度与当地法律要求。

## 已知限制

- 仅实测 arm64；`build.sh` 里 target 是 `arm64-apple-macos13.0`。
- 使用 ad-hoc 签名、未经 Apple 公证，首次打开可能需在系统设置里允许。
- mihomo、geo 数据需自行提供；项目不随仓库分发二进制。
- 魔戒备用 provider 不会自动更新；自动更新仅针对 `yiyuan`。
- 分组/提供商名与部分中文 UI 文案是固定模板，换订阅提供商时需调整。
- 无自动 App 更新。

## 致谢与许可

- [mihomo / Clash.Meta](https://github.com/MetaCubeX/mihomo)：GPL-3.0（构建后的 App 会内置其二进制，请遵守其许可并获取对应源码）。
- [MetaCubeX meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat)：geo 规则的来源之一（自行获取时请遵守上游许可）。
- 本项目代码以 **GPL-3.0** 发布，见 [LICENSE](LICENSE) 与 [NOTICE.md](NOTICE.md)。
