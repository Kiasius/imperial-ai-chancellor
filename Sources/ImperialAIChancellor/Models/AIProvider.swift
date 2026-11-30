import AppKit
import Foundation
import SwiftUI

enum ProviderKind: String, Codable, Sendable {
    case nativeApp
    case web
}

enum LayoutMode: String, Codable, CaseIterable, Sendable {
    case auto
    case classic
    case stageManagerSafe

    var displayName: String {
        switch self {
        case .auto:
            return L10n.t("自动适配 (推荐)", "Auto (Recommended)")
        case .classic:
            return L10n.t("经典贴合模式", "Classic Docking Mode")
        case .stageManagerSafe:
            return L10n.t("台前调度安全模式", "Stage Manager Safe Mode")
        }
    }
}

enum GlassStyle: String, Codable, CaseIterable, Sendable {
    case clear
    case regular

    var displayName: String {
        switch self {
        case .clear:
            return L10n.t("清透液态玻璃 (Clear)", "Clear Liquid Glass")
        case .regular:
            return L10n.t("标准磨砂玻璃 (更清晰)", "Regular Glass (Higher Contrast)")
        }
    }
}

struct ChancellorSettings: Codable, Equatable, Sendable {
    var layoutMode: LayoutMode
    var glassStyle: GlassStyle
    var autoHideWhenUnrelatedAppActive: Bool
    var autoAlignWindows: Bool
    var globalCommandShortcuts: Bool
    var tabBarHeight: Double
    var stageManagerLeftMargin: Double

    static let `default` = ChancellorSettings(
        layoutMode: .auto,
        glassStyle: .clear,
        autoHideWhenUnrelatedAppActive: true,
        autoAlignWindows: true,
        globalCommandShortcuts: false,
        tabBarHeight: 42,
        stageManagerLeftMargin: 176
    )

    init(
        layoutMode: LayoutMode,
        glassStyle: GlassStyle = .clear,
        autoHideWhenUnrelatedAppActive: Bool,
        autoAlignWindows: Bool,
        globalCommandShortcuts: Bool = false,
        tabBarHeight: Double,
        stageManagerLeftMargin: Double
    ) {
        self.layoutMode = layoutMode
        self.glassStyle = glassStyle
        self.autoHideWhenUnrelatedAppActive = autoHideWhenUnrelatedAppActive
        self.autoAlignWindows = autoAlignWindows
        self.globalCommandShortcuts = globalCommandShortcuts
        self.tabBarHeight = tabBarHeight
        self.stageManagerLeftMargin = stageManagerLeftMargin
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        layoutMode = try c.decodeIfPresent(LayoutMode.self, forKey: .layoutMode) ?? .auto
        glassStyle = try c.decodeIfPresent(GlassStyle.self, forKey: .glassStyle) ?? .clear
        autoHideWhenUnrelatedAppActive = try c.decodeIfPresent(Bool.self, forKey: .autoHideWhenUnrelatedAppActive) ?? true
        autoAlignWindows = try c.decodeIfPresent(Bool.self, forKey: .autoAlignWindows) ?? true
        globalCommandShortcuts = try c.decodeIfPresent(Bool.self, forKey: .globalCommandShortcuts) ?? false
        tabBarHeight = try c.decodeIfPresent(Double.self, forKey: .tabBarHeight) ?? 42
        stageManagerLeftMargin = try c.decodeIfPresent(Double.self, forKey: .stageManagerLeftMargin) ?? 176
    }
}

struct AIProvider: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var kind: ProviderKind
    var bundleId: String?
    var alternateBundleIds: [String]?
    var appPath: String?
    var url: String?
    var accentHex: String?
    var enabled: Bool

    var accentColor: Color {
        Color(hex: accentHex ?? "#6E7BFF")
    }

    var allBundleIds: [String] {
        var ids: [String] = []
        if let bundleId, !bundleId.isEmpty { ids.append(bundleId) }
        if let alternateBundleIds {
            for bid in alternateBundleIds where !bid.isEmpty && !ids.contains(bid) {
                ids.append(bid)
            }
        }
        return ids
    }

    var resolvedAppURL: URL? {
        guard kind == .nativeApp else { return nil }
        if let appPath, FileManager.default.fileExists(atPath: appPath) {
            return URL(fileURLWithPath: appPath)
        }
        for bid in allBundleIds {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                return url
            }
        }
        return nil
    }

    var resolvedBundleId: String? {
        if let url = resolvedAppURL, let bid = Bundle(url: url)?.bundleIdentifier {
            return bid
        }
        return bundleId
    }

    /// Exact-identity match: primary bundle ID, configured `appPath`, or resolved bundle URL
    /// (excludes `alternateBundleIds` so two installed variants never steal each other's tab).
    func matchesExact(runningApp: NSRunningApplication) -> Bool {
        guard kind == .nativeApp else { return false }
        if let appPath,
           runningApp.bundleURL?.standardizedFileURL == URL(fileURLWithPath: appPath).standardizedFileURL {
            return true
        }
        if let bundleId, !bundleId.isEmpty, runningApp.bundleIdentifier == bundleId {
            return true
        }
        if let resolved = resolvedAppURL,
           runningApp.bundleURL?.standardizedFileURL == resolved.standardizedFileURL {
            return true
        }
        return false
    }

    /// Fallback match against `alternateBundleIds` (used only when no enabled tab claimed the app via exact match).
    func matchesAlternate(runningApp: NSRunningApplication) -> Bool {
        guard kind == .nativeApp, let alternateBundleIds, !alternateBundleIds.isEmpty,
              let bid = runningApp.bundleIdentifier else {
            return false
        }
        return alternateBundleIds.contains(bid)
    }

    func matches(runningApp: NSRunningApplication) -> Bool {
        matchesExact(runningApp: runningApp) || matchesAlternate(runningApp: runningApp)
    }

    var isInstalled: Bool {
        switch kind {
        case .nativeApp:
            return resolvedAppURL != nil
        case .web:
            return url != nil && !(url?.isEmpty ?? true)
        }
    }
}

struct ChancellorConfig: Codable, Equatable, Sendable {
    var version: Int
    var settings: ChancellorSettings
    var providers: [AIProvider]

    static let fallback = ChancellorConfig(
        version: 1,
        settings: .default,
        providers: [
            AIProvider(
                id: "chatgpt",
                name: "ChatGPT",
                kind: .nativeApp,
                bundleId: "com.openai.codex",
                alternateBundleIds: ["com.openai.chat"],
                appPath: "/Applications/ChatGPT.app",
                url: nil,
                accentHex: "#10A37F",
                enabled: true
            ),
            AIProvider(
                id: "gemini",
                name: "Gemini",
                kind: .nativeApp,
                bundleId: "com.google.GeminiMacOS",
                alternateBundleIds: ["com.google.antigravity"],
                appPath: "/Applications/Gemini.app",
                url: nil,
                accentHex: "#4285F4",
                enabled: true
            ),
            AIProvider(
                id: "claude",
                name: "Claude",
                kind: .nativeApp,
                bundleId: "com.anthropic.claudefordesktop",
                alternateBundleIds: nil,
                appPath: "/Applications/Claude.app",
                url: nil,
                accentHex: "#D97757",
                enabled: true
            )
        ]
    )
}

enum ConfigLoadResult {
    case loaded(ChancellorConfig)
    case missingFile
    case failed(Error)
}

@MainActor
final class ConfigStore {
    let configURL: URL

    init(configURL: URL? = nil) {
        self.configURL = configURL ?? Self.resolveConfigURL()
    }

    static func resolveConfigURL() -> URL {
        let fm = FileManager.default

        // 1. Prefer the collaborative workspace's config/providers.json when running a local repo build.
        if let workspacePath = Bundle.main.object(forInfoDictionaryKey: "ImperialWorkspacePath") as? String,
           !workspacePath.isEmpty {
            let workspaceConfig = URL(fileURLWithPath: workspacePath)
                .appendingPathComponent("config/providers.json")
            if fm.fileExists(atPath: workspaceConfig.path) {
                return workspaceConfig
            }
        }

        // 2. When launched from `swift run` in repo root.
        let cwdConfig = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent("config/providers.json")
        if fm.fileExists(atPath: cwdConfig.path) {
            return cwdConfig
        }

        // 3. Standard user location for public GitHub Release builds (auto-discovers installed AI apps on first launch).
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ImperialAIChancellor", isDirectory: true)
        try? fm.createDirectory(at: appSupport, withIntermediateDirectories: true)
        return appSupport.appendingPathComponent("providers.json")
    }

    /// Distinguishes missing file from read/decode errors so corrupt edits are never overwritten.
    func loadResult() -> ConfigLoadResult {
        do {
            let data = try Data(contentsOf: configURL)
            let decoded = try JSONDecoder().decode(ChancellorConfig.self, from: data)
            return .loaded(decoded)
        } catch CocoaError.fileReadNoSuchFile {
            return .missingFile
        } catch {
            if !FileManager.default.fileExists(atPath: configURL.path) {
                return .missingFile
            }
            return .failed(error)
        }
    }

    /// Loads config or initializes a fresh auto-discovered config ONLY when the file does not exist yet.
    /// Never overwrites an existing unreadable or syntactically invalid file.
    func loadOrInitialize() -> (config: ChancellorConfig, error: Error?) {
        switch loadResult() {
        case let .loaded(decoded):
            return (decoded, nil)
        case .missingFile:
            let discovered = ProviderDiscovery.buildInitialConfig()
            try? save(discovered)
            return (discovered, nil)
        case let .failed(error):
            return (ProviderDiscovery.buildInitialConfig(), error)
        }
    }

    func save(_ config: ChancellorConfig) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(config)
        let dir = configURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: configURL, options: .atomic)
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: Double
        switch cleaned.count {
        case 6:
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        default:
            r = 0.43; g = 0.48; b = 1.0
        }
        self.init(red: r, green: g, blue: b)
    }
}
