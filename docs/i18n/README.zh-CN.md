# Yardlet

[![CI](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zzunkie/yardlet?label=release)](https://github.com/zzunkie/yardlet/releases/latest)
[![License: MIT](https://img.shields.io/github/license/zzunkie/yardlet)](../../LICENSE)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)](#系统要求)

[English](../../README.md) | [한국어](README.ko.md) | [日本語](README.ja.md) | 简体中文 | [繁體中文](README.zh-TW.md) | [Español](README.es.md) | [Deutsch](README.de.md) | [Français](README.fr.md) | [Português](README.pt-BR.md)

> 若本翻译滞后于最新内容，请以[英文 README](../../README.md)为准。

**最轻量的编程智能体桌面应用。**
Yardlet 是一款原生 macOS 代理式开发环境（ADE）与编程代理多路复用器，在同一个按项目与任务组织的窗口中并行运行你已在使用的真实代理 CLI（Codex、Claude Code、OpenCode、Antigravity CLI 等）。每个代理都保留原有的代理循环、登录态与会话历史，默认不加 Hook、不套命令包装器，也不向代理的配置文件写入任何内容（参见[默认关闭的选项](#默认关闭的选项)）。

```sh
brew install --cask zzunkie/tap/yardlet
```

[下载 Mac 版（Apple 芯片）](https://dl.yardlet.app/readme/arm64) · [Intel（.dmg）](https://dl.yardlet.app/readme/x86_64) · [官网（yardlet.app）](https://yardlet.app/zh-Hans/) · [发布版本](https://github.com/zzunkie/yardlet/releases/latest)

[![观看 36 秒 Yardlet 演示（含音频）](../images/demo-cover.jpg)](https://yardlet.app/zh-Hans/?demo=1)

Yardlet 使用 Swift 和 SwiftUI 编写，并非 Web View 套壳。首次启动静置时内存占用为 53 MiB，十个任务同时流式输出时为 214 MiB，不包含各代理 CLI 自身开销（于 2026 年 11 月在运行 macOS 15.6 的 M1 Pro MacBook Pro 上使用 Yardlet 0.11.10 测得）。它不会取代这些代理，也不代理你的账号：它直接启动你已在使用的 CLI，沿用你现有的登录态。

用久了多个代理，大多数人最终都会想要一个自己的工作台。Yardlet 最初正是为了每天同时使用多个代理和多个账号而写，现在分享出来，给还没有趁手工具的人用。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/main-dark.png">
  <img alt="Yardlet 中的一个 Codex 任务：左侧为对话区域，右侧并行展示变更内容、Pull Request 检查、进度与设置" src="../images/main-light.png">
</picture>

## 主要功能

- **一个窗口容纳所有代理。** Codex、Claude Code、OpenCode、Cursor Agent、Antigravity CLI、Kimi Code、Grok Build、Kiro CLI、Pi 等共用同一套侧边栏、对话视图、输入框与审批卡片。控件位置固定不变，具体选项和数值直接来自对应代理自身。
- **会话留在代理自身目录。** Codex 直接使用常规的 `CODEX_HOME`，Claude Code 沿用自己的存储目录。在 Yardlet 里开启的会话可以直接在原版应用或 CLI 中继续，反之亦然。Yardlet 只维护自己的索引、草稿与阅读状态。
- **随时可以停用。** 默认情况下，Yardlet 不向各代理的配置文件写入任何内容，仅在启动时把自身工具传给该会话。退出或卸载 Yardlet 后，每个代理及其登录态和会话都原封不动，可直接在原版应用或 CLI 中继续使用（参见[卸载](#卸载)）。
- **多账号支持。** 同一服务商下可注册多个账号，启动新任务时优先选择仍有额度的账号。Yardlet 会展示各账号的会话限额与周限额，并按天、模型、项目和任务汇总 Mac 上各代理自身记录文件中的 Token 消耗（参见[Token 用量](../TOKEN_USAGE.md)）。
- **审查改动。** 对话旁直接展开上一轮的 Diff、文件恢复与会话分叉、通过你本地 `gh` 跟踪检查状态的 Pull Request 标签页、终端与文件面板。本地文件预览支持图片（含动图）、PDF 以及 macOS 支持的音视频；音视频默认暂停打开，离开预览时自动停止，视频按面板尺寸适配，不强行放大。
- **全代理共享连接器。** Gmail、Google Calendar 和 Google Drive 通过 Yardlet 在你 Mac 本地内置的 MCP 服务接入，GitHub、Slack 及数十项远程 MCP 服务只需登录一次即可连接。连接器配置一次即可供所有代理使用，也支持按任务单独关闭。
- **内置浏览器。** 内嵌 Chromium 面板，代理通过浏览器工具操控页面，你可以实时看到全过程。
- **iOS 模拟器、Android 模拟器与 Android 真机。** 侧边面板中的模拟器（Simulator）标签页可直接实时显示本机 Xcode 模拟器、Android SDK 模拟器或 `adb` 连接的手机画面，并接收点击、触控板与键盘输入，无需另开 Simulator.app 或模拟器窗口（参见[模拟器](../SIMULATOR.md)）。
- **个人代理。** 在编程任务旁直接与你现有的 ChatGPT 个人代理（dots）对话，支持草稿保存与原生文件预览。账号保留在对应的 Codex 运行时中，无需保持浏览器打开（当前限制参见[个人代理](../PERSONAL_AGENTS.md)）。
- **定时任务**在 Yardlet 运行期间按计划执行；会话工具支持一个任务读取其他任务、向其发消息或启动新任务。
- **操作另一台 Mac 上的任务。** 在**设置 › 远程（Settings › Remote）**中通过链接与另一台 Mac 上的 Yardlet 完成一次配对后，即可在独立窗口中（**文件 › 连接到 Mac…**）实时查看并操作那台 Mac 上的任务，支持局域网、Tailscale 或端到端加密中继。登录态与会话始终留在执行任务的 Mac 上。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/review-dark.png">
  <img alt="审查任务改动：文件 Diff 在对话旁边的面板中打开" src="../images/review-light.png">
</picture>

## 默认关闭的选项

以下选项会超出 Yardlet 默认的不介入边界，因此全部保持关闭，直到你主动开启；关闭后即撤销对应改动。

- **在 Antigravity 任务中立即发送（实验性）（Send now in Antigravity tasks (experimental)）**（设置 › 通用）：在 Antigravity 任务执行期间发送消息，消息会在下一步送达。开启期间，Yardlet 会在 `~/.gemini/config/plugins/` 下添加一个插件目录，`agy` 在所有对话（包括 Yardlet 之外）中都会读取它；关闭此选项会删除该目录，仅卸载 Yardlet 不会自动清理。
- **合盖时保持任务运行（Keep tasks working with the lid closed）**（设置 › 通用）：注册一个以 root 权限运行的辅助程序，在有任务执行时保持 Mac 合盖不休眠（参见[权限](#权限)）。卸载 Yardlet 前请先关闭此选项，否则删除应用后 macOS 仍会保留其后台项。

## 系统要求

- macOS 15 或更高版本，支持 Apple 芯片或 Intel 处理器。Intel 版本为新增支持，有一些单独的限制（参见[已知限制](#已知限制)）。
- 至少已安装并登录了一个代理 CLI，例如 `codex` 或 `claude`。Yardlet 直接使用 CLI 自身的登录态，绝不会从其他应用复制凭据。
- Windows（Preview）：x64 PC 上的 Windows 11。
- Linux 主机（Preview）：x86_64 或 aarch64 的 Linux，需要 glibc 2.35 或更高版本、libcurl 和 SQLite。目前还没有桌面应用，任务在 Mac 应用、Windows 应用或手机应用中操作。

## 安装

下载已公证的磁盘映像：[Apple 芯片（M1 及更新机型）](https://dl.yardlet.app/readme/arm64)或 [Intel Mac](https://dl.yardlet.app/readme/x86_64)（历史版本与校验和见 [Releases](https://github.com/zzunkie/yardlet/releases)）。打开映像并将 Yardlet 拖入“应用程序”文件夹。也可以通过 [Homebrew](https://github.com/zzunkie/homebrew-tap) 安装，它会自动匹配适合你 Mac 的版本：

```sh
brew install --cask zzunkie/tap/yardlet
```

无论用哪种方式安装，Yardlet 之后都会自动更新（参见[更新](#更新)）。

`main` 分支可能领先于最新正式版，因此本仓库介绍的部分功能可能尚未进入你当前安装的版本。可在 **Yardlet › 关于 Yardlet（About Yardlet）**查看已安装版本，并在 [Releases](https://github.com/zzunkie/yardlet/releases) 查看各版本包含的内容。

如需从源码构建，参见[开发](#开发)。

### Windows（Preview）

从 [Releases](https://github.com/zzunkie/yardlet/releases/latest) 下载 `YardletApp-win-Setup.exe`。它无需管理员权限，为当前 Windows 用户安装 Yardlet，之后会自动更新。同一页面上的 `YardletApp-win-Portable.zip` 无需安装：请将其全部解压到自己的文件夹，再打开其中的 `Yardlet.exe`。它同样会自动更新。Windows 应用的功能及与 Mac 的不同之处见 [docs/WINDOWS_APP.md](../WINDOWS_APP.md)。

### Linux 主机（Preview）

在 Linux 上，Yardlet 以无界面方式运行，目前还没有桌面应用：`yardlet host` 运行安装在服务器、虚拟机或常开电脑上的代理 CLI，你在 Mac 应用、Windows 应用或手机应用中处理它的任务。它无需 root，安装在你自己的账户下：

```sh
curl -fsSL https://github.com/zzunkie/yardlet/releases/latest/download/yardlet-host-install.sh | sh
yardlet host service install
yardlet host pair
```

`yardlet host service install` 让主机作为 systemd 用户服务持续运行，`yardlet host pair` 显示用于配对设备的二维码和链接。更新、卸载和其他命令见 [docs/LINUX_HOST.md](../LINUX_HOST.md)。

### 更新

Yardlet 通过 [Sparkle](https://sparkle-project.org) 自动更新。应用每天读取一次 `https://yardlet.app/appcast.xml`（Intel 版本读取 `appcast-x86_64.xml`，并更新至对应的 Intel 版本）；发现新版本后在后台下载，退出 Yardlet 时安装。点击 **Yardlet › 检查更新…（Check for Updates…）**可立即检查，并提供**安装并重新启动（Install and Relaunch）**。若有任务正在运行，Yardlet 会询问是等任务结束后再重新启动（Restart When Tasks Finish）、立即安装并重新启动（Install and Restart，可继续的任务会在重新启动后继续），还是取消；等待期间 Yardlet 菜单显示**等待更新（Waiting to Update）**，点击**取消更新（Cancel Update）**则留到下次退出时再安装。关闭**设置 › 通用 › 自动检查更新（Automatically check for updates）**后，Yardlet 不会主动请求更新，直到你手动检查。

更新包必须同时使用内置于 Yardlet 的发布密钥和相同的 Developer ID 签名才会安装，下载文件在打开前也会先用发布密钥校验。Sparkle 将配置保存在 Yardlet 自身的偏好设置中（以 `SU` 开头的键），下载文件存放在 `~/Library/Caches/com.zzunkie.yardlet/org.sparkle-project.Sparkle/`。它不会安装登录项、启动代理或系统辅助程序，安装程序仅在实际套用更新时运行。

### 卸载

退出 Yardlet 并移至废纸篓，或运行 `brew uninstall --cask zzunkie/tap/yardlet`。你的代理、登录态与会话均不受影响。

如果开启了**设置 › 通用 › 合盖时保持任务运行（Keep tasks working with the lid closed）**，删除应用前请先关闭，因为 macOS 会在删除应用后保留其后台项。关闭后便不会残留任何运行组件，你也可以在**系统设置 › 通用 › 登录项与扩展**中停用 Yardlet。如果开启了**在 Antigravity 任务中立即发送（实验性）**，也请一并关闭，以删除 `~/.gemini/config/plugins/` 下的插件目录。若需保留保存在 Yardlet 密码库里的密码，可先在**设置 › 密码（Settings › Passwords）**中点击**导出（Export）**：既可导出供 Yardlet 重新导入的加密备份，也可导出供其他密码管理器使用的 CSV 文件（通行密钥不会随导出带走）。

如需一并清除 Yardlet 自身的数据，请移除以下内容：

- `~/.yardlet`（任务列表、草稿、阅读状态）与 `~/Library/Application Support/Yardlet`（浏览器配置文件、暂存的更新包）。运行 `brew uninstall --zap --cask zzunkie/tap/yardlet` 会一并删除这两个目录及 Yardlet 的缓存与偏好设置。
- `~/Library/Logs/Yardlet`，其中存放着“隐私”一节提到的卡顿日志。
- 用户缓存目录中的 `Yardlet Agents`（可通过 `open "$(getconf DARWIN_USER_CACHE_DIR)"` 打开），即运行代理时所用的辅助程序副本。
- “钥匙串访问”（Keychain Access）中名称以 `Yardlet` 开头的条目（连接器登录凭据、手机远程配对、密码库），以及 `Chromium Safe Storage`（如果你本身不使用 Chromium）。
- **系统设置 › 隐私与安全性**中的 Yardlet 相关条目。

## 隐私

Yardlet 没有任何统计埋点：应用不收集也不发送使用数据，也没有服务器接收你的工作内容。任务元数据、草稿与阅读缓存保存在 `~/.yardlet` 下；代理会话留在各代理自身的存储目录里。

若你通过远程功能配对了手机或另一台 Mac 且设备不在同一局域网内，端到端加密消息会经由位于 `relay.yardlet.app` 的 Yardlet 中继转发，中继无法读取内容，也不存储任何消息（[relay/README.md](../../relay/README.md)）。Mac 也会同时尝试连接位于 `yardlet-relay-pages.pages.dev` 的同一中继（通常网络更近），采用先响应的一方。连接器登录凭据保存在 macOS 钥匙串中，连接器请求直接从你的 Mac 发往目标服务。代理通过连接器读到的内容，会按你本人的账号发往该代理的服务商。

每日更新检查向 `yardlet.app` 请求 appcast，User-Agent 中只携带 Yardlet 与 Sparkle 的版本号，不上报系统信息；更新包直接从 GitHub Releases 下载。服务器端只对原本就会到达服务器的请求做匿名计数：中继连接与推送次数、远程登录与已注册 Mac 数量、按 Yardlet 版本与架构区分的更新检查次数，以及通过 `dl.yardlet.app` 按链接与架构区分的下载次数。这些计数不含 IP 地址、设备信息、账号、房间或消息内容（[relay/README.md](../../relay/README.md#what-is-counted)）。你在应用内撰写并提交的反馈会以邮件形式私密发给 Yardlet 团队，随附窗口中明确列出的信息（应用版本与所在页面；问题报告另附 macOS 版本、代理与错误码）以及你选填的回复邮箱；中继仅负责转发，不保留副本也不存 IP 地址（[relay/README.md](../../relay/README.md#feedback)）。

当 Yardlet 主线程持续繁忙超过 250 ms 时，应用会把时间和调用栈（仅含函数名）写入 `~/Library/Logs/Yardlet/hangs.log`，历史轮转文件为 `hangs.1.log` 至 `hangs.4.log`，总大小限制在约 20 MB，绝不向外发送；执行 `defaults write com.zzunkie.yardlet Yardlet.debug.hangLog -bool NO` 可从下次启动起关闭该日志。完整细节见[隐私政策](https://yardlet.app/privacy.html)。

## 权限

Yardlet 未启用应用沙盒。它启动的代理以你的用户身份运行，与在终端中直接运行一致，并遵循各自原有的审批与沙盒设置。Yardlet 只在对应功能需要时请求以下权限，首次使用时由 macOS 弹窗询问：

- **摄像头与麦克风**：你在内置浏览器中授权的网站，或在终端里运行的程序。
- **蓝牙与 USB**：在内置浏览器中使用来自手机或平板的通行密钥，以及硬件安全密钥。
- **自动化（Apple Events）**：终端中请求控制其他应用的程序。
- **日历、提醒事项与通讯录**：你主动启用后，供 Apple 日历、提醒事项与通讯录连接器使用。
- **本地网络**：开启手机远程功能时，供手机在同一 Wi-Fi 下发现这台 Mac。

代理会以 **Yardlet Agents** 的身份请求权限。Yardlet 启动的代理（包括 Claude Code）以及为它们启动的本地 MCP 服务器，不会复用你授予 Yardlet 的权限，而是以 Yardlet Agents 身份申请，并面向命令拥有上述相同类别的访问能力。当代理首次需要某项权限（例如访问“桌面”上的项目文件夹）时，macOS 会弹窗提示，并在**系统设置 › 隐私与安全性**中把 Yardlet Agents 与 Yardlet 分开列出；即便代理 CLI 自行更新，已授予的权限也会保留。你在内置终端中运行的程序则以 Yardlet 身份请求权限，行为与系统自带的“终端”一致。

应用包内有四个在主进程之外执行工作的辅助组件：

- **浏览器宿主（The browser host）**在独立进程中运行内置 Chromium（CEF）浏览器，配置文件存放在 `~/Library/Application Support/Yardlet`。
- **`yardlet-mcp`** 是一个轻量级 stdio MCP 服务器，Yardlet 仅通过各代理的单次会话参数将其附加到所启动的会话中，从不改动代理配置文件。它通过本地套接字把代理对浏览器工具、连接器和会话工具的调用转发给正在运行的 Yardlet。
- **Yardlet Agents** 负责启动各个代理（见上文）。它从用户缓存目录的副本运行，运行前校验自身签名，只执行启动它的 Yardlet 所请求的命令。
- **合盖辅助程序（The lid helper）**仅在开启**设置 › 通用 › 合盖时保持任务运行**时运行（默认关闭）。它是一个以 root 身份运行的 launchd 守护进程，因为保持 Mac 合盖唤醒的系统设置需要 root 权限。它只在有任务执行时开启该设置，在任务结束、Yardlet 退出或崩溃以及每次 Mac 开机时恢复原状。关闭该选项即可注销此辅助程序。

## 已知限制

- Intel 版本为新增支持。目前仅在一台 Intel Mac 上实测过（配备 Intel UHD Graphics 630、运行 macOS 15.8 的 2018 款 Mac mini），可正常启动、流式运行任务并渲染内置浏览器；其他 Intel 显卡（Iris、AMD Radeon）以及 Intel 平台上的 macOS 26 尚未实机验证。CI 每晚以及在改动涉及应用包构建方式时，都会在 Intel macOS 15 和 26 上启动测试，但这些测试机只有虚拟 GPU，内置浏览器在其上经常尚未绘制便停止。如果你在 Intel Mac 上使用 Yardlet，欢迎告诉我们实际体验，尤其是遇到内置浏览器关闭或白屏时：请提交选择“Intel”的[问题报告](https://github.com/zzunkie/yardlet/issues/new?template=bug_report.yml)，或在 [Discussions](https://github.com/zzunkie/yardlet/discussions) 留言。
- 在 Intel Mac 上，内置浏览器无法播放 H.264 视频或 AAC 音频（如许多网站的 MP4 视频），但支持 WebM 视频（VP9、AV1）。原因是 Intel 版本采用 CEF 自带的 Chromium 构建，未包含这些编解码器；Apple 芯片版本则包含它们。
- 连接器、浏览器工具与会话工具目前支持 Codex、Claude Code 以及采用 ACP 的代理（OpenCode、Antigravity CLI、Kimi Code、Grok Build、Hermes、Kiro CLI）。Cursor Agent、Pi 和 Muse Code 目前无法为单次会话附加 MCP 服务器，因此它们的任务运行时不含这些工具。
- 定时任务仅在 Yardlet 打开时执行。应用关闭期间错过的任务，若在 7 天内重新打开 Yardlet 会补执行一次。单次续跑任务在目标任务忙碌时最多等待 24 小时，待其空闲后执行；周期性任务和手动触发会直接跳过忙碌中的任务。
- 内置浏览器无法使用保存在 iCloud 钥匙串中的通行密钥（[docs/BROWSER_HOST.md](../BROWSER_HOST.md)）。
- 个人代理有其自身的使用限制（[docs/PERSONAL_AGENTS.md](../PERSONAL_AGENTS.md)）。
- Yardlet 目前由个人维护，仅最新正式版接收修复更新（[SECURITY.md](../../SECURITY.md)）。

## 路线图与反馈

正在推进与后续计划的工作可在[路线图](https://github.com/users/zzunkie/projects/1)查看，每个版本的具体事项汇总在对应[里程碑](https://github.com/zzunkie/yardlet/milestones)中。报告缺陷或提建议请前往 [issues](https://github.com/zzunkie/yardlet/issues/new/choose)，提问讨论请前往 [Discussions](https://github.com/zzunkie/yardlet/discussions)，提交 Pull Request 请参阅 [CONTRIBUTING.md](../../CONTRIBUTING.md)。菜单中的**帮助 › 报告问题…（Help › Report a Problem…）**以及错误详情里的同名按钮会在浏览器中打开问题报告表单，自动填入 Yardlet、macOS 和代理 CLI 的版本号，并附上已剔除主目录路径、用户名和电子邮箱的错误信息。在你于 GitHub 提交表单之前，不会发送任何数据。**帮助 › 显示诊断日志（Help › Show Diagnostic Logs）**会打开 Yardlet 的日志文件夹，方便你自行挑选需要附加的文件。

## 许可证

采用 [MIT](../../LICENSE) 许可证。随附的第三方软件及标识列于 [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md)。所支持各代理的产品名称与徽标归其各自所有者所有；Yardlet 与它们无隶属或背书关系。

## 开发

构建需要 Xcode 27.1 或更高版本（Swift 6.4）；Xcode 26 无法编译 Yardlet。

```bash
swift build --build-system native
./scripts/test-fast.sh
swift run --build-system native NativeHarnessClient
```

默认构建系统还会编译 SwiftTerm 的 Metal 着色器，在未安装 Metal 工具链时会中断；加上 `--build-system native` 可绕过该依赖。`scripts/test-fast.sh` 会运行除渲染测试、QA 固件测试和性能测试之外的全部测试，与 CI 在每次涉及非文档改动的 Pull Request 上执行的范围一致；`scripts/test-fast.sh --excluded` 只运行上述被排除的测试（与 CI 每晚在 `main` 上执行的一致），`swift test --build-system native` 则运行全部测试。被排除的测试中有一项拖放测试需要读取 Yardlet 的任务类型，需在这台 Mac 上至少打开过一次 Yardlet 应用，Launch Services 才会知晓该类型。

如需在开发期间构建常规注册的 macOS 应用包：

```bash
./scripts/build-app.sh
open .build/Yardlet.app
```

如需从 Yardlet 内部更新已安装的应用（例如在 Yardlet 自身运行的一个开发 Yardlet 的任务中），可构建 release 应用包并暂存，随后点击 **Yardlet › 安装更新…（Install Update…）**。未配置 Sparkle feed 与密钥构建的应用包（参见[发布](#发布)）会显示此菜单项而非“检查更新…”，且不会发出任何网络更新请求：

```bash
./scripts/build-app.sh release && ./scripts/stage-update.sh
```

暂存步骤会校验应用包并将其复制到 `~/Library/Application Support/Yardlet/Updates/Pending`，绝不直接修改已安装的应用。点击“安装更新…”后会请求确认，通过常规退出流程关闭 Yardlet（若有运行中的任务会提示），随后由独立安装进程在应用退出后替换应用包，将旧版本保留在 `Updates/Previous` 中，并重新打开 Yardlet。任务、草稿与历史记录都在应用包之外，安装日志位于 `Updates/install.log`。

“安装更新…”仅支持升级或替换为相同构建号（`CFBundleVersion`）的构建：若暂存包的构建号低于已安装应用，在暂存、提示以及安装阶段都会被拒绝。如需回退到更早版本，请手动替换应用，上一版位于 `Updates/Previous`。有任务正在运行时，“安装更新…”还提供**任务完成后重启（Restart When Tasks Finish）**：Yardlet 会等所有任务及子代理空闲数秒，确认暂存包仍为所选版本后再通过同一退出流程安装；等待期间 Yardlet 菜单会显示状态，点击**取消更新（Cancel Update）**即可终止等待。

Yardlet 会主动提示已暂存的构建（类似 Claude 应用提示已下载的更新）：侧边栏底部账号按钮上方会出现**重启以更新（Restart to update）**，菜单栏菜单中的“退出”上方也会显示同一选项，点击两者都会打开“安装更新…”。应用会在窗口打开时、切回前台时以及每分钟检查一次，此时只核对暂存包属于 Yardlet、并非当前已安装版本且不早于当前版本；签名校验留到实际安装时执行。使用 Sparkle 更新的构建不会做这项检查。

应用包构建脚本使用 SwiftPM 的原生构建引擎以保持既有的资源布局。在默认采用 Swift Build 的工具链上，请用 `swift test --build-system native` 保持一致的构建流水线。可通过设置 `YARDLET_BUILD_SYSTEM` 覆盖构建脚本所使用的引擎。

针对小规模改动，`./scripts/test-fast.sh` 会运行除无窗口渲染、QA 固件与性能测试外的全部测试（编译完成后耗时约 3 分钟；完整测试套件串行执行约需 15 分钟）。它通过 `scripts/xctest-batches.py` 将 XCTest 用例按每批最多 64 个分组，每批在一个 `xctest` 进程中运行，同时并发 4 个进程，避免了 `swift test --parallel` 为每个测试单独起进程的开销。若某个测试导致进程崩溃，该测试记为失败，同批其余测试会在新进程中重跑。发布前请运行完整测试套件。

`scripts/test-fast.sh`、`scripts/build-app.sh`、`scripts/build-cef.sh` 以及性能基准脚本启动时会先等待本机所有工作副本共享的一把锁 `~/Library/Caches/yardlet-heavy-build.lock`，让同时发起的构建与测试按顺序轮流执行，避免并行争抢资源；除性能基准外，持锁期间均以低优先级运行（`scripts/heavy-lock.sh`）。CI 不会等待此锁。如需让你手动运行的构建一起排队，可按同样方式执行：
`nice -n 10 /usr/bin/lockf -t 21600 ~/Library/Caches/yardlet-heavy-build.lock swift build --build-system native`。

`./scripts/perf-bench/run.sh --build` 用于运行性能基准测试：在屏幕外的 QA 副本中执行整套应用的固定场景（启动、静置、流式输出、超长 Codex 历史、超长侧边栏、浏览器标签页），并运行测试套件中的基准用例，与同一台 Mac 上一次的结果对比。参见 [docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md)。

`./scripts/simulator-qa/run-check.sh` 会临时创建一个 iOS 模拟器、无窗口启动它来验证模拟器宿主（负责显示和操控 iOS 模拟器的辅助程序），并在结束后删除该模拟器（即便检查失败也会清理）。该脚本需要已安装 iOS 模拟器运行时的 Xcode，不影响其他已有模拟器。`./scripts/simulator-qa/run-panel-check.sh` 以同样方式在后台启动的应用 QA 副本中检查模拟器标签页，并通过该副本的 `yardlet-mcp` 调用代理的模拟器工具（参见 [docs/SIMULATOR.md](../SIMULATOR.md) 的“Checking it”一节）。`./scripts/simulator-qa/run-android-check.sh` 与 `./scripts/simulator-qa/run-android-panel-check.sh` 会在独立目录中创建临时 AVD 并在结束后删除，以此借助 Android 模拟器检查 Android 画面与模拟器标签页（面板检查还会通过 `adb connect` 模拟网络设备连接）；它们需要已安装系统镜像的 Android SDK，不影响其他模拟器、真机或现有 adb 服务。`./scripts/simulator-qa/run-android-install-check.sh` 会通过标签页向临时主目录真实安装 Android SDK 并在完成后删除（约 2.3 GB）；`./scripts/simulator-qa/run-android-device-check.sh <serial>` 会使用通过 USB 连接、亮屏且已解锁的真实手机检查标签页，且只会在手机上打开“设置”。

应用包内置窗口内浏览器（通过独立浏览器宿主进程运行的 Chromium Embedded Framework）。构建脚本会在 `~/Library/Caches/Yardlet/CEF/` 中查找与当前构建架构匹配的固定版本 CEF 分发包并校验哈希，缺失时停止并打印下载命令；设置 `YARDLET_DOWNLOAD_CEF=1` 可改为自动下载。调试版应用包可通过 `YARDLET_WITHOUT_CEF=1` 跳过 CEF 构建；`swift build`、`swift run` 和 `swift test` 均不依赖 CEF，会自动回退至 WebKit 预览。参见 [docs/BROWSER_HOST.md](../BROWSER_HOST.md)。

应用包还携带用于显示 Android 模拟器画面的 scrcpy 服务端：脚本在首次构建时将固定版本下载到 `~/Library/Caches/Yardlet/scrcpy/`，并在每次构建时校验其 SHA-256（参见 [docs/SIMULATOR.md](../SIMULATOR.md) 的“The screen”一节）。

默认按当前执行构建的 Mac 架构打包。`YARDLET_ARCHS=x86_64` 会搭配 Intel 版 CEF 为 Intel Mac 构建。`YARDLET_ARCHS="arm64 x86_64"` 会用 `lipo` 合并各个可执行文件生成通用应用包；由于每份 CEF 构建仅含单一架构，通用包需配合 `YARDLET_WITHOUT_CEF=1` 作为调试包构建。CI 会为两种架构分别构建 release 磁盘映像，在 Apple 芯片与 Intel 的 macOS 15 以及 Intel 的 macOS 26 上启动验证，并使用同架构的调试包打开浏览器面板（`.github/workflows/launch.yml`）：每晚在 `main` 分支自动运行，支持手动触发，并在改动涉及应用包构建方式的推送与 Pull Request 时触发。在 Intel 平台上，浏览器检查只作报告而不阻塞，因为 GitHub 的 Intel Mac 只有虚拟 GPU，Chromium 在其上往往无法开始渲染。

若较新的 SDK 新增了某个未标记为高于 macOS 15 的 API，应用会对其形成强链接，导致在缺少该符号的 macOS 15 版本上尚未进入 `main` 即崩溃。`./scripts/check-macos-symbols.sh <app> <SDK>` 可对照旧版 SDK 检查应用包从 macOS 导入的符号；CI 会对照 Xcode 16.0 的 macOS 15.0 SDK 检查，因为 CI 的 macOS 15 镜像运行的是最新的 15.x 版本。

### 手机应用

iPhone 应用位于 `Apps/iOS`，是一个 Xcode 工程，构建的是与 Mac 端远程功能相同的 `YardletRemote` 包目标。无论是否连接 Mac，构建与运行方法均见 [Apps/iOS/README.md](../../Apps/iOS/README.md)。

### 截图与演示视频

调试版构建内置了一套用于公开截图与视频录制的展示场景：包含虚构的英文项目、人物和账号，以及 Codex、Claude Code 和 OpenCode 任务和一个各项检查已通过的 Pull Request（`--ui-fixture=showcase`）。加上 `--ui-fixture-playback` 后会循环演示一轮完整流程供录制：在一个运行中的 Claude Code 任务旁，用尚有额度的账号启动一个 Codex 任务。`scripts/showcase/capture.sh <folder>` 会基于 `.build/Yardlet.app` 创建一个带有独立 Bundle Identifier 和临时主目录的 QA 副本，在浅色与深色模式下拍摄静态截图与循环视频，完成后将该副本移至废纸篓。运行该脚本需要屏幕保持解锁并授予“屏幕录制”权限；各场景与输出文件名见脚本头部注释。

### 签名与公证

macOS 构建通过 SDK 解析 SQLite 并链接 `/usr/lib/libsqlite3.dylib`，使 Developer ID 的库校验不依赖本地 Homebrew 软件包。

`build-app.sh` 默认继续使用 ad-hoc 签名。如需使用钥匙串中的证书身份签名（启用 Hardened Runtime，通过 `scripts/sign-app.sh` 按 `Packaging/Entitlements` 中各组件的权限配置由内向外逐层签名）再公证：

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/build-app.sh release
./scripts/notarize.sh --dry-run   # 仅执行本地检查，不向外部发送任何内容
./scripts/notarize.sh             # 提交、等待并装订票据：先处理应用本身，再处理 .build/Yardlet-<version>.dmg
```

- 每台 Mac 只需在终端保存一次公证凭据；`notarytool` 会提示输入 App 专用密码（appleid.apple.com › 登录与安全）并将其保存在登录钥匙串中，脚本本身绝不经手密码：
  `xcrun notarytool store-credentials yardlet-notary --apple-id <Apple ID email> --team-id <team>`。
  如需使用其他配置名称，可通过 `--keychain-profile <name>` 或 `YARDLET_NOTARY_PROFILE` 指定。
- `notarize.sh` 先检查每一个 Mach-O 文件是否具备 Developer ID 签名、安全时间戳、Hardened Runtime 且不含 `get-task-allow`，并确认凭据配置存在。随后将应用打包为 zip 提交公证并装订票据，再把装订后的应用与 `/Applications` 替身一同打包进磁盘映像（`--output <file.dmg>`），用应用证书为映像签名、提交公证并装订票据，最后对两者运行 `spctl` 校验。
- 权限配置（Entitlements）：Renderer 与 GPU 辅助进程需要 `cs.allow-jit`（与 Chrome 一致）；浏览器宿主需要蓝牙和 USB 以支持通行密钥；主应用需要蓝牙（用于其启动的宿主进程），以及 Apple Events、麦克风、摄像头、日历和通讯录权限（用于终端内运行的程序，macOS 会将这些请求归属到 Yardlet）；Yardlet Agents 则携带相同的隐私权限用于其启动的代理。每一项都在对应的 `Info.plist` 中配有用途说明文案。
- Yardlet Agents（`Contents/Helpers/Yardlet Agents.app`）使用 `<app identifier>.agents` 作为标识符签名。它通过本地套接字从启动它的 Yardlet 接收待执行程序及其参数、环境变量与工作目录。Yardlet 仅按 designated requirement 将这些信息交给运行该辅助程序自身代码的进程；当由团队证书签名时，该辅助程序也仅接受来自同一团队签名且标识符匹配的主应用的请求。无论代理自身签名如何，所有代理均通过此方式启动，且该辅助程序绝不执行在其自身命令行中指定的程序。不含该辅助程序的构建会把代理直接作为 Yardlet 的子进程启动。
- **设置 › 通用 › 合盖时保持任务运行**背后的合盖辅助程序（`Contents/Helpers/yardlet-lid-helper`，其 launchd 属性列表位于 `Contents/Library/LaunchDaemons`）以其标签 `<app identifier>.lid-helper` 作为标识符签名。应用与辅助程序仅在双方均由同一团队签名时才互相接受，且属性列表中的启动约束（`SpawnConstraint`，由 `sign-app.sh` 填入团队信息）确保 launchd 不会以 root 身份启动任何其他可执行文件。ad-hoc 签名构建没有团队标识，因此不包含该属性列表，也不提供此辅助程序。
- 模拟器宿主（`Contents/Helpers/Yardlet Simulator Host.app`）不带任何 entitlement，主应用也不启用 `disable-library-validation`：它在运行时动态加载由 Apple 签名的 Xcode `SimulatorKit` 与 `CoreSimulator`。Yardlet 在 macOS 隐私体系中将其作为独立责任主体启动，因此它不继承用户授予 Yardlet 的任何权限；当构建位于“桌面”、“文稿”或“下载”目录（开发构建常处于此）时，它会从临时目录中的副本启动，以避免触发 macOS 文件夹访问弹窗。该辅助程序从不调用 `AXIsProcessTrusted`，因此不会出现在“隐私与安全性”的“辅助功能”列表中。它启动时由 `sandbox-exec` 施加沙盒限制（`SimulatorHostSandbox`）：仅可读取自身应用包、Xcode、CoreSimulator 及模拟器运行时，仅可写入 Metal 着色器缓存，在 Apple 基础配置之外仅能访问 Yardlet 的画面端口，且无网络权限。
- 使用 Developer ID 身份签名时会自动附加安全时间戳（Apple 时间戳服务器）；其他身份（如用于本地检查的 Apple Development）默认不附加时间戳，除非设置 `YARDLET_SIGNING_TIMESTAMP=1`。只有 Developer ID 构建才能公证。
- `YARDLET_PROVISIONING_PROFILE=<path>` 会将 Developer ID 描述文件嵌入浏览器宿主（`Yardlet Browser Host.app/Contents/embedded.provisionprofile`）并授予对应权限。该描述文件必须对应 App ID `<team>.com.zzunkie.yardlet.browser-host`；主应用本身不需要描述文件。使用原始 CEF 构建时触控 ID 通行密钥处于关闭状态，因为其钥匙串访问组缺少团队 ID；设置 `YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1` 会为其写入签名团队的访问组（docs/BROWSER_HOST.md §7）。正式发布包同时包含这两项：`release.sh` 要求必须提供该描述文件。
- Developer ID 构建会将浏览器的 Cookie 密钥保存在登录钥匙串而非模拟钥匙串中，因此切换后内置浏览器中的网站需要重新登录一次。
- 一旦已安装的应用采用 Developer ID 签名，`stage-update.sh` 与“安装更新…”将只接受满足其 designated requirement（相同标识符、相同团队）的构建。请用同一证书身份构建更新包。
- `sign-app.sh` 会按照 Sparkle 针对 Developer ID 的文档要求，使用同一证书身份、Hardened Runtime 与安全时间戳由内向外签名 Sparkle 框架（依次为其 XPC 服务、`Autoupdate`、`Updater.app`，最后是框架本身）；公证检查会像检查其他所有 Mach-O 一样覆盖它们。

### 发布

`scripts/release.sh` 负责准备发布产物，不会自动对外发布：

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/release.sh \
  --appcast <yardlet-site checkout>/appcast.xml \
  --appcast-x86_64 <yardlet-site checkout>/appcast-x86_64.xml --notes notes.md
```

脚本会执行两次发布流程，分别面向 Apple 芯片与 Intel Mac。每次都会搭配对应架构的 CEF 构建生成该架构的 release 应用包，写入对应的 Sparkle feed（`YARDLET_SPARKLE_FEED_URL`，默认为 `https://yardlet.app/appcast.xml`，Intel 版本则在 `.xml` 前附加 `-x86_64`）与公钥，调用 `notarize.sh` 公证应用及其磁盘映像（`Yardlet-<version>.dmg` 以及 Intel 版的 `Yardlet-<version>-x86_64.dmg`），并运行 Sparkle 的 `generate_appcast`，用 EdDSA 密钥为映像签名，生成指向 GitHub release `v<version>` 下载链接的对应架构 appcast。

脚本随后会校验每个映像中的所有可执行文件均匹配目标架构、浏览器宿主包含描述文件与触控 ID 钥匙串访问组、且应用内置公钥能够验证该签名，然后打印发布步骤：创建包含两个映像的 GitHub release 草稿；运行“Check a release's disk images”工作流（`.github/workflows/release-check.yml`），在 macOS 15 与 26 上打开草稿映像并启动应用及其浏览器宿主；通过后发布草稿；将两份 appcast 发布至官网；以及更新 Homebrew cask 的两个哈希值。所有产物均输出在 `.build/release-<version>/arm64/` 与 `.build/release-<version>/x86_64/`。

- 请先在 `Packaging/Info.plist` 中递增 `CFBundleShortVersionString` 与 `CFBundleVersion` 并提交：Sparkle 依据 `CFBundleVersion` 排序更新。
- 先在该提交上运行性能基准测试，且所有性能预算均不得失败（参见 [docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md) 的“Before a release”一节）。
- EdDSA 密钥每位维护者只需生成一次：运行 `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account yardlet` 会在登录钥匙串中生成私钥并打印公钥，`release.sh` 会通过 `generate_keys --account yardlet -p` 读回该公钥（也可设置 `YARDLET_SPARKLE_PUBLIC_KEY`；如需使用其他账号名，请设置 `YARDLET_SPARKLE_ACCOUNT`）。请通过 `generate_keys --account yardlet -x <file>` 导出一份备份离线妥善保存，切勿提交到仓库。一旦丢失该密钥，已安装副本只能通过 Sparkle 的密钥轮换机制（新密钥配同一 Developer ID）接收更新。
- 仅当 `YARDLET_SPARKLE_FEED_URL` 与 `YARDLET_SPARKLE_PUBLIC_KEY` 同时设置时，`build-app.sh` 才会写入 `SUFeedURL` 与 `SUPublicEDKey`；`prepare-qa.sh` 生成的 QA 副本会移除这两项。
- `--skip-notarize` 可在本地演练流程（生成的映像切勿发布）；`--ed-key-file <file>` 支持使用密钥文件而非钥匙串签名。

做触控 ID QA 测试时，请在签名团队下注册显式 App ID `com.zzunkie.yardlet.browser-host`，并使用现有的 Developer ID Application 证书为其创建 **Developer ID** 描述文件。将下载的描述文件存放在仓库目录之外，例如 `~/Library/Developer/Yardlet/`，切勿提交。其团队和 `com.apple.application-identifier` 必须与签名身份及宿主匹配，有效期需在未来，且 `ProvisionsAllDevices` 必须为 `true`。该描述文件还必须授予修补后的 CEF 构建所使用的钥匙串访问组（`<team>.com.zzunkie.webauthn` 与 `…webauthn-uvk`，通常通过 `<team>.*` 授予）。当前 Apple Developer 门户中没有单独的 Keychain Sharing 复选框，请直接核验生成的描述文件内容，而不要启用无关能力。参见 Apple 的[钥匙串共享配置文档](https://developer.apple.com/documentation/xcode/configuring-keychain-sharing)。

请在独立的 worktree 中构建，然后使用相同的签名环境变量准备 QA 副本：

```bash
export YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)"
export YARDLET_PROVISIONING_PROFILE="$HOME/Library/Developer/Yardlet/Yardlet_Browser_Host_Developer_ID.provisionprofile"
export YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1
nice -n 10 ./scripts/build-app.sh debug
nice -n 10 ./scripts/browser-host-qa/prepare-qa.sh .build/Yardlet.app \
  .build/browser-host-qa/YardletPasskeyQA.app com.zzunkie.yardletqa.passkey
./scripts/browser-host-qa/qa-launch.sh .build/browser-host-qa/YardletPasskeyQA.app \
  "$PWD/.build/browser-host-qa/qa-home" "$PWD/.build/browser-host-qa/app.log" -- \
  --ui-fixture=conversation --ui-fixture-surface=browser --ui-fixture-browser-ignore-occlusion
```

提供描述文件时，`prepare-qa.sh` 会保留浏览器宿主原有的 App ID 以维持描述文件有效，而外层应用与其他辅助程序仍使用 QA 标识符。请通过 `qa-launch.sh` 配合独立的 QA 主目录及对话测试固件启动。Cookie 钥匙串保持模拟状态，但触控 ID QA 使用真实的钥匙串访问组并需要本人完成身份认证。请在 `webauthn.io` 等公开测试站点上使用平台认证器同时验证注册与认证流程。仅凭有效签名或检测到可用认证器，均不足以证明这两项流程成功。这并不会启用 iCloud 钥匙串通行密钥（docs/BROWSER_HOST.md §7）。

运行时路径按会话分别选择，本地索引恢复时不会提前启动任何代理运行时（harness）。

由 Yardlet 维护的任务元数据、草稿与阅读缓存存放在 `~/.yardlet` 下。新建任务使用各代理原有的会话存储。Codex 直接在原生 `CODEX_HOME`（通常为 `~/.codex`）下运行，因此同一个服务商会话 ID 既可在 Yardlet 中恢复，也可在原版 Codex 客户端中恢复。账号中心（Account Center）也使用同一目录；Yardlet 不会将凭据、设置或会话历史复制到其他主目录中。

此前创建的隔离式 Codex 任务会保留其已保存的作用域，并继续在 `~/.yardlet/harnesses/codex/home` 下恢复与分叉，不会被静默迁移或重新绑定到其他会话。从原生历史导入的会话保留其原始 ID；Yardlet 的侧边栏索引与本地 UI 状态与服务商存储保持分离。各任务的存储内容以及 Yardlet 读取范围参见[原生会话存储](../NATIVE_SESSION_STORAGE.md)。

可在**设置 › Harness 账号（Settings › Harness Accounts）**中注册额外的服务商账号。创建新任务时可按剩余额度选择账号；已保存的任务会保留其选定的 CLI 环境。支持的边界说明参见[服务商连接](../PROVIDER_CONNECTIONS.md)。

Claude 使用所选官方 CLI 自身的身份验证。如果 `claude auth status` 返回 `loggedIn: false`，请运行 `claude auth login`；客户端不会导入 Claude Desktop 的凭据或服务商 Token。若尚未保存显式的 Claude 运行时路径，客户端会优先选择 Claude Desktop 随附的最新可执行 CLI，其次才选用 PATH 中较旧的二进制文件；实际路径在新建会话面板中始终可见且可自由选择。
