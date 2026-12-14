## 下载

| 平台 | 下载 |
|---|---|
| macOS 13+ · Apple Silicon (arm64) | [open-proxy-macos-arm64.zip](https://github.com/__REPO__/releases/latest/download/open-proxy-macos-arm64.zip) |
| macOS 13+ · Intel (x86_64) | [open-proxy-macos-x86_64.zip](https://github.com/__REPO__/releases/latest/download/open-proxy-macos-x86_64.zip) |
| Windows 10/11 · x64 | [open-proxy-windows-x64.zip](https://github.com/__REPO__/releases/latest/download/open-proxy-windows-x64.zip) |

每个 zip 都内置对应架构的 mihomo、geo 数据、配置和安装说明；下载后解压即可，不需要自己编译或准备订阅文件。校验和见同页附件 `SHA256SUMS.txt`。

## 安装提示

### macOS

1. 解压后把 `顺路.app` 拖到「应用程序」（`/Applications`）。全局 TUN 组件按该路径查找 App。
2. 本包使用 ad-hoc 签名，没有 Apple Developer ID 公证。首次打开若被拦截：右键 App →「打开」，或执行 `xattr -dr com.apple.quarantine "/Applications/顺路.app"`。
3. 打开后按引导粘贴机场 Clash 订阅链接，或填写站点地址 + Token。全局 TUN 组件首次安装需要输入管理员密码。

### Windows

1. 解压 `open-proxy-windows-x64.zip`，双击里面的 `OpenProxy.exe`（不需要安装 Python）。
2. 如果 SmartScreen 提示未签名：点「更多信息」→「仍要运行」。请先核对校验和并确认来源可信。
3. 按引导导入订阅；点「启用系统代理」后浏览器等会走内置 mihomo。关闭窗口会最小化到系统托盘，退出时恢复原系统代理设置。
4. Windows 版首版只提供系统代理与订阅导入/更新，不包含全局 TUN 或登录时自启。

## 校验

```sh
# macOS / Linux
shasum -a 256 -c SHA256SUMS.txt

# Windows PowerShell
Get-FileHash .\open-proxy-windows-x64.zip -Algorithm SHA256
```

Windows 的结果应与 `SHA256SUMS.txt` 对应行比较（大小写不敏感）。

## 构建与许可

- 发布包由 GitHub Actions 在原生的 macOS / Windows runner 上构建；第三方二进制和 geo 数据固定版本并逐一校验 SHA-256，详见仓库的 `packaging/release-assets.json`。
- 包含 mihomo（GPL-3.0，https://github.com/MetaCubeX/mihomo）与 MetaCubeX/meta-rules-dat 数据。本仓库使用 GPL-3.0；完整许可见 zip 内的 `LICENSE` 和 `NOTICE.md`。

更详细的说明见仓库 README 与 `docs/releases.md`。
