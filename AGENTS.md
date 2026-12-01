# Repository Guide (`AGENTS.md`)

Engineering guidelines and architecture invariants for contributors and coding assistants working on **Imperial AI Chancellor**.

## 1. Project Overview
Imperial AI Chancellor is a native macOS SwiftPM utility that orchestrates installed desktop AI applications (ChatGPT / Codex, Gemini / Antigravity, Claude, and user-added native or web providers) under a unified floating top tab bar, with live 5-hour and weekly quota rings.

## 2. Repository Map
- `config/providers.json` — Declarative provider registry (native `.app` or `web` slots).
- `config/usage.example.json` — Template for the live-reloaded `config/usage.json` quota schema (`remainingPercent`, `resetAt`, `weeklyRemainingPercent`, `weeklyResetAt`, `source`, `usageURL`).
- `Package.swift` — Swift Package Manager manifest (Swift 6, macOS 14+, no `.xcodeproj`).
- `Sources/ImperialAIChancellor/` — Swift + SwiftUI + AppKit source code:
  - `Models/` — Provider and quota models (`AIProvider.swift`, `UsageQuota.swift`).
  - `Core/` — Accessibility (`AXUIElement`), coordinate conversion, Stage Manager detection, localization (`L10n.swift`), Launch at Login (`LoginItemManager.swift`), provider auto-discovery, window orchestration, CLI quota readers, and global hotkeys.
  - `UI/` — Non-activating `NSPanel` tab bar, SwiftUI views, brand icon cache, quota editor, WebView slot, and Add Provider sheet.
- `Tests/ImperialAIChancellorTests/` — Swift Testing unit tests for coordinate math, quota parsers, and config models.
- `scripts/run-tests.sh` — Runs SwiftPM unit tests (works on both full Xcode and Command Line Tools-only setups).
- `scripts/build-app.sh` — Builds and signs local `build/Imperial AI Chancellor.app`.
- `scripts/package-release.sh` — Builds stripped public `.zip` / `.dmg` release artifacts in `dist/`.
- `ARCHITECTURE.md` — Technical details on WindowServer, Accessibility coordinates, and Stage Manager handling.
- `CHANGELOG.md` — Versioned release history.
- `HANDOFF.md` — Local, gitignored, newest-first log of each AI agent's session (what changed, how it was verified, open follow-ups). This is how ChatGPT/Codex, Gemini/Antigravity and Claude hand work to each other.

### Quota sources (one reader per vendor, all zero model tokens)
| Tab | Reader | How | `source` value |
|---|---|---|---|
| ChatGPT / Codex | `Core/CodexQuotaReader.swift` | Bundled `codex app-server` JSON-RPC `account/rateLimits/read` | `codex_live` |
| Gemini / Antigravity | `Core/GeminiQuotaReader.swift` | Bundled `agy --print /usage --output-format json` | `agy_cli` |
| Claude | `Core/ClaudeQuotaReader.swift` | Standalone Claude Code CLI `claude -p /usage --output-format json` (local command, `num_turns: 0`) | `claude_cli` |
| Claude (fallback) | `Core/QuotaInspector.swift` | Accessibility read of Claude Desktop `Settings -> Usage` | `ax_live` |

Every CLI is checked against its vendor's Apple Team ID before it runs (`Core/BundleSecurityVerifier.swift`). Background refresh runs every 3 min for Codex and Gemini, and every 10 min for Claude, while the tab bar is visible. All three snap to the next reset time.

## 3. Engineering Invariants
1. **Stage Manager Safety**:
   - The tab bar MUST stay a `.nonactivatingPanel` (`canBecomeKey = false`) inside an `.accessory` app with `collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]`.
   - Never convert the tab bar into an activating `NSWindow`, and respect `StageManagerDetector`.
2. **Coordinate Hygiene**:
   - AppKit uses bottom-left origin; Accessibility (`AXUIElement`) uses top-left origin relative to `NSScreen.screens.first`. Always convert through `CoordinateConverter.swift`.
3. **Pure SwiftPM Build**:
   - Keep the repo buildable via `swift build` and `./scripts/build-app.sh` using only macOS Command Line Tools.
4. **Provider Extensibility**:
   - New providers should be configurable via `config/providers.json` or the in-app `+` picker without hardcoding provider names in window orchestration logic.
5. **Sanctioned APIs Only**:
   - Never inject code into or patch third-party `.app` bundles, and never read or decrypt private third-party cookies or Keychain entries.
6. **Brand Asset Copyright**:
   - Files in `assets/` are excluded from the MIT license (see `NOTICE` and `assets/ASSETS_LICENSE.md`).

## 4. Verification Workflow
1. Read `AGENTS.md`, `ARCHITECTURE.md`, `CHANGELOG.md`, and the newest entries at the top of `HANDOFF.md` before making changes. HANDOFF lists other agents' unfinished work and known defects.
2. Run `./scripts/run-tests.sh` and `./scripts/build-app.sh` (or `swift build`) after code changes and confirm zero errors and warnings. `build-app.sh` must sign with the `Imperial AI Chancellor Local Dev` certificate. Check with `codesign -dv -r - "build/Imperial AI Chancellor.app" 2>&1 | grep "designated =>"`, which must show a certificate-anchored requirement (`certificate root = H"…"` rather than ad-hoc `cdhash`). If a sandboxed shell cannot reach the keychain, the script keeps the previously signed app, so say that the running app was not updated.
3. Update `CHANGELOG.md` for user-visible changes and keep commits focused. Never add `Co-Authored-By:` or AI attribution trailers to commit messages.
4. Add an entry to the top of `HANDOFF.md` (below the header): `## YYYY-MM-DD — <title> (<agent name>)`, followed by what changed, how it was verified (tests, build, live check), and what is still open. Do this even when the session only reviewed or investigated, so the next agent can pick up where you left off.
