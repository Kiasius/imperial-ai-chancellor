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
1. Read `AGENTS.md`, `ARCHITECTURE.md`, and `CHANGELOG.md` before making changes.
2. Run `./scripts/run-tests.sh` and `./scripts/build-app.sh` (or `swift build`) after code changes and confirm zero errors and warnings.
3. Update `CHANGELOG.md` for user-visible changes and keep commits focused.
