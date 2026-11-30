import AppKit
import Foundation

/// Caches the brand emblem and downscaled app icons so SwiftUI redraws never repeatedly
/// hit disk or decode multi-resolution 1024px `.icns` bitmaps.
@MainActor
enum BrandAssets {
    private static var cachedFullBrandImage: NSImage?
    private static var didLoadBrandImage = false
    private static var cachedTabBarLogo: NSImage?
    private static var cachedMenuBarIcon: NSImage?
    private static var cachedAppIcons: [String: NSImage] = [:]

    static func brandImage() -> NSImage? {
        if didLoadBrandImage {
            return cachedFullBrandImage
        }
        didLoadBrandImage = true

        let candidates: [URL?] = [
            Bundle.main.url(forResource: "BrandLogo", withExtension: "png"),
            (Bundle.main.object(forInfoDictionaryKey: "ImperialWorkspacePath") as? String)
                .map { URL(fileURLWithPath: $0).appendingPathComponent("assets/BrandLogo.png") },
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("assets/BrandLogo.png")
        ]

        for url in candidates.compactMap({ $0 }) {
            if let img = NSImage(contentsOf: url) {
                cachedFullBrandImage = img
                return img
            }
        }
        return nil
    }

    static func tabBarLogo() -> NSImage? {
        if let cachedTabBarLogo { return cachedTabBarLogo }
        guard let source = brandImage() else { return nil }
        let resized = downscale(source, to: NSSize(width: 22, height: 22))
        cachedTabBarLogo = resized
        return resized
    }

    static func menuBarIcon() -> NSImage? {
        if let cachedMenuBarIcon { return cachedMenuBarIcon }
        guard let source = brandImage() else { return nil }
        let resized = downscale(source, to: NSSize(width: 18, height: 18))
        resized.isTemplate = false
        cachedMenuBarIcon = resized
        return resized
    }

    /// Returns a cached 18x18pt (36x36px Retina) downscaled app icon instead of keeping full 1024px `.icns` reps.
    static func appIcon(forPath path: String) -> NSImage {
        if let cached = cachedAppIcons[path] {
            return cached
        }
        let raw = NSWorkspace.shared.icon(forFile: path)
        let small = downscale(raw, to: NSSize(width: 18, height: 18))
        cachedAppIcons[path] = small
        return small
    }

    private static func downscale(_ source: NSImage, to pointSize: NSSize) -> NSImage {
        let img = NSImage(size: pointSize)
        img.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(
            in: NSRect(origin: .zero, size: pointSize),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        img.unlockFocus()
        return img
    }
}
