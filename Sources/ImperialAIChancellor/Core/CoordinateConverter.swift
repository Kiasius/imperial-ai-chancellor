import AppKit
import Foundation

/// Converts rectangles between AppKit coordinate space (bottom-left origin, Y up)
/// and Accessibility / Quartz coordinate space (top-left origin of primary screen, Y down).
@MainActor
enum CoordinateConverter {
    static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 900
    }

    static func appKitToAX(_ rect: NSRect) -> CGRect {
        let primaryH = primaryScreenHeight
        return CGRect(
            x: rect.origin.x,
            y: primaryH - (rect.origin.y + rect.size.height),
            width: rect.size.width,
            height: rect.size.height
        )
    }

    static func axToAppKit(_ rect: CGRect) -> NSRect {
        let primaryH = primaryScreenHeight
        return NSRect(
            x: rect.origin.x,
            y: primaryH - (rect.origin.y + rect.size.height),
            width: rect.size.width,
            height: rect.size.height
        )
    }
}
