<p align="center">
  <img src="./assets/BrandLogo.png" alt="Imperial AI Chancellor" width="88" height="88" />
</p>

<h1 align="center">Imperial AI Chancellor</h1>

<p align="center">
  原生 macOS 顶部悬浮标签栏，将本机已安装的 ChatGPT、Gemini、Claude 桌面应用整合进统一工作区，并在标签旁实时显示 5 小时与周限额双圆环。
</p>

<p align="center">
  <a href="./README.md">English</a> ·
  <a href="#自动窗口对齐">自动窗口对齐</a> ·
  <a href="#主要功能">主要功能</a> ·
  <a href="#安装与编译">安装与编译</a> ·
  <a href="./CONTRIBUTING.md">参与贡献</a>
</p>

<p align="center">
  <a href="https://github.com/Kiasius/imperial-ai-chancellor/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/Kiasius/imperial-ai-chancellor/ci.yml?branch=main&style=flat-square&label=CI" /></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B%20(26%2B%20液态玻璃)-111111?style=flat-square&logo=apple&logoColor=white" />
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white" />
  <img alt="物理内存" src="https://img.shields.io/badge/物理内存-~27--40%20MB-28CD72?style=flat-square" />
  <img alt="空闲 CPU" src="https://img.shields.io/badge/空闲%20CPU-0.0%25-28CD72?style=flat-square" />
  <img alt="MIT 协议" src="https://img.shields.io/badge/License-MIT-4285F4?style=flat-square" />
</p>

<p align="center">
  <img src="./docs/hero.png" alt="Imperial AI Chancellor 清透液态玻璃顶部标签栏与实时双圆环额度展示" width="100%" />
</p>

---

## 简介

多数多模型聚合客户端选择用 Electron 套壳网页版，但那样会失去官方 Mac 桌面端最核心的价值：原生交互体验、现有登录态、本地文件编码、MCP 扩展与控机能力。

**Imperial AI Chancellor** 不修改也不替换各家原生桌面端，而是通过 macOS 原生 AppKit 与 Accessibility API，在它们上方提供一条轻量级悬浮标签栏。切换标签时直接拉起并激活对应原生 App，自动统一窗口尺寸与位置，并在标签右侧展示实时额度圆环。

| | Electron 网页套壳 | 纯菜单栏额度工具 | Imperial AI Chancellor |
|---|---|---|---|
| 原生桌面端界面与官方更新 | 否（仅网页） | 不涉及 | 是 |
| 本地编码 / MCP / 控机能力 | 否 | 不涉及 | 完整保留 |
| 跨应用自动窗口对齐 | 单窗口内嵌 | 否 | 是（顶贴标签栏、底贴 Dock） |
| 5h & 周限额实时圆环 | 否 | 仅菜单栏 | 标签内实时显示 |
| API Key 或抓取 Cookie | 往往需要 | 部分需要 | 不需要（调用官方本地 CLI） |
| 实测内存 / 空闲 CPU | 500 MB - 1.5 GB | 40 - 80 MB | 冷启动约 27 MB、稳态约 40 MB / 本地空闲样本约 0.1% |

---

## 自动窗口对齐

在 macOS 上同时使用 ChatGPT、Gemini 和 Claude 时，三家应用默认窗口大小各不相同，切来切去经常需要反复拖边框，也容易被悬浮条盖住顶栏。Imperial AI Chancellor 自动接管了这部分布局工作：

- **三家统一画布尺寸**：切换标签时，自动将目标 AI 窗口调整到统一区域，顶边紧贴标签栏下方（保留 6pt 间距），底边贴齐 Dock 上沿（保留 4pt 间距），切换时画面稳定不跳动。
- **自动避让，不遮挡标题栏**：即使某个 AI 窗口原本被拉满全屏高度或手动拖到屏幕最顶边，程序也会自动将其顶边下压到标签栏之下，不会挡住各家顶部标题栏或模型选择按钮。
- **兼顾手动自由调整**：按住标签栏左侧握把可以带着下方 AI 窗口一起拖动；手动改变 AI 窗口大小或位置时，顶部标签栏也会自动重新吸附到窗口正上方。随时点击右侧对齐按钮可一键复原全画布，也可以在菜单栏关闭自动对齐改为自由窗口。
- **适配台前调度（Stage Manager）**：采用 `.accessory` 进程与 `.nonactivatingPanel`（`canBecomeKey = false`）设计，点击标签不抢焦点，不会与台前调度产生互踢。开启台前调度且左侧缩略图栏可见时，自动在左侧预留安全边距。

---

## 主要功能

- **液态玻璃材质（清透 / 标准可切换）**：使用 macOS 26+ SDK 编译并运行于 macOS 26+ 时启用原生 `NSGlassEffectView`（macOS 14-15 或 Xcode 16 SDK 构建自动回退为半透明 `NSVisualEffectView`），菜单栏支持在「清透液态玻璃」与更高对比度的「标准磨砂玻璃」之间实时切换，深色或复杂壁纸下文字同样清晰可读。
- **多桌面（Spaces）自动显隐**：监听系统空间切换并检测当前桌面屏幕上的窗口状态。滑到其他桌面、进入全屏视频或切去浏览器/微信时自动隐藏标签栏，切回 AI 所在桌面后自动恢复（点图钉可强制常驻）。
- **双圆环剩余额度与恢复倒计时**：
  - 环内居中显示剩余百分比，右侧并排显示 5 小时与周限额的恢复倒计时（如 `4h34m`、`3d20h`）。
  - **ChatGPT（Codex）**：通过 `ChatGPT.app` 内经 OpenAI 官方签名的 `codex` 二进制后台静默同步（执行前校验包内路径、Mach-O 签名与开发者 Team ID），不消耗模型 Token。
  - **Gemini（Antigravity）**：通过 `Gemini.app` 内经 Google 官方签名的 `agy` CLI（`--disable-slash-commands=false --print /usage --output-format json`，执行前校验签名与 Team ID）后台静默同步，命中内建 `/usage` 命令时不消耗模型 Token。
  - **Claude**：通过 Anthropic 官方签名的 Claude Code CLI（`claude -p /usage --output-format json`）后台静默同步；`/usage` 作为本地命令处理，不消耗模型 Token。执行前校验 Mach-O 签名与开发者 Team ID，在空的私有目录中运行，不加载用户 hooks、插件与 MCP 服务器，也不写入会话记录。未安装 CLI 时仍可通过辅助功能读取 Claude `Settings -> Usage` 页面。
  - **其他应用**：支持手动校准（5 小时与周限额），以及通过热加载的 `config/usage.json` 接入外部脚本。
- **上下文感知 `⌘1`-`⌘9` 与全局 `⌃⌥1`-`⌃⌥9` 快捷键**：仅在受管 AI 应用或内置 WebView 位于前台时接管 `⌘1`-`⌘9`（即使固定显示标签栏，切去 Safari、Chrome、Finder 或编辑器时也会自动释放；菜单栏可选开启全局模式）。同时提供随时可用的全局快捷键 `⌃⌥1`-`⌃⌥9` 切换标签，以及 `⌃⌥Space` 手动显隐标签栏。
- **自动发现、开机自启与中英文自适应**：首次启动扫描 `/Applications` 与 `~/Applications`，支持标准版 ChatGPT（`com.openai.chat`）与 Codex（`com.openai.codex`）并存识别，同时支持 Gemini / Antigravity、Claude、Perplexity、Poe、Grok，也支持点击 `+` 添加任意 `.app` 或内置 WebView 槽位；内置原生 `SMAppService` 登录自启动开关（含系统设置待批准引导），界面随系统语言自动切换简体中文与英文。
- **轻量纯原生实现**。纯 Swift 编写，零第三方依赖，无需安装 Xcode。本机 Apple Silicon 开启液态玻璃和 CLI 同步时，主进程冷启动的物理内存占用约 27 MB，稳态约 40 MB。稳态样本的 CPU 约为 0.1%，每秒空闲唤醒约 7 次。额度查询由短时子进程执行，峰值内存另计。

---

## 安装与编译

### 直接下载 Release
预编译 `.dmg` / `.zip` 适用于 Apple Silicon（`arm64`）Mac；Intel（`x86_64`）Mac 可直接按下方步骤从源码本地编译。

1. 从 [GitHub Releases](../../releases) 下载最新的 `.dmg` 或 `.zip`。
2. 将 `Imperial AI Chancellor.app` 拖入 `/Applications`。
3. 公开构建尚未经过 Apple 公证，首次打开前在终端移除一次隔离属性：
   ```bash
   xattr -cr "/Applications/Imperial AI Chancellor.app"
   open "/Applications/Imperial AI Chancellor.app"
   ```
4. 按提示在 `系统设置 -> 隐私与安全性 -> 辅助功能` 勾选一次权限，即可启用自动防遮挡和窗口对齐。

### 源码编译
需要 macOS 14+ 和 Apple Command Line Tools（`xcode-select --install`）：

```bash
git clone https://github.com/Kiasius/imperial-ai-chancellor.git
cd imperial-ai-chancellor

# 可选：生成一次本地签名证书，避免之后每次重编都要重新勾选辅助功能权限
./scripts/setup-signing-cert.sh

./scripts/build-app.sh
open "build/Imperial AI Chancellor.app"
```

### 开启后台 CLI 额度同步
- **ChatGPT（Codex）**：登录 `/Applications/ChatGPT.app`（`com.openai.codex`）后自动生效。
- **Gemini（Antigravity）**：在终端执行一次官方 CLI 登录：
  ```bash
  "/Applications/Gemini.app/Contents/Helpers/agy" acp --login
  ```
- **Claude（Claude Code）**：安装原生 [Claude Code](https://docs.claude.com/en/docs/claude-code/setup) CLI（识别 `~/.local/bin/claude`、`/opt/homebrew/bin/claude` 或 `/usr/local/bin/claude`），并在终端登录一次：
  ```bash
  claude auth login
  ```
  仅 Claude 订阅账户提供 5 小时与每周限额。

标签栏可见时，Codex 和 Gemini 每 3 分钟后台刷新一次，Claude 每 10 分钟刷新一次。已知的额度重置时间可以提前触发下次刷新。如需立即同步，点击额度圆环打开校准面板，再点击同步。

---

## 隐私、安全与免责声明

- **无遥测、无自建服务端**：程序本身不收集任何统计数据，也不连接自建服务器。开启额度同步时，由用户本机已登录的官方 CLI（`codex`、`agy`、`claude`）按各自厂商协议查询额度。
- **执行官方 CLI 前校验代码签名**。检查 Mach-O 签名和 OpenAI、Google、Anthropic 的开发者 Team ID。OpenAI 和 Google 的内置 CLI 还需确认解析符号链接后的程序仍位于厂商应用包内。
- **不记录按键、不窃取凭据**：不采集键盘输入、剪贴板、屏幕画面或聊天记录，不修改任何第三方 `.app`，不读取第三方钥匙串或浏览器 Cookie。闲置降频仅通过 `CGEventSource.secondsSinceLastEventType` 读取距上次键鼠活动的间隔秒数。
- **辅助功能权限范围**：主要用于将受管 AI 窗口对齐到标签栏下方（与 Rectangle、Magnet 使用相同的系统公开 API）；另外在 Claude 位于前台时，可选在内存中检查短 UI 标签（`<= 56` 字符，跳过文本输入框）以识别 `Settings -> Usage` 页面，扫描结果绝不落盘或外传。详见 [SECURITY.md](./SECURITY.md)。
- **第三方商标与无关联声明**：本项目为独立开源软件，与 OpenAI、Google、Anthropic、Perplexity、Quora/Poe、xAI、Apple 等公司无官方隶属、赞助或背书关系。仓库内不包含任何第三方应用图标（运行时从本机已安装应用读取）。CLI 额度查询仅代表用户本人调用其本机官方 CLI，可用性取决于各厂商接口政策与服务条款，详见 [NOTICE](./NOTICE)。

---

## 协议与品牌图标版权

- **源代码、脚本与文档**：Copyright © 2026 Keping Ruan (阮柯平)（亦名 Kiasius Reis），采用 [MIT License](./LICENSE) 开源。
- **品牌徽标与图标资产**（`assets/brand-logo-source.jpg`、`assets/BrandLogo.png`、`assets/AppIcon.icns`）：**Copyright © 2026 Keping Ruan (阮柯平). All rights reserved.** 排除在 MIT 协议之外，详见 [NOTICE](./NOTICE) 与 [assets/ASSETS_LICENSE.md](./assets/ASSETS_LICENSE.md)。Fork 或二次分发衍生版本请务必替换 `assets/` 中的图标文件。
