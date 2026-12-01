import Foundation
import SwiftUI

struct ProviderQuota: Codable, Equatable, Sendable {
    // Primary short-window quota (e.g. 5h limit)
    var remainingPercent: Int?
    var resetAt: Date?
    var label: String?

    // Secondary long-window quota (e.g. Weekly limit)
    var weeklyRemainingPercent: Int?
    var weeklyResetAt: Date?
    var weeklyLabel: String?

    var source: String?
    var weeklySource: String?
    /// Time of the last CLI reading, or last Accessibility reading if no CLI window is retained.
    /// Manual edits leave it alone so an expired CLI window shows "Syncing" rather than a stale %.
    var updatedAt: Date?
    var usageURL: String?

    var primaryLabel: String {
        guard let label, !label.isEmpty else {
            return weeklyRemainingPercent != nil ? "5h" : ""
        }
        if label == "短期" || label.lowercased() == "short" {
            return L10n.t("短期", "Short")
        }
        return label
    }

    var longWindowLabel: String {
        guard let weeklyLabel, !weeklyLabel.isEmpty else {
            return L10n.t("周", "Wk")
        }
        if weeklyLabel == "周" || weeklyLabel.lowercased() == "wk" {
            return L10n.t("周", "Wk")
        }
        if weeklyLabel == "长期" || weeklyLabel.lowercased() == "long" {
            return L10n.t("长期", "Long")
        }
        return weeklyLabel
    }

    func effectiveRemainingPercent(now: Date = Date()) -> Int? {
        effectivePercent(remainingPercent, resetAt: resetAt, isLiveCLI: isPrimaryLiveCLISource, now: now)
    }

    func effectiveWeeklyRemainingPercent(now: Date = Date()) -> Int? {
        effectivePercent(weeklyRemainingPercent, resetAt: weeklyResetAt, isLiveCLI: isWeeklyLiveCLISource, now: now)
    }

    func formattedCountdown(now: Date = Date()) -> String? {
        formatCountdown(to: resetAt, isLiveCLI: isPrimaryLiveCLISource, now: now)
    }

    func formattedWeeklyCountdown(now: Date = Date()) -> String? {
        formatCountdown(to: weeklyResetAt, isLiveCLI: isWeeklyLiveCLISource, now: now)
    }

    func formattedResetClock(now: Date = Date()) -> String? {
        Self.formatClock(resetAt, now: now)
    }

    func formattedWeeklyResetClock(now: Date = Date()) -> String? {
        Self.formatClock(weeklyResetAt, now: now)
    }

    func primarySegmentText(now: Date = Date()) -> String? {
        let pct = effectiveRemainingPercent(now: now)
        let cd = formattedCountdown(now: now)
        let prefix = primaryLabel.isEmpty ? "" : "\(primaryLabel) "
        switch (pct, cd) {
        case let (p?, c?): return "\(prefix)\(p)%·\(c)"
        case let (p?, nil): return "\(prefix)\(p)%"
        case let (nil, c?): return "\(prefix)\(c)"
        case (nil, nil): return nil
        }
    }

    func weeklySegmentText(now: Date = Date()) -> String? {
        let pct = effectiveWeeklyRemainingPercent(now: now)
        let cd = formattedWeeklyCountdown(now: now)
        switch (pct, cd) {
        case let (p?, c?): return "\(longWindowLabel) \(p)%·\(c)"
        case let (p?, nil): return "\(longWindowLabel) \(p)%"
        case let (nil, c?): return "\(longWindowLabel) \(c)"
        case (nil, nil): return nil
        }
    }

    func compactPillText(now: Date = Date()) -> String? {
        let parts = [primarySegmentText(now: now), weeklySegmentText(now: now)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " | ")
    }

    func statusColor(now: Date = Date()) -> Color {
        Self.colorForPercent(effectiveRemainingPercent(now: now))
    }

    func weeklyStatusColor(now: Date = Date()) -> Color {
        Self.colorForPercent(effectiveWeeklyRemainingPercent(now: now))
    }

    // MARK: - Helpers

    private static func isLiveCLISourceName(_ name: String?) -> Bool {
        name == CodexQuotaReader.source || name == GeminiQuotaReader.source || name == ClaudeQuotaReader.source
    }

    private var isPrimaryLiveCLISource: Bool {
        Self.isLiveCLISourceName(source)
    }

    private var isWeeklyLiveCLISource: Bool {
        Self.isLiveCLISourceName(weeklySource ?? source)
    }

    private func awaitsLiveRefresh(after resetAt: Date, isLiveCLI: Bool, now: Date) -> Bool {
        isLiveCLI && resetAt <= now && (updatedAt ?? .distantPast) < resetAt
    }

    private func effectivePercent(_ raw: Int?, resetAt: Date?, isLiveCLI: Bool, now: Date) -> Int? {
        guard let raw else { return nil }
        if let resetAt, now >= resetAt {
            if awaitsLiveRefresh(after: resetAt, isLiveCLI: isLiveCLI, now: now) { return nil }
            if !isLiveCLI { return 100 }
        }
        return max(0, min(100, raw))
    }

    private func formatCountdown(to target: Date?, isLiveCLI: Bool, now: Date) -> String? {
        guard let target else { return nil }
        let interval = target.timeIntervalSince(now)
        if interval <= 0 {
            if awaitsLiveRefresh(after: target, isLiveCLI: isLiveCLI, now: now) { return L10n.t("待同步", "Syncing") }
            return isLiveCLI ? nil : L10n.t("已恢复", "Reset")
        }
        let seconds = Int(interval)
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let minutes = (seconds % 3600) / 60

        if days > 0 {
            return hours > 0 ? "\(days)d\(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h\(minutes)m" : "\(hours)h"
        }
        return "\(max(1, minutes))m"
    }

    /// Applies what the quota editor saved. Each window changes only if the user edited its controls
    /// and the values differ, so untouched live windows keep their live source.
    mutating func applyManualEdit(_ edit: ManualQuotaEdit) {
        if let short = edit.short, remainingPercent != short.remainingPercent || resetAt != short.resetAt {
            applyManualShortWindowEdit(remainingPercent: short.remainingPercent, resetAt: short.resetAt)
        }
        if let weekly = edit.weekly {
            applyManualWeeklyEdit(weekly)
        }
    }

    mutating func applyUIReading(_ match: ParsedQuotaMatch, resetTolerance: TimeInterval, now: Date = Date()) {
        let previous = self
        let hasShort = match.shortWindowPercent != nil || match.shortWindowResetAt != nil
        let hasWeekly = match.weeklyPercent != nil || match.weeklyResetAt != nil
        if hasShort {
            if !hasWeekly, weeklySource == nil, weeklyRemainingPercent != nil || weeklyResetAt != nil {
                weeklySource = source
            }
            if let percent = match.shortWindowPercent { remainingPercent = percent }
            if let reset = match.shortWindowResetAt,
               abs(reset.timeIntervalSince(resetAt ?? .distantPast)) > resetTolerance {
                resetAt = reset
            }
            label = "5h"
            source = "ax_live"
        }
        if hasWeekly {
            if let percent = match.weeklyPercent { weeklyRemainingPercent = percent }
            if let reset = match.weeklyResetAt,
               abs(reset.timeIntervalSince(weeklyResetAt ?? .distantPast)) > resetTolerance {
                weeklyResetAt = reset
            }
            weeklyLabel = L10n.t("周", "Wk")
            weeklySource = "ax_live"
        }
        // An unchanged CLI window still needs the timestamp of its last CLI reading.
        let keepsShortCLI = isPrimaryLiveCLISource && (remainingPercent != nil || resetAt != nil)
        let keepsWeeklyCLI = isWeeklyLiveCLISource && (weeklyRemainingPercent != nil || weeklyResetAt != nil)
        if self != previous && !keepsShortCLI && !keepsWeeklyCLI {
            updatedAt = now
        }
    }

    /// Preserves the weekly window's live CLI source semantics when the user manually edits only the short window.
    mutating func applyManualShortWindowEdit(remainingPercent: Int, resetAt: Date?) {
        if weeklySource == nil, (weeklyRemainingPercent != nil || weeklyResetAt != nil), Self.isLiveCLISourceName(source) {
            weeklySource = source
        }
        self.remainingPercent = remainingPercent
        self.resetAt = resetAt
        self.source = "manual"
    }

    /// Applies a manual weekly-window edit. The short window keeps its own source and values, and
    /// re-entering the values already stored leaves live sync semantics untouched.
    mutating func applyManualWeeklyEdit(_ change: ManualQuotaEdit.WeeklyChange) {
        switch change {
        case let .set(percent, resetAt):
            guard weeklyRemainingPercent != percent || weeklyResetAt != resetAt else { return }
            weeklyRemainingPercent = percent
            weeklyResetAt = resetAt
            weeklySource = "manual"
        case .clear:
            guard weeklyRemainingPercent != nil || weeklyResetAt != nil else { return }
            weeklyRemainingPercent = nil
            weeklyResetAt = nil
            weeklyLabel = nil
            weeklySource = nil
        }
    }

    private static let clockFormatters = ClockFormatterCache()

    private static func formatClock(_ target: Date?, now: Date) -> String? {
        guard let target else { return nil }
        let cal = Calendar.current
        let format: String
        if cal.isDate(target, inSameDayAs: now) {
            format = "HH:mm"
        } else if let tomorrow = cal.date(byAdding: .day, value: 1, to: now),
                  cal.isDate(target, inSameDayAs: tomorrow) {
            format = L10n.t("明天 HH:mm", "'Tomorrow' HH:mm")
        } else {
            format = "MM/dd HH:mm"
        }
        return clockFormatters.formatter(for: format).string(from: target)
    }

    static func colorForPercent(_ pct: Int?) -> Color {
        guard let pct else { return .secondary }
        if pct > 50 {
            return Color(red: 0.16, green: 0.78, blue: 0.45)
        } else if pct > 20 {
            return Color(red: 0.96, green: 0.65, blue: 0.14)
        } else {
            return Color(red: 0.93, green: 0.27, blue: 0.29)
        }
    }
}

/// Reuses one `DateFormatter` per format string. Tab tooltips format reset clocks on every refresh,
/// and creating a formatter is far costlier than using one (formatting is thread-safe).
private final class ClockFormatterCache: @unchecked Sendable {
    private let lock = NSLock()
    private var formatters: [String: DateFormatter] = [:]

    func formatter(for format: String) -> DateFormatter {
        lock.lock()
        defer { lock.unlock() }
        if let cached = formatters[format] { return cached }
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = format
        formatters[format] = formatter
        return formatter
    }
}

/// What the quota editor's Save button asks to store.
struct ManualQuotaEdit: Equatable, Sendable {
    /// `nil` when the 5-hour controls were left untouched, so a live short-window source is kept as is.
    var short: ShortChange?
    /// `nil` when the weekly controls were left untouched, so a live weekly source is kept as is.
    var weekly: WeeklyChange?

    struct ShortChange: Equatable, Sendable {
        var remainingPercent: Int
        var resetAt: Date?
    }

    enum WeeklyChange: Equatable, Sendable {
        case set(remainingPercent: Int, resetAt: Date?)
        case clear
    }
}

struct UsageConfig: Codable, Equatable, Sendable {
    var version: Int
    var quotas: [String: ProviderQuota]

    static let empty = UsageConfig(version: 1, quotas: [:])
}

@MainActor
final class UsageStore {
    let usageURL: URL

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init(configURL: URL) {
        self.usageURL = configURL.deletingLastPathComponent().appendingPathComponent("usage.json")
    }

    func load() throws -> UsageConfig {
        do {
            let data = try Data(contentsOf: usageURL)
            return try Self.decoder.decode(UsageConfig.self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return .empty
        }
    }

    func save(_ config: UsageConfig) throws {
        let data = try Self.encoder.encode(config)
        let dir = usageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: usageURL, options: .atomic)
    }

    func modDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: usageURL.path)[.modificationDate]) as? Date
    }
}
