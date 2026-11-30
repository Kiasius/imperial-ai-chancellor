import AppKit
import Foundation

/// Automatically detects popular native macOS AI desktop apps on first launch
/// (or when the user triggers a rescan), supporting both standard ChatGPT (`com.openai.chat`)
/// and OpenAI Codex (`com.openai.codex`), Gemini/Antigravity, Claude, Perplexity, Poe, etc.
@MainActor
enum ProviderDiscovery {
    private struct KnownProviderTemplate {
        let id: String
        let defaultName: String
        let bundleIds: [String]
        let candidatePaths: [String]
        let accentHex: String
    }

    private static let catalog: [KnownProviderTemplate] = [
        KnownProviderTemplate(
            id: "chatgpt",
            defaultName: "ChatGPT",
            bundleIds: ["com.openai.codex", "com.openai.chat"],
            candidatePaths: [
                "/Applications/ChatGPT.app",
                "/Applications/Codex.app",
                "~/Applications/ChatGPT.app",
                "~/Applications/Codex.app"
            ],
            accentHex: "#10A37F"
        ),
        KnownProviderTemplate(
            id: "gemini",
            defaultName: "Gemini",
            bundleIds: ["com.google.GeminiMacOS", "com.google.antigravity"],
            candidatePaths: [
                "/Applications/Gemini.app",
                "/Applications/Antigravity.app",
                "~/Applications/Gemini.app",
                "~/Applications/Antigravity.app"
            ],
            accentHex: "#4285F4"
        ),
        KnownProviderTemplate(
            id: "claude",
            defaultName: "Claude",
            bundleIds: ["com.anthropic.claudefordesktop"],
            candidatePaths: [
                "/Applications/Claude.app",
                "~/Applications/Claude.app"
            ],
            accentHex: "#D97757"
        ),
        KnownProviderTemplate(
            id: "perplexity",
            defaultName: "Perplexity",
            bundleIds: ["ai.perplexity.mac"],
            candidatePaths: [
                "/Applications/Perplexity.app",
                "~/Applications/Perplexity.app"
            ],
            accentHex: "#20808D"
        ),
        KnownProviderTemplate(
            id: "poe",
            defaultName: "Poe",
            bundleIds: ["com.quora.poe.electron"],
            candidatePaths: [
                "/Applications/Poe.app",
                "~/Applications/Poe.app"
            ],
            accentHex: "#5B4BFF"
        ),
        KnownProviderTemplate(
            id: "grok",
            defaultName: "Grok",
            bundleIds: ["ai.x.grok", "com.xai.grok"],
            candidatePaths: [
                "/Applications/Grok.app",
                "~/Applications/Grok.app"
            ],
            accentHex: "#8B8D98"
        )
    ]

    /// Scans the current Mac for installed native AI desktop apps in priority order.
    static func discoverInstalledProviders() -> [AIProvider] {
        var found: [AIProvider] = []
        var seenPaths: Set<String> = []
        var seenBundleIds: Set<String> = []

        for template in catalog {
            var matchedForTemplate: [(url: URL, bundleId: String?, displayName: String)] = []

            for bid in template.bundleIds {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                    let stdPath = url.standardizedFileURL.path
                    guard !seenPaths.contains(stdPath), !seenBundleIds.contains(bid) else { continue }
                    seenPaths.insert(stdPath)
                    seenBundleIds.insert(bid)
                    matchedForTemplate.append((url, bid, appDisplayName(at: url, fallback: template.defaultName)))
                }
            }

            if matchedForTemplate.isEmpty {
                for rawPath in template.candidatePaths {
                    let expanded = (rawPath as NSString).expandingTildeInPath
                    guard FileManager.default.fileExists(atPath: expanded) else { continue }
                    let url = URL(fileURLWithPath: expanded).standardizedFileURL
                    guard !seenPaths.contains(url.path) else { continue }
                    let bid = Bundle(url: url)?.bundleIdentifier
                    if let bid, seenBundleIds.contains(bid) { continue }
                    seenPaths.insert(url.path)
                    if let bid { seenBundleIds.insert(bid) }
                    matchedForTemplate.append((url, bid, appDisplayName(at: url, fallback: template.defaultName)))
                    break
                }
            }

            for (offset, item) in matchedForTemplate.enumerated() {
                let providerId: String
                let name: String
                if offset == 0 {
                    providerId = template.id
                    name = (template.id == "chatgpt" && item.bundleId == "com.openai.codex" && matchedForTemplate.count > 1)
                        ? item.displayName
                        : (matchedForTemplate.count > 1 ? item.displayName : template.defaultName)
                } else {
                    let slug = item.displayName
                        .lowercased()
                        .filter { $0.isLetter || $0.isNumber }
                    providerId = slug.isEmpty ? "\(template.id)-\(offset + 1)" : slug
                    name = item.displayName
                }

                let alternates = template.bundleIds.filter { $0 != item.bundleId }
                found.append(AIProvider(
                    id: providerId,
                    name: name,
                    kind: .nativeApp,
                    bundleId: item.bundleId,
                    alternateBundleIds: alternates.isEmpty ? nil : alternates,
                    appPath: item.url.path,
                    url: nil,
                    accentHex: template.accentHex,
                    enabled: true
                ))
            }
        }

        return found
    }

    /// Builds a ready-to-use initial configuration for first launch on any Mac.
    static func buildInitialConfig() -> ChancellorConfig {
        let discovered = discoverInstalledProviders()
        guard !discovered.isEmpty else {
            return .fallback
        }
        return ChancellorConfig(
            version: 1,
            settings: .default,
            providers: discovered
        )
    }

    /// Merges newly discovered native AI desktop apps into an existing provider list without duplicating.
    static func newlyDiscoveredProviders(notIn existing: [AIProvider]) -> [AIProvider] {
        let existingIds = Set(existing.map(\.id))
        let existingBundles = Set(existing.flatMap(\.allBundleIds))
        let existingPaths = Set(existing.compactMap { $0.resolvedAppURL?.standardizedFileURL.path })

        return discoverInstalledProviders().filter { candidate in
            if existingIds.contains(candidate.id) { return false }
            if let bid = candidate.bundleId, existingBundles.contains(bid) { return false }
            if let path = candidate.resolvedAppURL?.standardizedFileURL.path, existingPaths.contains(path) { return false }
            return true
        }
    }

    private static func appDisplayName(at url: URL, fallback: String) -> String {
        if let bundle = Bundle(url: url) {
            if let display = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, !display.isEmpty {
                return display
            }
            if let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String, !name.isEmpty {
                return name
            }
        }
        let filename = url.deletingPathExtension().lastPathComponent
        return filename.isEmpty ? fallback : filename
    }
}
