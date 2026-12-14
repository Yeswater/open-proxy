# 发布与下载包

普通开源项目通常不在仓库里提交编译产物，而是用 GitHub Actions 等 CI 在目标操作系统上构建，再把产物作为 GitHub Release 的附件发布。open-proxy 使用同样的流程：推送 `v*` tag 后自动生成 macOS（Apple Silicon / Intel）和 Windows（x64）压缩包。

## 用户下载

打开 [Releases](https://github.com/Yeswater/open-proxy/releases/latest)：

| 文件 | 平台 | 说明 |
|---|---|---|
| `open-proxy-macos-arm64.zip` | macOS 13+，Apple Silicon | 内含 `顺路.app`（已内置 mihomo、geo、config 和 helper 脚本） |
| `open-proxy-macos-x86_64.zip` | macOS 13+，Intel | 同上，x86_64 构建 |
| `open-proxy-windows-x64.zip` | Windows 10/11 x64 | 内含 `OpenProxy.exe`、内置 `mihomo.exe` 与 geo 数据 |
| `SHA256SUMS.txt` | 全部 | 三个 zip 的 SHA-256 |

解压即用，不需要安装 Python、.NET 或 Swift。各 zip 里还有 `INSTALL-macOS.txt` / `INSTALL-Windows.txt`、`LICENSE`、`NOTICE.md` 和 README。

### 两个系统里的未签名提示

目前没有配置 Apple Developer ID / Windows 代码签名证书，因此：

- macOS 包是 ad-hoc 签名、未经公证。首次打开被拦截时，在 Finder 中右键 App →「打开」；或执行 `xattr -dr com.apple.quarantine "/Applications/顺路.app"`。
- Windows exe 未签名，SmartScreen 可能提示「已保护你的电脑」。核对来源和 SHA-256 后点「更多信息」→「仍要运行」。

这不是“损坏”或“下载不完整”的提示；如果确实需要消除提示，需要维护者购买并配置对应平台的签名证书，然后在上传 artifact 前增加签名 / 公证步骤。

### 校验

```sh
# macOS / Linux
shasum -a 256 -c SHA256SUMS.txt
```

```powershell
# Windows PowerShell（与 SHA256SUMS.txt 对应行比较，大小写不敏感）
Get-FileHash .\open-proxy-windows-x64.zip -Algorithm SHA256
```

## 自动发布流程

工作流在 [`.github/workflows/release.yml`](../.github/workflows/release.yml)：

1. **触发**
   - 推送形如 `v0.4.0` 的 tag：构建、上传 artifact，并创建 / 更新 GitHub Release。
   - `workflow_dispatch`：手动发布。可填 `tag`（默认 `v<Info.plist version>`）；若 tag 尚不存在，会在当前提交上创建它，然后同样构建并发布 GitHub Release（不会跳过 release job）。
   - `pull_request` 到 `main`：只构建和测试，不发布。
2. **macOS job（`macos-15-intel`）**
   - 运行 Swift 订阅核心测试 `./scripts/test.sh`。
   - 对 `arm64` 与 `x86_64` 分别运行 `./scripts/package_macos.sh <arch>`。
   - 脚本调用 `scripts/fetch_release_assets.py`：从 `packaging/release-assets.json` 读取固定版本和 SHA-256，下载对应架构的 mihomo 与 geo 数据到构建临时目录，并校验哈希。
   - Intel runner 的 Swift 工具链交叉编译 `arm64` 与 `x86_64` 两种架构（`MACOS_ARCH`），避开 arm64 macOS hosted runner 的容量队列；`build.sh` 在 `RELEASE_BUILD=1` 下只复制运行必需的白名单资源，并在打包前再次拒绝 `subscription.txt`、`meta.json`、私人的 provider YAML，防止发布包夹带本机凭据。
   - 校验产物架构、`codesign --verify --deep --strict`、内置 mihomo 的架构，以及可执行文件是否存在；然后加入 `LICENSE`、`NOTICE.md`、README 和安装说明，用 `ditto` 打成 zip。
   - `unzip -tq` 和“不得含私人文件”的检查在 workflow 中再跑一次。
3. **Windows job（`windows-latest`）**
   - 安装 `packaging/windows/requirements.txt`（固定版本），运行 Windows 客户端核心的 Python 单元测试（包含真实 HTTP fixture 的 `flag=clash` 回退和事务回滚；在 Windows 上还会测试系统代理注册表恢复）。
   - `python scripts/package_windows.py` 下载并校验 Windows mihomo + geo，复制配置，用 PyInstaller 构建单文件 `OpenProxy.exe`（嵌入资源与图标），把 docs / LICENSE 一起放进 zip 顶层目录。
   - 对打包出的 exe 运行 `OpenProxy.exe --smoke-test <report.json>`：在临时配置目录启动内置 `mihomo.exe`，确认本地 controller 可访问、资源文件完整，然后停止引擎并写出 JSON 报告。失败会让 job 失败。
4. **release job（tag 推送和 workflow_dispatch）**
   - 下载两个 job 的 artifact 到 `dist/`。
   - 解析并检查 release tag：tag 必须与 `Info.plist` 的 `CFBundleShortVersionString` 完全一致（`v0.4.0` ↔ `0.4.0`），避免把未升级版本号的构建误发成新版本。手动触发时默认取 `v<version>`；若该 tag 不存在就用 GITHUB_TOKEN 在当前提交创建（这种 API 创建不会递归触发新的 workflow），若 tag 已存在则必须指向本次构建的提交，否则失败提示。
   - 生成 `SHA256SUMS.txt`；取静态发布说明并拼上 GitHub 自动生成的 commit notes。
   - `gh release create`；如果 release 已存在则 `gh release edit`，再用 `gh release upload --clobber` 覆盖同名 assets，所以重跑 tag 构建不会失败。

`GITHUB_TOKEN` 只在 release job 有 `contents: write`；构建 job 是只读权限。所有 `actions/*` 都锁定到完整 commit SHA（旁边注释了 tag 版本）；第三方二进制只从上游 GitHub Release 下载并逐一校验，避免“latest 变了但发布包悄悄变了”。

## 维护者发版步骤

1. 确认改动已合并到 `main`，先改版本号。macOS 的 `Info.plist` 里 `CFBundleShortVersionString` 是发布版本来源；例如改成 `0.5.0`，同时更新 `CFBundleVersion`。
2. 在 `main` 上触发发布（二选一）：

   - 打 tag 并推送：

     ```sh
     git tag v0.5.0
     git push origin v0.5.0
     ```

   - 在 Actions 页面选 **Release packages → Run workflow**，或 `gh workflow run release.yml --ref main`（可传输入 `tag=v0.5.0`）。这也会执行 release job：默认 tag `v<Info.plist version>` 不存在时自动创建在当前提交，已存在则校验它指向当前提交，然后发布。
3. 等待三个 job 全部完成；页面自动生成 GitHub Release，附件应为三个 zip、`SHA256SUMS.txt`，并且 tag 与 version 匹配。
4. 更新/重跑：再次 `git push --force` 到同一个 tag 或重跑 workflow。release job 会更新 notes 并覆盖同名 zip / checksum，不会因为 release 已存在而报错。

## 更新第三方版本

编辑 `packaging/release-assets.json` 里的 URL 和 SHA-256：

- mihomo 固定为 `v1.19.33` 的 macOS arm64、macOS amd64-compatible、Windows amd64 资源；
- geo 数据来自 MetaCubeX/meta-rules-dat 的 `latest` release。URL 本身会随上游更新，所以脚本用清单中的 SHA-256 校验；上游一变校验就会失败，防止静默升级。确认新数据后重新下载、计算 SHA-256 并随 PR 更新清单即可。

本地可先验证下载：

```sh
python3 scripts/fetch_release_assets.py --target macos-arm64 --out /tmp/open-proxy-assets
```

可用 target 为 `macos-arm64`、`macos-x86_64`、`windows-x64`，默认缓存到系统临时目录的 `open-proxy-release-assets/`；环境变量 `OPEN_PROXY_RELEASE_CACHE` 可改缓存位置。

## 本地演练

macOS：

```sh
./scripts/test.sh
./scripts/package_macos.sh arm64
./scripts/package_macos.sh x86_64
```

Windows（PowerShell，需 Python 3.12）：

```powershell
python -m pip install -r packaging\windows\requirements.txt
python -m unittest discover -s windows\tests -v
python scripts\package_windows.py
```

两条打包脚本都会把压缩包写到 `dist/`，把中间目录写到 `build/`（均已 `.gitignore`），不会把 mihomo 或私人订阅写入 Git。

## 签名扩展

当前流程没有配置签名密钥，包使用 ad-hoc / 无签名。以后要消除系统提示，可在 release workflow 的“打包”之前接入：

- macOS：在 runner 导入 Developer ID Application 证书，构建后用 `codesign --force --options runtime` 签名，再用 `xcrun notarytool submit --wait` 公证并 `stapler staple`；zip 要在签名/公证之后再生成。
- Windows：在 PyInstaller 输出后对 `OpenProxy.exe` 用 `signtool sign /fd SHA256 /tr <timestamp-url>` 做 Authenticode 签名（证书可来自 GitHub Secrets 或云 HSM），再打包 zip。

相应 secrets 未配置时，当前工作流仍可产出可用（但会显示未签名提示）的包。
