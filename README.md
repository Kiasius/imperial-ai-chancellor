<p align="center">
  <img src="./assets/BrandLogo.png" alt="Imperial AI Chancellor" width="88" height="88" />
</p>

<h1 align="center">Imperial AI Chancellor</h1>

<p align="center">
  A native macOS floating tab bar that brings your desktop ChatGPT, Gemini, and Claude apps into one consistent workspace, with live 5-hour and weekly quota rings.
</p>

<p align="center">
  <a href="./README_CN.md">简体中文</a> ·
  <a href="#features">Features</a> ·
  <a href="#automatic-window-alignment">Window Alignment</a> ·
  <a href="#installation">Installation</a> ·
  <a href="./CONTRIBUTING.md">Contributing</a>
</p>

<p align="center">
  <a href="https://github.com/Kiasius/imperial-ai-chancellor/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/Kiasius/imperial-ai-chancellor/ci.yml?branch=main&style=flat-square&label=CI" /></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B%20(Liquid%20Glass%20on%2026%2B)-111111?style=flat-square&logo=apple&logoColor=white" />
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white" />
  <img alt="Memory" src="https://img.shields.io/badge/Memory-~27--40%20MB-28CD72?style=flat-square" />
  <img alt="Idle CPU" src="https://img.shields.io/badge/Idle%20CPU-0.0%25-28CD72?style=flat-square" />
  <img alt="MIT License" src="https://img.shields.io/badge/License-MIT-4285F4?style=flat-square" />
</p>

<p align="center">
  <img src="./docs/hero.png" alt="Imperial AI Chancellor floating Liquid Glass tab bar with live dual quota rings aligned above native Claude Desktop" width="100%" />
</p>

---

## Overview

Most multi-AI desktop tools wrap web versions inside Electron. Doing that gives up what makes the official macOS desktop apps useful in the first place: native UI performance, existing account sessions, local coding tools, MCP integrations, and computer control.

**Imperial AI Chancellor** takes a different approach. It leaves your native desktop apps untouched and adds a lightweight floating tab bar on top of them using standard macOS AppKit and Accessibility APIs. Switching tabs activates the real app, aligns its window cleanly into the same workspace geometry, and shows live quota rings right next to each tab.

| | Electron Web Wrappers | Menu-Bar Quota Apps | Imperial AI Chancellor |
|---|---|---|---|
| Native desktop UI & official updates | No (web only) | N/A | Yes |
| Local coding, MCP & computer control | No | N/A | Preserved |
| Automatic unified window alignment | Built into one window | No | Yes (Dock to tab bar) |
| Live 5h & weekly quota rings | No | Menu bar only | Inline on each tab |
| API keys or cookie scraping | Often required | Sometimes | None (local official CLIs) |
| Typical memory / idle CPU | 500 MB - 1.5 GB | 40 - 80 MB | ~27 MB at cold start, ~40 MB steady / ~0.1% idle in a local sample |

---

## Automatic Window Alignment

When you run ChatGPT, Gemini, and Claude side by side on macOS, each app opens with a different default size, drifts to a different position, or snaps underneath floating toolbars. Imperial AI Chancellor handles window geometry automatically:

- **Consistent canvas across all apps**: Switching tabs sizes the active AI window to the same clean frame, from just below the tab bar (6pt gap) down to the top edge of the Dock (4pt gap). No more resizing every time you switch models.
- **No covered titlebars or model pickers**: Even if an AI window is maximized or dragged to the top of the screen, its top edge is automatically clamped below the tab bar so the app's own header controls stay clickable.
- **Follows manual adjustments**: Drag the grip on the left side of the tab bar to move the tab bar and active AI window together. If you manually resize or reposition an AI window, the tab bar re-docks cleanly above it. Click the center-align button anytime to snap back to full canvas, or turn off auto-align in the menu bar if you prefer freeform sizing.
- **Stage Manager aware**: Runs as an `.accessory` app with a `.nonactivatingPanel` (`canBecomeKey = false`), so clicking tabs never steals focus or triggers Stage Manager window ping-pong. When Stage Manager is enabled with its left strip visible, the layout automatically leaves room on the left.

---

## Features

- **Liquid Glass tab bar (Clear / Regular)**: Uses native `NSGlassEffectView` when built with the macOS 26+ SDK and running on macOS 26+ (falling back to translucent `NSVisualEffectView` on macOS 14-15 or Xcode 16 SDK builds), with a menu bar switch between Clear Liquid Glass and higher-contrast Regular Glass for dark or busy wallpapers.
- **Space-aware auto-hide**: Listens to macOS Space switches and checks on-screen windows on the current desktop. The tab bar hides automatically when you swipe to another desktop, enter a fullscreen app, or switch to an unrelated app, and returns when you focus an AI app again (or press the pin icon to keep it visible).
- **Live dual-ring quota and reset countdowns**:
  - Each ring shows remaining percentage inside the circle with the 5-hour and weekly reset countdowns beside it (`4h34m`, `3d20h`, etc.).
  - **ChatGPT (Codex)**: Background sync via the official signed `codex` binary bundled inside `ChatGPT.app` (verified against OpenAI's Apple Developer Team ID before execution; zero model tokens).
  - **Gemini (Antigravity)**: Background sync via the official signed `agy` CLI (`--disable-slash-commands=false --print /usage --output-format json`) bundled inside `Gemini.app` (verified against Google's Apple Developer Team ID before execution; zero model tokens when handled as the built-in `/usage` slash command).
  - **Claude**: Background sync via the official Claude Code CLI (`claude -p /usage --output-format json`), which answers `/usage` as a local command with zero model tokens. The binary is verified against Anthropic's Apple Developer Team ID before execution, runs from an empty private folder without user hooks, plugins or MCP servers, and is never saved to session history. Without the CLI, Claude's `Settings -> Usage` view can still be read via Accessibility.
  - **Other apps**: Manual calibration (5-hour and weekly windows) and hot-reloaded `config/usage.json` for external scripts or CLIs.
- **Context-aware `⌘1`-`⌘9` and global `⌃⌥1`-`⌃⌥9` shortcuts**: `⌘1` through `⌘9` are bound only while a managed AI app or WebView is frontmost (even if the tab bar is pinned), releasing automatically in Safari, Chrome, Finder, and editors (global `⌘1`-`⌘9` is available as an opt-in menu toggle). `⌃⌥1`-`⌃⌥9` switch tabs globally at any time, and `⌃⌥Space` toggles the tab bar on/off without auto-reappearing in the same app context.
- **Automatic app discovery & Launch at Login**: On first launch, scans `/Applications` and `~/Applications` for installed AI apps, supporting side-by-side installs of standard ChatGPT (`com.openai.chat`) and Codex (`com.openai.codex`), Gemini / Antigravity, Claude, Perplexity, Poe, and Grok. Additional native `.app` bundles or web slots can be added via `+`. Supports native macOS Launch at Login (`SMAppService`, including System Settings approval guidance) and automatically matches English or Simplified Chinese to your system language.
- **Small footprint**: Pure Swift, with no third-party dependencies or Xcode project. Local Apple Silicon samples with Liquid Glass and CLI sync enabled showed about 27 MB of physical footprint at cold start and 40 MB at steady state. The steady-state sample showed about 0.1% CPU and 7 idle wakeups per second. These figures are for the app process. Quota probes run as short-lived child processes with separate memory peaks.

---

## Installation

### Download from Releases
Prebuilt `.dmg` and `.zip` packages target Apple Silicon (`arm64`) Macs. Intel (`x86_64`) users can build natively from source below.

1. Grab the latest `.dmg` or `.zip` from [GitHub Releases](../../releases).
2. Move `Imperial AI Chancellor.app` to `/Applications`.
3. Because public builds are not Apple-notarized, clear quarantine once before the first launch:
   ```bash
   xattr -cr "/Applications/Imperial AI Chancellor.app"
   open "/Applications/Imperial AI Chancellor.app"
   ```
4. Grant **Accessibility** permission in `System Settings -> Privacy & Security -> Accessibility` when prompted so window alignment can take effect.

### Build from Source
Requires macOS 14+ and Apple Command Line Tools (`xcode-select --install`):

```bash
git clone https://github.com/Kiasius/imperial-ai-chancellor.git
cd imperial-ai-chancellor

# Optional: create a local signing certificate once so macOS keeps Accessibility
# permission across future rebuilds
./scripts/setup-signing-cert.sh

./scripts/build-app.sh
open "build/Imperial AI Chancellor.app"
```

### Background Quota Sync Setup
- **ChatGPT (Codex)**: Works automatically once signed into `/Applications/ChatGPT.app` (`com.openai.codex`).
- **Gemini (Antigravity)**: Sign in once to the bundled official CLI:
  ```bash
  "/Applications/Gemini.app/Contents/Helpers/agy" acp --login
  ```
- **Claude (Claude Code)**: Install the native [Claude Code](https://docs.claude.com/en/docs/claude-code/setup) CLI (found at `~/.local/bin/claude`, `/opt/homebrew/bin/claude` or `/usr/local/bin/claude`) and sign in once:
  ```bash
  claude auth login
  ```
  Limits are reported for Claude subscription accounts only.

While the tab bar is visible, Codex and Gemini refresh every 3 minutes and Claude every 10 minutes. A known reset can bring the next refresh forward. To sync on demand, click a quota ring to open the calibration panel, then click the Sync button.

---

## Privacy, Security & Disclaimers

- **No telemetry or backend servers**: Imperial AI Chancellor has no analytics or external servers of its own. When quota sync is active, the official local vendor CLIs (`codex`, `agy`, `claude`) contact their respective vendor services using your existing local sign-in.
- **Signature verification before CLI execution**: The app checks Mach-O signatures and vendor Team IDs for OpenAI, Google and Anthropic. For bundled OpenAI and Google CLIs, it also checks that the resolved executable stays inside the vendor's app bundle.
- **No keylogging, cookie access, or data collection**: Never records keystrokes, clipboard contents, screenshots, or chat history, never modifies third-party `.app` bundles, and never reads third-party Keychain items or browser cookies. Idle gating uses `CGEventSource.secondsSinceLastEventType` only to check seconds elapsed since the last mouse/keyboard event.
- **Accessibility permission scope**: Used to align and resize managed AI windows beneath the tab bar (the same macOS API used by Rectangle and Magnet) and, optionally when Claude Desktop is frontmost, to inspect short UI labels (`<= 56` chars, skipping editable text inputs) in memory only to detect Claude's `Settings -> Usage` view. See [SECURITY.md](./SECURITY.md).
- **Trademarks & non-affiliation**: Independent open-source project, not affiliated with or endorsed by OpenAI, Google, Anthropic, Perplexity, Quora/Poe, xAI, or Apple. No third-party icons are distributed in this repo; app icons are loaded locally at runtime. CLI quota sync runs official local binaries on the user's behalf and depends on each vendor's CLI behavior and terms. See [NOTICE](./NOTICE).

---

## License & Brand Assets

- **Source code, scripts, and documentation**: Copyright © 2026 Keping Ruan (阮柯平) (also known as Kiasius Reis). Licensed under the [MIT License](./LICENSE).
- **Brand emblem and icons** (`assets/brand-logo-source.jpg`, `assets/BrandLogo.png`, `assets/AppIcon.icns`): **Copyright © 2026 Keping Ruan (阮柯平). All rights reserved.** Excluded from the MIT License; see [NOTICE](./NOTICE) and [assets/ASSETS_LICENSE.md](./assets/ASSETS_LICENSE.md). Forks and derivative distributions must replace the icon files in `assets/` with their own artwork.
