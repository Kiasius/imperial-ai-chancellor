import AppKit
import ApplicationServices
import Foundation

@MainActor
enum AccessibilityHelper {
    private static let attrPosition = "AXPosition" as CFString
    private static let attrSize = "AXSize" as CFString
    private static let attrWindows = "AXWindows" as CFString
    private static let attrFocusedWindow = "AXFocusedWindow" as CFString
    private static let attrMainWindow = "AXMainWindow" as CFString
    private static let attrRole = "AXRole" as CFString
    private static let attrSubrole = "AXSubrole" as CFString
    private static let attrMinimized = "AXMinimized" as CFString
    private static let attrFullScreen = "AXFullScreen" as CFString
    private static let actionRaise = "AXRaise" as CFString

    static func isTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Clears stale macOS TCC Accessibility hash entries (common after ad-hoc rebuilds)
    /// and immediately opens System Settings for a clean fresh grant.
    static func resetStalePermissionAndOpenSettings() {
        if let bundleId = Bundle.main.bundleIdentifier {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            proc.arguments = ["reset", "Accessibility", bundleId]
            try? proc.run()
            proc.waitUntilExit()
        }
        _ = isTrusted(prompt: true)
        openAccessibilitySettings()
    }

    static func isFullScreen(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, attrFullScreen, &value) == .success,
              let flag = value as? Bool else {
            return false
        }
        return flag
    }

    static func candidateWindows(for pid: pid_t) -> [AXUIElement] {
        let appElement = AXUIElementCreateApplication(pid)
        var ordered: [AXUIElement] = []

        func appendUnique(_ el: AXUIElement) {
            if !ordered.contains(where: { CFEqual($0, el) }) {
                ordered.append(el)
            }
        }

        if let focused = copyElement(appElement, attribute: attrFocusedWindow), isUsableWindow(focused) {
            appendUnique(focused)
        }
        if let main = copyElement(appElement, attribute: attrMainWindow), isUsableWindow(main) {
            appendUnique(main)
        }

        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, attrWindows, &windowsRef) == .success,
           let windows = windowsRef as? [AXUIElement] {
            let usable = windows
                .filter { isUsableWindow($0) }
                .sorted { windowArea($0) > windowArea($1) }
            for w in usable {
                appendUnique(w)
            }
        }
        return ordered
    }

    /// Selects a usable AX window whose geometry matches one of the current Space's on-screen
    /// `CGWindowList` frames (preventing accidental manipulation of off-Space windows).
    static func matchingWindow(for pid: pid_t, onScreenFrames: [NSRect]) -> AXUIElement? {
        guard !onScreenFrames.isEmpty else { return nil }
        let candidates = candidateWindows(for: pid)
        for window in candidates {
            guard let frame = getFrame(of: window) else { continue }
            if onScreenFrames.contains(where: { framesRoughlyMatch(frame, $0) }) {
                return window
            }
        }
        return nil
    }

    private static func framesRoughlyMatch(_ lhs: NSRect, _ rhs: NSRect, tolerance: CGFloat = 12) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= tolerance
            && abs(lhs.origin.y - rhs.origin.y) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    static func primaryWindow(for pid: pid_t) -> AXUIElement? {
        if let first = candidateWindows(for: pid).first {
            return first
        }
        let appElement = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(appElement, attrWindows, &windowsRef)
        guard status == .success, let windows = windowsRef as? [AXUIElement], !windows.isEmpty else {
            return nil
        }
        return windows.first
    }

    static func getFrame(of window: AXUIElement) -> NSRect? {
        guard let origin = getPoint(window, attribute: attrPosition),
              let size = getSize(window, attribute: attrSize) else {
            return nil
        }
        let axRect = CGRect(origin: origin, size: size)
        return CoordinateConverter.axToAppKit(axRect)
    }

    @discardableResult
    static func setFrame(_ appKitRect: NSRect, of window: AXUIElement) -> Bool {
        // Unminimize if needed
        var minimizedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, attrMinimized, &minimizedRef) == .success,
           let isMinimized = minimizedRef as? Bool, isMinimized {
            AXUIElementSetAttributeValue(window, attrMinimized, kCFBooleanFalse)
        }

        let axRect = CoordinateConverter.appKitToAX(appKitRect)
        var point = axRect.origin
        var size = axRect.size

        guard let posVal = AXValueCreate(.cgPoint, &point),
              let sizeVal = AXValueCreate(.cgSize, &size) else {
            return false
        }

        // 4-step AX pattern (pos -> size -> pos -> size) handles both growing upward
        // and shrinking/shifting downward cleanly across AppKit, SwiftUI, and Electron apps.
        let r1 = AXUIElementSetAttributeValue(window, attrPosition, posVal)
        let r2 = AXUIElementSetAttributeValue(window, attrSize, sizeVal)
        let r3 = AXUIElementSetAttributeValue(window, attrPosition, posVal)
        let r4 = AXUIElementSetAttributeValue(window, attrSize, sizeVal)
        return r1 == .success || r2 == .success || r3 == .success || r4 == .success
    }

    @discardableResult
    static func setOrigin(_ appKitTopLeftOrigin: CGPoint, currentSize: CGSize, of window: AXUIElement) -> Bool {
        let appKitRect = NSRect(
            x: appKitTopLeftOrigin.x,
            y: appKitTopLeftOrigin.y - currentSize.height,
            width: currentSize.width,
            height: currentSize.height
        )
        let axRect = CoordinateConverter.appKitToAX(appKitRect)
        var point = axRect.origin
        guard let posVal = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(window, attrPosition, posVal) == .success
    }

    static func raise(_ window: AXUIElement) {
        AXUIElementPerformAction(window, actionRaise)
    }

    // MARK: - Helpers

    private static func copyElement(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let unwrapped = value else {
            return nil
        }
        guard CFGetTypeID(unwrapped) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(unwrapped, to: AXUIElement.self)
    }

    private static func getPoint(_ element: AXUIElement, attribute: CFString) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let unwrapped = value,
              CFGetTypeID(unwrapped) == AXValueGetTypeID() else {
            return nil
        }
        let axVal = unsafeDowncast(unwrapped, to: AXValue.self)
        var pt = CGPoint.zero
        guard AXValueGetValue(axVal, .cgPoint, &pt) else { return nil }
        return pt
    }

    private static func getSize(_ element: AXUIElement, attribute: CFString) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let unwrapped = value,
              CFGetTypeID(unwrapped) == AXValueGetTypeID() else {
            return nil
        }
        let axVal = unsafeDowncast(unwrapped, to: AXValue.self)
        var size = CGSize.zero
        guard AXValueGetValue(axVal, .cgSize, &size) else { return nil }
        return size
    }

    private static func isUsableWindow(_ element: AXUIElement) -> Bool {
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, attrRole, &roleRef) == .success,
           let role = roleRef as? String, role != "AXWindow" {
            return false
        }

        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, attrSubrole, &subroleRef) == .success,
           let subrole = subroleRef as? String,
           subrole != "AXStandardWindow" && subrole != "AXDialog" && !subrole.isEmpty {
            return false
        }

        guard let size = getSize(element, attribute: attrSize) else { return false }
        return size.width >= 200 && size.height >= 140
    }

    private static func windowArea(_ element: AXUIElement) -> CGFloat {
        guard let size = getSize(element, attribute: attrSize) else { return 0 }
        return size.width * size.height
    }
}
