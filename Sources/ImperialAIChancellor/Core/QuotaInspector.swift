import AppKit
import ApplicationServices
import Foundation

struct ParsedQuotaMatch: Equatable, Sendable {
    var shortWindowPercent: Int?
    var shortWindowResetAt: Date?
    var weeklyPercent: Int?
    var weeklyResetAt: Date?

    var hasAnyValue: Bool {
        shortWindowPercent != nil || shortWindowResetAt != nil
            || weeklyPercent != nil || weeklyResetAt != nil
    }
}

/// Sanctioned macOS Accessibility scanner tuned strictly to real Usage/Quota popover UI labels,
/// ignoring chat transcript prose to prevent false positives.
@MainActor
enum QuotaInspector {
    private static let attrChildren = "AXChildren" as CFString
    private static let attrTitle = "AXTitle" as CFString
    private static let attrValue = "AXValue" as CFString
    private static let attrDescription = "AXDescription" as CFString
    private static let attrWindows = "AXWindows" as CFString
    private static let attrRole = "AXRole" as CFString
    private static let attrManualAccessibility = "AXManualAccessibility" as CFString

    // Avoid repeating AXManualAccessibility IPC on every scan for the same Electron PID.
    private static var enabledManualAXPIDs: Set<pid_t> = []

    // Pre-compiled regular expressions (zero per-scan compilation overhead).
    private static let reExactPercentLeft = try? NSRegularExpression(pattern: #"^(\d{1,3})\s*%\s*(?:left|remaining)$"#)
    private static let reExactResetsIn = try? NSRegularExpression(
        pattern: #"^resets\s+in\s+(?:(\d{1,2})d)?\s*(?:(\d{1,2})h)?\s*(?:(\d{1,2})m)?$"#
    )
    private static let reClaudeUsedPatterns: [NSRegularExpression] = [
        #"^(\d{1,3})\s*%\s*(?:used|已使用|已用)$"#,
        #"^(?:已使用|已用)\s*(\d{1,3})\s*%$"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }
    private static let reClaudeLeftPatterns: [NSRegularExpression] = [
        #"^(\d{1,3})\s*%\s*(?:left|remaining|剩余|可用)$"#,
        #"^(?:剩余|可用)\s*(\d{1,3})\s*%$"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }
    private static let reClaudeRelativeDuration = try? NSRegularExpression(
        pattern: #"(?:(\d{1,2})\s*(?:days|day|d|天))?\s*(?:(\d{1,2})\s*(?:hours|hour|hrs|hr|h|小时|小時))?\s*(?:(\d{1,2})\s*(?:minutes|minute|mins|min|m|分钟|分鐘|分))?"#
    )
    private static let reClaudeClock = try? NSRegularExpression(
        pattern: #"(?:(上午|下午|am|pm)\s*)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)?"#
    )
    private static let reWhitespace = try? NSRegularExpression(pattern: #"\s+"#)
    private static let reMonthDayPatterns: [(NSRegularExpression, Int)] = [
        ("january", 1), ("jan", 1), ("february", 2), ("feb", 2), ("march", 3), ("mar", 3),
        ("april", 4), ("apr", 4), ("may", 5), ("june", 6), ("jun", 6),
        ("july", 7), ("jul", 7), ("august", 8), ("aug", 8), ("september", 9), ("sep", 9), ("sept", 9),
        ("october", 10), ("oct", 10), ("november", 11), ("nov", 11), ("december", 12), ("dec", 12)
    ].compactMap { token, num in
        guard let re = try? NSRegularExpression(pattern: "\\b\(token)\\s+(\\d{1,2})\\b") else { return nil }
        return (re, num)
    }

    /// Which on-screen usage view a provider's app can show. Keyed by bundle ID, not by provider id,
    /// so a tab added through `+` or renamed in providers.json still gets its scanner (AGENTS.md §3.4).
    enum UsageSurface: Sendable {
        case geminiPopover
        case claudeUsagePage
    }

    nonisolated static func usageSurface(forBundleId bundleId: String?) -> UsageSurface? {
        switch bundleId {
        case GeminiQuotaReader.bundleID: return .geminiPopover
        case ClaudeQuotaReader.bundleID: return .claudeUsagePage
        default: return nil
        }
    }

    static func inspectVisibleQuota(for pid: pid_t, surface: UsageSurface) -> ParsedQuotaMatch? {
        guard AccessibilityHelper.isTrusted(prompt: false) else { return nil }
        switch surface {
        case .geminiPopover:
            return inspectGeminiUsagePopover(for: pid)
        case .claudeUsagePage:
            return inspectClaudeUsagePage(for: pid)
        }
    }

    /// Scans `Gemini.app` (Antigravity) specifically for the `View Usage >` popover card:
    ///   Usage / Gemini Models
    ///   Weekly limit   80% left   Resets in 5d 12h
    ///   5h limit       95% left   Resets in 3h 40m
    /// Traverses secondary windows first and visits children in reverse order so React/Electron
    /// portal popovers at the end of the DOM are reached quickly without reading chat prose.
    private static func inspectGeminiUsagePopover(for pid: pid_t, now: Date = Date()) -> ParsedQuotaMatch? {
        let appEl = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, attrWindows, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement], !windows.isEmpty else {
            return nil
        }

        // Check secondary/popover windows first (index > 0), then main window
        let orderedWindows = Array(windows.dropFirst()) + [windows[0]]

        for window in orderedWindows {
            let labels = collectPortalFirstShortLabels(from: window, maxNodes: 1100, maxDepth: 20)
            if let match = parseGeminiUsageLabels(labels, now: now) {
                return match
            }
        }
        return nil
    }

    /// Collects ONLY short standalone UI labels (`<= 42` chars) using reverse-order DFS
    /// (so React portal popovers mounted at the bottom of the DOM are visited first,
    /// while skipping AXTextArea prose completely).
    private static func collectPortalFirstShortLabels(
        from root: AXUIElement,
        maxNodes: Int,
        maxDepth: Int
    ) -> [String] {
        var labels: [String] = []
        var visited = 0

        // Stack for DFS; pushing children in forward order means popping visits LAST child first (portal-first!)
        var stack: [(AXUIElement, Int)] = [(root, 0)]

        while let (el, depth) = stack.popLast(), visited < maxNodes {
            visited += 1

            // Skip editable text areas / chat input boxes
            var roleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, attrRole, &roleRef) == .success,
               let role = roleRef as? String,
               role == "AXTextArea" || role == "AXTextField" {
                continue
            }

            // Read short standalone text from this node
            for attr in [attrValue, attrTitle, attrDescription] {
                var valRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, attr, &valRef) == .success,
                   let str = valRef as? String {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty && trimmed.count <= 42 {
                        if labels.last != trimmed {
                            labels.append(trimmed)
                        }
                        break
                    }
                }
            }

            if depth < maxDepth {
                var childrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, attrChildren, &childrenRef) == .success,
                   let children = childrenRef as? [AXUIElement] {
                    // Push in forward order so stack.popLast() visits last children (portals/popovers) first
                    for child in children {
                        stack.append((child, depth + 1))
                    }
                }
            }

            // Early exit once we've collected the full Gemini Usage card
            if labels.count >= 6 {
                let tailCount = min(labels.count, 32)
                let tail = Array(labels.suffix(tailCount))
                if let early = parseGeminiUsageLabels(tail, now: Date()),
                   early.shortWindowPercent != nil && early.weeklyPercent != nil {
                    return tail
                }
            }
        }
        return labels
    }

    /// Strictly parses Gemini's Usage popover labels.
    /// Requires exact structural anchors (`Gemini Models`, `Weekly limit`, `5h limit`) and exact
    /// standalone `^\d+% left$` / `^Resets in ...$` labels so chat text can NEVER trigger a match.
    /// Evaluates both forward and reversed label orders (because portal-first DFS traverses siblings
    /// in reverse order) and picks the orientation where labels follow natural top-to-bottom order
    /// (`Gemini Models` -> `Weekly limit` -> `5h limit`) with the most populated fields.
    static func parseGeminiUsageLabels(_ rawLabels: [String], now: Date = Date()) -> ParsedQuotaMatch? {
        let forward = parseOrderedGeminiLabels(rawLabels, now: now)
        let reversed = parseOrderedGeminiLabels(Array(rawLabels.reversed()), now: now)

        switch (forward, reversed) {
        case let (f?, r?):
            return r.score >= f.score ? r.match : f.match
        case let (f?, nil):
            return f.match
        case let (nil, r?):
            return r.match
        case (nil, nil):
            return nil
        }
    }

    private static func parseOrderedGeminiLabels(
        _ labels: [String],
        now: Date
    ) -> (match: ParsedQuotaMatch, score: Int)? {
        let normalized = labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        let weeklyIdx = normalized.firstIndex(where: { $0 == "weekly limit" })
        let fiveHourIdx = normalized.firstIndex(where: { $0 == "5h limit" })
        let modelsIdx = normalized.firstIndex(where: { $0 == "gemini models" })

        // Require strong structural anchor: either BOTH "weekly limit" & "5h limit", or "gemini models" + one of them
        let hasValidAnchor = (weeklyIdx != nil && fiveHourIdx != nil)
            || (modelsIdx != nil && (weeklyIdx != nil || fiveHourIdx != nil))
        guard hasValidAnchor else { return nil }

        // Ensure anchor labels are close to each other (within the same popover card, <= 16 labels apart)
        if let w = weeklyIdx, let f = fiveHourIdx, abs(w - f) > 16 {
            return nil
        }

        // In natural top-to-bottom order, "Gemini Models" header sits ABOVE the limit rows.
        // If "Gemini Models" appears AFTER both rows, this slice is backwards.
        if let mIdx = modelsIdx {
            let firstRowIdx = [weeklyIdx, fiveHourIdx].compactMap { $0 }.min() ?? mIdx
            if mIdx > firstRowIdx {
                return nil
            }
        }

        var result = ParsedQuotaMatch()

        if let wIdx = weeklyIdx {
            let endIdx = min(normalized.count, (fiveHourIdx != nil && fiveHourIdx! > wIdx) ? fiveHourIdx! : wIdx + 5)
            let slice = Array(normalized[wIdx..<endIdx])
            let (pct, reset) = extractCardRow(from: slice, now: now)
            result.weeklyPercent = pct
            result.weeklyResetAt = reset
        }

        if let fIdx = fiveHourIdx {
            let endIdx = min(normalized.count, (weeklyIdx != nil && weeklyIdx! > fIdx) ? weeklyIdx! : fIdx + 5)
            let slice = Array(normalized[fIdx..<endIdx])
            let (pct, reset) = extractCardRow(from: slice, now: now)
            // Sanity guard: a 5h limit reset must be within ~24h (never a multi-day weekly reset like 6d 11h)
            if let reset, reset.timeIntervalSince(now) > 24 * 3600 {
                // Reject inverted row assignment
            } else {
                result.shortWindowPercent = pct
                result.shortWindowResetAt = reset
            }
        }

        guard result.hasAnyValue else { return nil }

        var score = 0
        if result.shortWindowPercent != nil { score += 2 }
        if result.shortWindowResetAt != nil { score += 2 }
        if result.weeklyPercent != nil { score += 2 }
        if result.weeklyResetAt != nil { score += 2 }
        if let mIdx = modelsIdx,
           let wIdx = weeklyIdx,
           mIdx < wIdx {
            score += 2
        }
        return (result, score)
    }

    private static func extractCardRow(from slice: [String], now: Date) -> (Int?, Date?) {
        var percent: Int?
        var resetAt: Date?

        for item in slice {
            if percent == nil, let p = matchExactPercentLeft(item) {
                percent = p
            }
            if resetAt == nil, let r = matchExactResetsIn(item, now: now) {
                resetAt = r
            }
        }
        return (percent, resetAt)
    }

    /// Matches ONLY standalone `"80% left"` / `"95% remaining"` (full string match).
    private static func matchExactPercentLeft(_ text: String) -> Int? {
        guard let regex = reExactPercentLeft else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let val = captureInt(m, index: 1, in: ns),
              (0...100).contains(val) else {
            return nil
        }
        return val
    }

    /// Matches ONLY standalone `"resets in 5d 12h"`, `"resets in 3h 40m"`, `"resets in 45m"`, `"resets in <1m"`.
    private static func matchExactResetsIn(_ text: String, now: Date) -> Date? {
        if text == "resets in <1m" || text == "resets in < 1m" {
            return now.addingTimeInterval(60)
        }
        guard let regex = reExactResetsIn else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let d = captureInt(m, index: 1, in: ns) ?? 0
        let h = captureInt(m, index: 2, in: ns) ?? 0
        let min = captureInt(m, index: 3, in: ns) ?? 0
        let totalSeconds = d * 86400 + h * 3600 + min * 60
        guard totalSeconds >= 60 && totalSeconds <= 30 * 86400 else { return nil }
        return now.addingTimeInterval(TimeInterval(totalSeconds))
    }

    private static func captureInt(_ match: NSTextCheckingResult, index: Int, in text: NSString) -> Int? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound else { return nil }
        return Int(text.substring(with: range))
    }

    // MARK: - Claude Desktop (Settings -> Usage)

    /// Scans `Claude.app` (Electron) specifically for the `Settings -> Usage` view:
    ///   Plan usage limits / Current session / Resets in 3 hr 42 min / 22% used
    ///   Weekly limits / All models / Resets Thu 7:00 PM / 45% used
    /// Supports both English and Chinese Claude Desktop UIs, and strictly requires
    /// Usage-page structural anchors so normal chat text never triggers false positives.
    private static func inspectClaudeUsagePage(for pid: pid_t, now: Date = Date()) -> ParsedQuotaMatch? {
        let appEl = AXUIElementCreateApplication(pid)
        // Enable Electron/Chromium Accessibility once per PID instead of repeating IPC every scan.
        if !enabledManualAXPIDs.contains(pid) {
            AXUIElementSetAttributeValue(appEl, attrManualAccessibility, kCFBooleanTrue)
            enabledManualAXPIDs.insert(pid)
        }

        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, attrWindows, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement], !windows.isEmpty else {
            return nil
        }

        let orderedWindows = Array(windows.dropFirst()) + [windows[0]]
        for window in orderedWindows {
            let labels = collectForwardShortLabels(from: window, maxNodes: 1600, maxDepth: 22)
            if let match = parseClaudeUsageLabels(labels, now: now) {
                return match
            }
        }
        return nil
    }

    /// Top-to-bottom DFS collecting short standalone UI labels (`<= 56` chars) while skipping
    /// editable chat input fields and long prose paragraphs, stopping early as soon as both
    /// Claude usage sections are parsed or once it's clear the window isn't on the Settings -> Usage screen.
    private static func collectForwardShortLabels(
        from root: AXUIElement,
        maxNodes: Int,
        maxDepth: Int,
        now: Date = Date()
    ) -> [String] {
        let contextMarkers: Set<String> = [
            "plan usage limits", "current session", "weekly limits", "all models",
            "计划使用限额", "方案使用限额", "使用限额", "使用量限额", "当前会话", "每周限额", "每週限額", "所有模型",
            "settings", "设置", "設定", "usage", "用量", "使用量"
        ]
        var labels: [String] = []
        var visited = 0
        var sawSettingsOrUsageMarker = false
        var stack: [(AXUIElement, Int)] = [(root, 0)]

        while let (el, depth) = stack.popLast(), visited < maxNodes {
            visited += 1

            var roleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, attrRole, &roleRef) == .success,
               let role = roleRef as? String,
               role == "AXTextArea" || role == "AXTextField" {
                continue
            }

            for attr in [attrValue, attrTitle, attrDescription] {
                var valRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, attr, &valRef) == .success,
                   let str = valRef as? String {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty && trimmed.count <= 56 {
                        if labels.last != trimmed {
                            labels.append(trimmed)
                            if !sawSettingsOrUsageMarker && contextMarkers.contains(trimmed.lowercased()) {
                                sawSettingsOrUsageMarker = true
                            }
                        }
                        break
                    }
                }
            }

            // If we've traversed 450 nodes with zero Settings/Usage indicators, bail out early
            // rather than walking deep into an ordinary chat transcript view.
            if visited >= 450 && !sawSettingsOrUsageMarker {
                return []
            }

            // Early exit once both short-window and weekly values are captured.
            if sawSettingsOrUsageMarker && labels.count >= 8 && (labels.count % 4 == 0) {
                if let early = parseClaudeUsageLabels(labels, now: now),
                   early.shortWindowPercent != nil && early.weeklyPercent != nil {
                    return labels
                }
            }

            if depth < maxDepth {
                var childrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, attrChildren, &childrenRef) == .success,
                   let children = childrenRef as? [AXUIElement] {
                    // Push reversed so popLast() visits children in natural top-to-bottom order
                    for child in children.reversed() {
                        stack.append((child, depth + 1))
                    }
                }
            }
        }
        return sawSettingsOrUsageMarker ? labels : []
    }

    static func parseClaudeUsageLabels(_ rawLabels: [String], now: Date = Date(), calendar: Calendar = .current) -> ParsedQuotaMatch? {
        let normalized = rawLabels.map { raw -> String in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let re = reWhitespace else { return trimmed }
            let range = NSRange(location: 0, length: (trimmed as NSString).length)
            return re.stringByReplacingMatches(in: trimmed, range: range, withTemplate: " ")
        }

        let sessionAnchors: Set<String> = ["current session", "当前会话", "目前工作階段", "目前工作阶段"]
        let usageContextAnchors: Set<String> = [
            "plan usage limits", "weekly limits", "all models",
            "计划使用限额", "方案使用限额", "使用限额", "使用量限额", "每周限额", "每週限額", "所有模型"
        ]
        let weeklyAnchors: Set<String> = ["weekly limits", "每周限额", "每週限額"]
        let allModelsAnchors: Set<String> = ["all models", "所有模型"]
        let stopModelAnchors: Set<String> = [
            "sonnet only", "opus only", "extra usage", "extra usage limits",
            "仅 sonnet", "仅 opus", "额外用量", "額外用量"
        ]

        guard let sessionIdx = normalized.firstIndex(where: { sessionAnchors.contains($0) }) else {
            return nil
        }

        // Require a real Claude Usage page header/section nearby (within 32 labels) to avoid chat false positives
        let hasNearbyContext = normalized.enumerated().contains { idx, text in
            usageContextAnchors.contains(text) && abs(idx - sessionIdx) <= 32
        }
        guard hasNearbyContext else { return nil }

        let weeklyHeaderIdx = normalized.indices.first(where: { $0 > sessionIdx && weeklyAnchors.contains(normalized[$0]) })
        let allModelsIdx = normalized.indices.first(where: {
            $0 > sessionIdx && allModelsAnchors.contains(normalized[$0])
        })

        var result = ParsedQuotaMatch()

        // 1. Current session (5h window)
        let sessionEnd = min(
            normalized.count,
            [weeklyHeaderIdx, allModelsIdx, sessionIdx + 7].compactMap { $0 }.min() ?? (sessionIdx + 7)
        )
        let sessionSlice = Array(normalized[sessionIdx..<sessionEnd])
        let (sPct, sReset) = extractClaudeRow(from: sessionSlice, now: now, isShortWindow: true, calendar: calendar)
        result.shortWindowPercent = sPct
        result.shortWindowResetAt = sReset

        // 2. Weekly limits (prefer "All models" row so model-specific rows like "Sonnet only" don't override)
        if let weeklyStart = allModelsIdx ?? weeklyHeaderIdx {
            let stopIdx = normalized.indices.first(where: {
                $0 > weeklyStart && stopModelAnchors.contains(normalized[$0])
            })
            let weeklyEnd = min(normalized.count, min(stopIdx ?? (weeklyStart + 8), weeklyStart + 8))
            let weeklySlice = Array(normalized[weeklyStart..<weeklyEnd])
            let (wPct, wReset) = extractClaudeRow(from: weeklySlice, now: now, isShortWindow: false, calendar: calendar)
            result.weeklyPercent = wPct
            result.weeklyResetAt = wReset
        }

        return result.hasAnyValue ? result : nil
    }

    private static func extractClaudeRow(
        from slice: [String],
        now: Date,
        isShortWindow: Bool,
        calendar: Calendar
    ) -> (Int?, Date?) {
        var remainingPercent: Int?
        var resetAt: Date?

        for item in slice {
            if remainingPercent == nil, let pct = matchClaudeRemainingPercent(item) {
                remainingPercent = pct
            }
            if resetAt == nil, let dt = parseClaudeResetTime(item, now: now, calendar: calendar) {
                if isShortWindow && dt.timeIntervalSince(now) > 24 * 3600 {
                    continue
                }
                resetAt = dt
            }
        }
        return (remainingPercent, resetAt)
    }

    /// Parses Claude's standalone percentage label:
    /// - `"22% used"` / `"已使用 22%"` / `"已用 22%"` -> `100 - 22 = 78`
    /// - `"78% left"` / `"78% remaining"` / `"剩余 78%"` -> `78`
    private static func matchClaudeRemainingPercent(_ text: String) -> Int? {
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        for regex in reClaudeUsedPatterns {
            if let m = regex.firstMatch(in: text, range: fullRange),
               let val = captureInt(m, index: 1, in: ns),
               (0...100).contains(val) {
                return 100 - val
            }
        }

        for regex in reClaudeLeftPatterns {
            if let m = regex.firstMatch(in: text, range: fullRange),
               let val = captureInt(m, index: 1, in: ns),
               (0...100).contains(val) {
                return val
            }
        }
        return nil
    }

    /// Parses Claude reset strings across all official formats:
    /// 1. Relative: `"resets in 3 hr 42 min"`, `"resets in 4h 59m"`, `"resets in 45 min"`, `"3 小时 42 分钟后重置"`
    /// 2. Weekday + time: `"resets thu 7:00 pm"`, `"resets thu, 7:00 pm"`, `"resets thu at 19:00"`, `"周四 19:00 重置"`
    /// 3. Month/day + time: `"resets dec 4, 7:00 pm"`, `"resets dec 4 at 7:00 pm"`
    /// 4. Same-day clock: `"resets at 2:30 pm"`, `"resets 14:30"`, `"14:30 重置"`
    static func parseClaudeResetTime(_ rawText: String, now: Date, calendar: Calendar = .current) -> Date? {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isResetLine = text.hasPrefix("resets ") || text.contains("重置") || text.contains("恢复")
        guard isResetLine else { return nil }

        // 1. "<1 min"
        if text.contains("<1") || text.contains("< 1") || text.contains("不到 1 分钟") {
            return now.addingTimeInterval(60)
        }

        // 2. Relative duration (English & Chinese)
        if (text.contains("resets in ") || text.contains("后重置") || text.contains("后恢复")),
           let regex = reClaudeRelativeDuration {
            let ns = text as NSString
            for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let d = captureInt(m, index: 1, in: ns) ?? 0
                let h = captureInt(m, index: 2, in: ns) ?? 0
                let min = captureInt(m, index: 3, in: ns) ?? 0
                let total = d * 86400 + h * 3600 + min * 60
                if total >= 60 && total <= 30 * 86400 {
                    return now.addingTimeInterval(TimeInterval(total))
                }
            }
        }

        // 3. Weekday + clock time (English: sun..sat, Chinese: 周日..周六 / 星期日..星期六)
        let weekdayMap: [(String, Int)] = [
            ("sunday", 1), ("sun", 1), ("星期日", 1), ("星期天", 1), ("周日", 1), ("周天", 1), ("週日", 1),
            ("monday", 2), ("mon", 2), ("星期一", 2), ("周一", 2), ("週一", 2),
            ("tuesday", 3), ("tue", 3), ("tues", 3), ("星期二", 3), ("周二", 3), ("週二", 3),
            ("wednesday", 4), ("wed", 4), ("星期三", 4), ("周三", 4), ("週三", 4),
            ("thursday", 5), ("thu", 5), ("thur", 5), ("thurs", 5), ("星期四", 5), ("周四", 5), ("週四", 5),
            ("friday", 6), ("fri", 6), ("星期五", 6), ("周五", 6), ("週五", 6),
            ("saturday", 7), ("sat", 7), ("星期六", 7), ("周六", 7), ("週六", 7)
        ]

        let parsedClock = extractClockHourMinute(from: text)

        if let (hour, minute) = parsedClock {
            for (token, targetWeekday) in weekdayMap {
                let matchedToken: Bool
                if token.allSatisfy({ $0.isASCII }) {
                    matchedToken = text.range(of: "\\b\(token)\\b", options: .regularExpression) != nil
                } else {
                    matchedToken = text.contains(token)
                }
                if matchedToken {
                    return nextDateMatching(weekday: targetWeekday, hour: hour, minute: minute, after: now, calendar: calendar)
                }
            }

            // 4. Month + Day + clock time (e.g. "resets dec 4, 7:00 pm" / "resets dec 4 at 7:00 pm")
            let ns = text as NSString
            let fullRange = NSRange(location: 0, length: ns.length)
            for (regex, monthNum) in reMonthDayPatterns {
                if let m = regex.firstMatch(in: text, range: fullRange) {
                    // Explicit month + day matched: never silently roll over invalid calendar dates
                    // (e.g. Feb 29 in a non-leap year -> Mar 1) and never fall through to same-day clock.
                    guard let dayNum = captureInt(m, index: 1, in: ns), (1...31).contains(dayNum) else {
                        return nil
                    }
                    let curYear = calendar.component(.year, from: now)
                    for year in [curYear, curYear + 1] {
                        var comps = DateComponents()
                        comps.year = year
                        comps.month = monthNum
                        comps.day = dayNum
                        comps.hour = hour
                        comps.minute = minute
                        comps.second = 0
                        if let d = calendar.date(from: comps),
                           calendar.component(.year, from: d) == year,
                           calendar.component(.month, from: d) == monthNum,
                           calendar.component(.day, from: d) == dayNum,
                           d > now {
                            return d
                        }
                    }
                    return nil
                }
            }

            // 5. Same-day / next-day clock time (e.g. "resets at 2:30 pm", "14:30 重置")
            var comps = calendar.dateComponents([.year, .month, .day], from: now)
            comps.hour = hour
            comps.minute = minute
            comps.second = 0
            if var candidate = calendar.date(from: comps) {
                if candidate <= now {
                    candidate = calendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate
                }
                return candidate
            }
        }

        return nil
    }

    private static func extractClockHourMinute(from text: String) -> (Int, Int)? {
        guard let regex = reClaudeClock else { return nil }
        let ns = text as NSString
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let prefixMeridiem = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : nil
            let hasColonMinute = m.range(at: 3).location != NSNotFound
            let suffixMeridiem = m.range(at: 4).location != NSNotFound ? ns.substring(with: m.range(at: 4)) : nil

            // Require either ":MM" or explicit am/pm so day numbers like "Dec 4" aren't mistaken for an hour
            guard hasColonMinute || prefixMeridiem != nil || suffixMeridiem != nil else { continue }
            guard var hour = captureInt(m, index: 2, in: ns) else { continue }
            let minute = captureInt(m, index: 3, in: ns) ?? 0
            guard (0...23).contains(hour), (0...59).contains(minute) else { continue }

            let meridiem = suffixMeridiem ?? prefixMeridiem
            if meridiem == "pm" || meridiem == "下午" {
                if hour < 12 { hour += 12 }
            } else if meridiem == "am" || meridiem == "上午" {
                if hour == 12 { hour = 0 }
            }
            return (hour, minute)
        }
        return nil
    }

    private static func nextDateMatching(
        weekday: Int,
        hour: Int,
        minute: Int,
        after now: Date,
        calendar: Calendar
    ) -> Date? {
        var comps = DateComponents()
        comps.weekday = weekday
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return calendar.nextDate(after: now, matching: comps, matchingPolicy: .nextTime)
    }
}
