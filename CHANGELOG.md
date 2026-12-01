# Changelog

All notable changes to Imperial AI Chancellor are documented in this file.

## v0.7.0 — 2026-12-01

### Added
- **Claude background quota sync (`Core/ClaudeQuotaReader.swift`, `Core/WindowOrchestrator.swift`)**: Claude now syncs its 5-hour and weekly rings like ChatGPT and Gemini, via the official Claude Code CLI (`claude -p /usage --output-format json`). `/usage` is answered as a local command (`num_turns: 0`), so it uses zero model tokens. Reset times are resolved in the time zone the CLI names. The CLI is verified as an Anthropic-signed Mach-O (Team ID `Q6L2SF6YDW`) before running, starts without user hooks, plugins or MCP servers, and saves no session. Sync backs off when the CLI is signed out or missing, and pauses for a day if `/usage` ever stops being local. The Claude Desktop `Settings -> Usage` scanner remains as a fallback and rests while CLI data is fresh.
- **Weekly window in the quota editor (`UI/QuotaEditorWindow.swift`, `Models/UsageQuota.swift`)**: The calibration panel can now set, change or clear the weekly percentage and reset time. Only the user's own edits to the weekly controls are saved, so saving a 5-hour edit never turns a live weekly value into a manual one.

### Fixed
- **Codex retry behaviour**: Signed-out and launch failures back off for 10 minutes. A missing CLI, an untrusted signature or an account without quota data backs off for 30 minutes. Manual sync remains available.
- **Quota sync edge cases**: Claude and Antigravity pause passive sync after a non-local result even if the CLI exits unsuccessfully. Partial Accessibility scans preserve the source and age of the untouched CLI window. Opening a weekly-only reading in the editor clears previously displayed short-window values.
- **CLI signature cache**: Checks parent bundle identity separately and reuses a successful executable check only while the resolved file's identity and change time match.
- **Tab tooltip for unsupported providers (`UI/TabBarView.swift`)**: Tabs with no quota sync (for example web slots) no longer show Claude's Settings → Usage hint.
- **Stale % after a manual edit (`Models/UsageQuota.swift`)**: Manual edits no longer advance `updatedAt`, which now records only the last live reading. Editing one window after the other live window has reset now shows `Syncing` for the reset window instead of its old percentage.
- **Editor Save converting live values (`UI/QuotaEditorWindow.swift`)**: The 5-hour controls now track user edits the same way the weekly ones do. Saving without touching them keeps a live 5-hour value live instead of storing a manual 100%.
- **Stuck tab switch (`Core/WindowOrchestrator.swift`)**: If a tab is removed, disabled or deselected while its app is still launching, the switch now ends cleanly. Before, window tracking and auto-hide stayed off until the next tab click.
- **CLI sync cancellation (`Core/WindowOrchestrator.swift`)**: Cancelling a Codex, Gemini or Claude sync (removing the tab or quitting) now reaches the reader running off the main thread, so its child process is stopped instead of running until its 20 s timeout.
- **Hardcoded provider IDs (`Core/QuotaInspector.swift`, `Core/WindowOrchestrator.swift`, `UI/TabBarView.swift`)**: The Accessibility usage scanners are now chosen by app bundle ID, so a Claude or Gemini tab added through `+` or renamed in `providers.json` still gets them (AGENTS.md §3.4).

### Changed
- **Lower sync cost (`Core/ClaudeQuotaReader.swift`, `Core/CodexQuotaReader.swift`, `Models/UsageQuota.swift`)**:
  - Claude's passive refresh runs every 10 minutes, still snapping to the next reset.
  - Each Claude probe runs with `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`: measured 0.4 s and 0.35 s CPU per run, down from 1.4 s and 0.55 s. The probe refuses to run if its private folder can't be created.
  - Codex keeps one private SQLite home in Application Support between syncs, instead of rebuilding one in a temp folder every run.
  - The Codex probe passes only login-location, locale and proxy settings, suppresses optional telemetry, updates, plugins and connector features, and disables remote-control startup on supported CLI versions. It uses only the account quota RPC after the handshake. In seven paired samples with the bundled CLI and an isolated signed-out profile, median time, CPU and peak RSS were essentially unchanged. The remote-control loop stopped appearing.
  - Gemini (`agy`) now runs from an isolated empty private probe folder with a minimal environment (measured 0.30 s CPU / 2.42 s real, down from 0.59 s CPU / 2.73 s real), caches its `ISO8601DateFormatter`s, enforces a 24-hour pause if `/usage` ever stops being handled as a zero-turn local command (`notLocalCommand`), and both Codex and Gemini spawn the symlink-resolved path returned by `BundleSecurityVerifier.verifiedVendorBundleExecutable`.
  - Reset-clock formatting reuses cached `DateFormatter`s.

## v0.6.0 — 2026-11-30

### Fixed
- **Configuration loss protection (`Models/AIProvider.swift`, `Core/WindowOrchestrator.swift`)**: `ConfigStore` now separates missing files from read/decode errors and propagates write errors. Syntax errors in `providers.json` no longer trigger fallback overwrites during menu toggles or tab edits.
- **Same-second manual quota protection (`Core/WindowOrchestrator.swift`)**: Background Codex and Antigravity CLI syncs now compare against an exact pre-request baseline snapshot instead of whole-second timestamps, preventing same-second manual edits or external script updates from being overwritten.
- **Manual hide persistence (`Core/WindowOrchestrator.swift`)**: Pressing `⌃⌥Space` to hide the tab bar while an AI app is active now keeps it hidden until you summon it again, select a tab, or switch apps/Spaces.
- **Dual-variant app separation (`Core/ProviderDiscovery.swift`, `Core/WindowOrchestrator.swift`)**: Side-by-side installs of sibling apps (such as ChatGPT and Codex) keep distinct primary identities, and foreground/running-app lookup uses two-pass matching (exact path / primary Bundle ID first, alternate Bundle IDs only as fallback).
- **Out-of-range Gemini fraction guard (`Core/GeminiQuotaReader.swift`)**: Validates `remaining_fraction` in `0.0...1.0` as `Double` before converting to `Int`, preventing malformed values from trapping the process.
- **Strict Claude date parsing (`Core/QuotaInspector.swift`)**: Non-leap-year `Feb 29` and invalid month/day strings return `nil` instead of rolling over to `Mar 1` or falling through to the same-day clock branch.
- **Manual short-window edit semantics (`Models/UsageQuota.swift`)**: Editing only the 5-hour quota manually now preserves the weekly window's live-CLI source (`weeklySource`) so expired weekly CLI quotas still display `Syncing` instead of a false `100%`.
- **Context-aware `⌘1`–`⌘9` when pinned (`Core/WindowOrchestrator.swift`)**: `⌘1`–`⌘9` now binds strictly when a managed AI app or WebView is frontmost (unless Global `⌘1`–`⌘9` is explicitly enabled), so pinning the tab bar no longer hijacks browser or editor tab shortcuts.
- **Window switching, Spaces, fullscreen, and multi-monitor dragging (`Core/WindowOrchestrator.swift`, `Core/AccessibilityHelper.swift`)**: Re-verifies target provider, frontmost app, and Stage Manager state across async launch/switch delays; matches WebView by exact `windowNumber` and native windows against on-screen `CGWindowList` frames; hides cleanly instead of overlapping native fullscreen or unclampable windows; selects target display from candidate rect before clamping vertical drags.
- **WebView lifecycle and URL validation (`UI/WebProviderWindow.swift`, `UI/AddProviderSheet.swift`)**: Tears down cached `WKWebView` instances when tabs are removed, disabled, or change URL; restricts external `target="_blank"` openings to explicit user link clicks on `http`/`https` URLs; rejects empty-host URLs (e.g. `https://`) and generates collision-free tab IDs.
- **Status hint cancellation race (`Core/WindowOrchestrator.swift`)**: Uses a single cancellable hint timer so an older toast never clears a newer status message.

### Changed
- **CLI security & robustness (`Core/BundleSecurityVerifier.swift`, `Core/CodexQuotaReader.swift`, `Core/GeminiQuotaReader.swift`)**: Verifies symlink-resolved bundle containment, strict Mach-O code signatures, and Apple Developer Team IDs (`OpenAI` / `Google`) before executing bundled CLIs; switches `agy` to monotonic deadlines, `1 MiB` output caps, tail-window auth checks, exit-status verification, and explicit `--disable-slash-commands=false`; separates Codex JSON-RPC header/error/result decoding and adds cancellation handling on exit or tab removal.
- **Launch at Login approval state (`Core/LoginItemManager.swift`, `AppMain.swift`)**: Distinguishes `SMAppService.Status.requiresApproval` in the menu bar with a direct shortcut to System Settings -> Login Items.
- **Lower idle wakeups & background overhead (`Core/WindowOrchestrator.swift`, `UI/TabBarView.swift`)**: Pauses `0.6s` tracking, `30s` clock/CLI, and `2s` Claude UI timers when not needed; reuses one `CGWindowList` snapshot per tick; caches provider CLI capabilities and resolved app paths; deduplicates `@Published` updates; narrows Claude AX traversal with early exit and miss backoff.
- **Release packaging & testing (`scripts/package-release.sh`, `scripts/build-app.sh`, `Tests/ImperialAIChancellorTests/`)**: Bundles `LICENSE`, `NOTICE`, and `ASSETS_LICENSE.md` inside public release `.app/Contents/Resources/`; validates `VERSION`, uses isolated `mktemp` staging, removes `__MACOSX` zip clutter, and adds optional `NOTARY_PROFILE` notarization hooks; expanded Swift Testing suite to 24 tests across 6 suites.

## v0.5.0 — 2026-11-30

### Added
- Auto-adaptive bilingual UI (`Core/L10n.swift`): menus, tooltips, quota labels, editor sheets, and status hints automatically follow macOS preferred language (English or Simplified Chinese).
- Native **Launch at Login** toggle in the menu bar backed by `SMAppService.mainApp` (`Core/LoginItemManager.swift`).
- Live-switchable **Tab Bar Glass Style** (`Clear Liquid Glass` vs. higher-contrast `Regular Glass`) persisted in `providers.json` and applied live on both macOS 26+ (`NSGlassEffectView`) and macOS 14–15 (`NSVisualEffectView`).
- Swift Testing unit test suite (`Tests/ImperialAIChancellorTests/`) covering `CoordinateConverter`, `QuotaInspector` (Gemini & Claude English/Chinese parsers and false-positive guards), `GeminiQuotaReader.parseUsageJSON`, `ProviderQuota` countdown/expiry logic, and backwards-compatible config decoding.
- GitHub Actions macOS CI workflow (`.github/workflows/ci.yml`), issue/PR templates (`.github/`), and `SECURITY.md`.

### Changed
- Improved text, badge, and quota ring legibility over dark or textured wallpapers in `UI/TabBarView.swift` while keeping Clear Liquid Glass as the default look.
- Guarded `NSGlassEffectView` compilation with `#if compiler(>=6.2)` alongside `#available(macOS 26.0, *)` so builds remain clean on macOS 15 / Xcode 16 toolchains as well as macOS 26+.
- Clarified Apple Silicon (`arm64`) prebuilt binary vs. Intel (`x86_64`) source build instructions in `README.md` and `README_CN.md`.

## v0.4.0 — 2026-11-30

### Added
- Background quota synchronization for **ChatGPT (Codex)** via the bundled `codex` App Server CLI (`Core/CodexQuotaReader.swift`) and **Gemini (Antigravity)** via the bundled `agy --print /usage --output-format json` CLI (`Core/GeminiQuotaReader.swift`), using zero model tokens.
- Dual circular progress rings (`QuotaRingView`) on each tab displaying 5-hour and weekly remaining percentages inside the ring with live reset countdowns alongside.
- First-launch native AI app auto-discovery (`Core/ProviderDiscovery.swift`), supporting both standard ChatGPT (`com.openai.chat`) and Codex (`com.openai.codex`), Gemini / Antigravity, Claude, Perplexity, Poe, and Grok, plus a menu bar rescan action.
- Public release packaging script (`scripts/package-release.sh`) generating stripped `.zip`, `.dmg`, and `SHA256SUMS.txt` artifacts.
- Local code-signing helper (`scripts/setup-signing-cert.sh`) so macOS Accessibility permissions persist across local rebuilds.

### Changed
- Reduced idle CPU to `0.0%` and physical memory footprint to `~27 MB` by caching downscaled icons (`UI/BrandAssets.swift`), pre-compiling regular expressions, lazy-initializing unused UI controllers, and gating background checks on recent user input (`CGEventSource.secondsSinceLastEventType`).
- Set passive background CLI quota refresh interval to 3 minutes (manual ring click refreshes immediately).
- Regenerated `assets/AppIcon.icns` and `assets/BrandLogo.png` in unified sRGB with full-bleed rounded clipping to eliminate edge color shift.

## v0.3.0 — 2026-11-30

### Added
- Native macOS 26+ Clear Liquid Glass tab bar (`NSGlassEffectView` with `.clear` style) and translucent fallback for macOS 14–15.
- Shared live-reloaded `config/usage.json` schema (`Models/UsageQuota.swift`) and quick calibration window (`UI/QuotaEditorWindow.swift`).
- Optional Accessibility reader for Claude's `Settings -> Usage` view (`Core/QuotaInspector.swift`).

## v0.2.0 — 2026-11-29

### Added
- Full Dock-to-TabBar window canvas alignment and automatic top-edge clamping (`ensureNoTopOverlap`) so the floating tab bar never covers active AI titlebars or model pickers.
- Context-aware `⌘1`–`⌘9` tab switching shortcuts (active when the AI workspace is visible, automatically released in unrelated apps).
- macOS Spaces auto-hide using `activeSpaceDidChangeNotification` and `CGWindowListCopyWindowInfo`.
- Automatic live reload of `config/providers.json` and single-instance replacement on launch.

## v0.1.0 — 2026-11-29

### Added
- Initial native macOS SwiftPM implementation with Stage-Manager-safe `.nonactivatingPanel` tab bar, `AXUIElement` window orchestration, `CoordinateConverter`, `StageManagerDetector`, global `⌃⌥Space` shortcut, and extensible native/WebView provider configuration.
