## Summary
Briefly describe what this PR changes and why.

## Checklist
- [ ] Preserves `.nonactivatingPanel` / Stage Manager safety (`TabBarPanel`)
- [ ] Routes AppKit <-> AX coordinate math through `CoordinateConverter.swift`
- [ ] Uses sanctioned macOS APIs and official bundled CLIs only (no third-party `.app` patching, cookie/Keychain reading)
- [ ] `swift test` and `./scripts/build-app.sh` pass with zero errors and warnings
- [ ] Updated `CHANGELOG.md` for user-visible changes
