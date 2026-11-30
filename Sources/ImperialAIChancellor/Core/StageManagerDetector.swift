import Foundation

struct StageManagerState: Equatable, Sendable {
    let isEnabled: Bool
    let isStripAutoHidden: Bool
    let isDomainReadable: Bool

    init(isEnabled: Bool, isStripAutoHidden: Bool, isDomainReadable: Bool = true) {
        self.isEnabled = isEnabled
        self.isStripAutoHidden = isStripAutoHidden
        self.isDomainReadable = isDomainReadable
    }
}

@MainActor
enum StageManagerDetector {
    static func currentState() -> StageManagerState {
        guard let defaults = UserDefaults(suiteName: "com.apple.WindowManager") else {
            return StageManagerState(isEnabled: false, isStripAutoHidden: false, isDomainReadable: false)
        }
        let enabled = defaults.bool(forKey: "GloballyEnabled")
        let autoHide = defaults.bool(forKey: "AutoHide")
        return StageManagerState(isEnabled: enabled, isStripAutoHidden: autoHide, isDomainReadable: true)
    }

    static func shouldUseSafeMode(layoutMode: LayoutMode, state: StageManagerState) -> Bool {
        switch layoutMode {
        case .auto:
            return state.isEnabled || !state.isDomainReadable
        case .classic:
            return false
        case .stageManagerSafe:
            return true
        }
    }

    /// Reserves the left thumbnail strip margin only when Stage Manager is confirmed active (or explicitly forced)
    /// and its strip is not auto-hidden — avoids unnecessarily cropping width when WindowManager prefs are unreadable.
    static func shouldReserveLeftStrip(layoutMode: LayoutMode, state: StageManagerState) -> Bool {
        switch layoutMode {
        case .auto:
            return state.isDomainReadable && state.isEnabled && !state.isStripAutoHidden
        case .classic:
            return false
        case .stageManagerSafe:
            return !state.isStripAutoHidden
        }
    }
}
