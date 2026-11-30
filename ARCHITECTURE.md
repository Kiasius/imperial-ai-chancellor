# Architecture — Imperial AI Chancellor

## Why Window Orchestration Instead of Window Embedding?
macOS WindowServer isolates each process's windows and does not permit true cross-process window reparenting (unlike Windows `SetParent` or X11 `XReparentWindow`).

To deliver a unified tabbed Mac app experience **while keeping 100% of each AI app's native UI, logins, and local coding/computer-control powers**, Imperial AI Chancellor uses a **Floating Top Tab Bar + Accessibility Window Orchestrator** architecture:

```text
┌──────────────────────────────────────────────────────────┐
│ [::] [ChatGPT ●] [Claude ●] [Gemini ●] [DeepSeek]  [+] ⚙ │  <-- Non-Activating NSPanel (Accessory App)
├──────────────────────────────────────────────────────────┤
│                                                          │
│        Real Native AI Desktop App Window                 │  <-- Positioned & resized via AXUIElement
│        (or Built-in WKWebView for Web-only AIs)          │      directly beneath the tab bar
│                                                          │
└──────────────────────────────────────────────────────────┘
```

## Stage Manager (台前调度) Compatibility Architecture
A naive floating window breaks under macOS Stage Manager because activating the tab bar causes Stage Manager to slide the active AI app into the left strip, and clicking the AI app slides the tab bar into the left strip.

We prevent this via four coordinated mechanisms:
1. **Accessory Activation Policy**: `NSApp.setActivationPolicy(.accessory)` keeps the orchestrator out of Stage Manager's app groups.
2. **Non-Activating Floating Panel**: `TabBarPanel` subclasses `NSPanel` with `.nonactivatingPanel`, `hidesOnDeactivate = false`, `level = .floating`, and `collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]`. Clicking tabs NEVER steals activation from the active AI app.
3. **Stage Manager Detection (`StageManagerDetector`)**: Reads `com.apple.WindowManager` (`GloballyEnabled` and `AutoHide`).
   - **Classic Mode (Stage Manager OFF)**: Instant tab switching, aligns active AI window pixel-perfectly under the tab bar, and hides inactive managed AI apps (`NSRunningApplication.hide()`).
   - **Stage Manager Safe Mode (Stage Manager ON)**: Reserves left-side strip margin when `AutoHide == false`, lets Stage Manager handle app-to-app switching natively without calling `hide()`, waits briefly (`~220ms`) for Stage Manager's transition to settle, and then aligns the active AI window cleanly under the tab bar.
4. **Context-Aware Auto-Visibility**: Listens to `NSWorkspace.didActivateApplicationNotification`. Unless pinned, the tab bar appears only when a managed AI app (or built-in WebView tab) is active, disappearing cleanly when you switch to unrelated apps.

## Hybrid Provider Slots
Every tab in `config/providers.json` is one of two kinds:
- `"nativeApp"`: Orchestrates a real installed macOS `.app` bundle (matched by `bundleId` / `appPath`).
- `"web"`: Hosts an integrated, persistent-session `WKWebView` window (ideal for AI services without an official Mac desktop app, such as DeepSeek).

## Coordinate System Rules
- **AppKit (`NSWindow`, `NSScreen`)**: Origin `(0, 0)` is bottom-left of the primary display; Y increases upward.
- **Accessibility (`AXUIElement`)**: Origin `(0, 0)` is top-left of the primary display (`NSScreen.screens[0]`); Y increases downward.
- `CoordinateConverter` handles all conversions between the two spaces.
