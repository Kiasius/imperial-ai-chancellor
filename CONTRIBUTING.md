# Contributing

Pull requests and issues are welcome.

## Project Conventions
1. Read [ARCHITECTURE.md](./ARCHITECTURE.md) before modifying window orchestration or panel behavior.
2. Keep the floating tab bar non-activating (`.nonactivatingPanel` in an `.accessory` app) so Stage Manager stays stable, and route all AppKit/AX rect math through `CoordinateConverter.swift`.
3. Keep the project buildable with standard SwiftPM (`./scripts/build-app.sh`) without requiring an `.xcodeproj`.
4. Brand assets in `assets/` are excluded from the MIT license (see [assets/ASSETS_LICENSE.md](./assets/ASSETS_LICENSE.md)). Do not reuse them in third-party forks.

## Local Development
Requires macOS 14+ and Apple Command Line Tools (`xcode-select --install`):

```bash
# Optional: create a local signing certificate so macOS preserves Accessibility permission across rebuilds
./scripts/setup-signing-cert.sh

./scripts/run-tests.sh
./scripts/build-app.sh
```

## Adding a New Quota Reader
1. Add `Sources/ImperialAIChancellor/Core/<Provider>QuotaReader.swift` following `CodexQuotaReader.swift` or `GeminiQuotaReader.swift`.
2. Use only official local CLIs, documented status hooks, or user-configured endpoints. Do not scrape or decrypt private third-party cookies or Keychain entries.
3. Return a `ProviderQuota` with `remainingPercent`, `resetAt`, `weeklyRemainingPercent`, `weeklyResetAt`, `source`, and `updatedAt`.
4. Wire it into `Core/WindowOrchestrator.swift`, `UI/QuotaEditorWindow.swift`, and `UI/TabBarView.swift`.
5. Run `./scripts/run-tests.sh` and `./scripts/build-app.sh` to verify tests pass and the release build has zero warnings.

## Packaging a Release
```bash
VERSION=0.6.0 ./scripts/package-release.sh
```
Generates stripped `.zip`, `.dmg`, and `SHA256SUMS.txt` artifacts in `dist/` (bundling `LICENSE`, `NOTICE`, and `ASSETS_LICENSE.md` inside `Contents/Resources/`). When `SIGNING_IDENTITY` and `NOTARY_PROFILE` are supplied, the script also signs with Hardened Runtime + timestamp, submits to Apple notarization, and staples the ticket automatically.
