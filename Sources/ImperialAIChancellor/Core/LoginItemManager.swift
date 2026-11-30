import Foundation
import ServiceManagement

/// Manages macOS Launch at Login via Apple's native `SMAppService.mainApp` API (macOS 13+).
@MainActor
enum LoginItemManager {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
