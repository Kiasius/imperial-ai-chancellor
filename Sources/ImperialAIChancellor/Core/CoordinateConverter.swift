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
        appKitToAX(rect, primaryScreenHeight: primaryScreenHeight)
    }

    static func axToAppKit(_ rect: CGRect) -> NSRect {
        axToAppKit(rect, primaryScreenHeight: primaryScreenHeight)
    }

    nonisolated static func appKitToAX(_ rect: NSRect, primaryScreenHeight primaryH: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryH - (rect.origin.y + rect.size.height),
            width: rect.size.width,
            height: rect.size.height
        )
    }

    nonisolated static func axToAppKit(_ rect: CGRect, primaryScreenHeight primaryH: CGFloat) -> NSRect {
        NSRect(
            x: rect.origin.x,
            y: primaryH - (rect.origin.y + rect.size.height),
            width: rect.size.width,
            height: rect.size.height
        )
    }
}
