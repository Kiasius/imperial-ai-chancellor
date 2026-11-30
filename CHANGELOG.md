# Changelog

All notable changes to Imperial AI Chancellor are documented in this file.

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
