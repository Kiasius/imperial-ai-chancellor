import Foundation

struct StageManagerState: Equatable, Sendable {
    let isEnabled: Bool
    let isStripAutoHidden: Bool
}

@MainActor
enum StageManagerDetector {
    static func currentState() -> StageManagerState {
        let defaults = UserDefaults(suiteName: "com.apple.WindowManager")
        let enabled = defaults?.bool(forKey: "GloballyEnabled") ?? false
        let autoHide = defaults?.bool(forKey: "AutoHide") ?? false
        return StageManagerState(isEnabled: enabled, isStripAutoHidden: autoHide)
    }

    static func shouldUseSafeMode(layoutMode: LayoutMode, state: StageManagerState) -> Bool {
        switch layoutMode {
        case .auto:
            return state.isEnabled
        case .classic:
            return false
        case .stageManagerSafe:
            return true
        }
    }
}
