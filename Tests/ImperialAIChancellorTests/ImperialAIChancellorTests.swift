import Foundation
import Testing
@testable import ImperialAIChancellor

@Suite("CoordinateConverter")
struct CoordinateConverterTests {
    @Test("Maps primary and multi-monitor (left, right, top, bottom) frames with fixed primary screen height")
    func multiMonitorKnownCoordinates() {
        let primaryH: CGFloat = 900

        // Primary display (origin 0,0, height 900): window at top-left AppKit (100, 300, 800x500) -> maxY = 800 -> AX y = 100
        let primary = NSRect(x: 100, y: 300, width: 800, height: 500)
        let primaryAX = CoordinateConverter.appKitToAX(primary, primaryScreenHeight: primaryH)
        #expect(primaryAX == CGRect(x: 100, y: 100, width: 800, height: 500))
        #expect(CoordinateConverter.axToAppKit(primaryAX, primaryScreenHeight: primaryH) == primary)

        // Left secondary display (negative X)
        let leftDisplay = NSRect(x: -1440, y: 50, width: 1200, height: 700)
        let leftAX = CoordinateConverter.appKitToAX(leftDisplay, primaryScreenHeight: primaryH)
        #expect(leftAX == CGRect(x: -1440, y: 150, width: 1200, height: 700))
        #expect(CoordinateConverter.axToAppKit(leftAX, primaryScreenHeight: primaryH) == leftDisplay)

        // Right secondary display (X >= primary width)
        let rightDisplay = NSRect(x: 1512, y: 100, width: 1000, height: 600)
        let rightAX = CoordinateConverter.appKitToAX(rightDisplay, primaryScreenHeight: primaryH)
        #expect(rightAX == CGRect(x: 1512, y: 200, width: 1000, height: 600))
        #expect(CoordinateConverter.axToAppKit(rightAX, primaryScreenHeight: primaryH) == rightDisplay)

        // Display stacked ABOVE primary (AppKit y > primaryH -> AX y becomes negative)
        let topDisplay = NSRect(x: 0, y: 950, width: 1280, height: 720)
        let topAX = CoordinateConverter.appKitToAX(topDisplay, primaryScreenHeight: primaryH)
        #expect(topAX == CGRect(x: 0, y: -770, width: 1280, height: 720))
        #expect(CoordinateConverter.axToAppKit(topAX, primaryScreenHeight: primaryH) == topDisplay)

        // Display stacked BELOW primary (AppKit y < 0 -> AX y > primaryH)
        let bottomDisplay = NSRect(x: 0, y: -800, width: 1280, height: 600)
        let bottomAX = CoordinateConverter.appKitToAX(bottomDisplay, primaryScreenHeight: primaryH)
        #expect(bottomAX == CGRect(x: 0, y: 1100, width: 1280, height: 600))
        #expect(CoordinateConverter.axToAppKit(bottomAX, primaryScreenHeight: primaryH) == bottomDisplay)
    }
}

@Suite("QuotaInspector — Gemini")
struct GeminiQuotaInspectorTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    @Test("Parses forward-order View Usage popover labels")
    @MainActor
    func parsesForwardLabels() {
        let labels = [
            "Usage",
            "Gemini Models",
            "Weekly limit",
            "80% left",
            "Resets in 5d 12h",
            "5h limit",
            "95% left",
            "Resets in 3h 40m"
        ]

        let match = QuotaInspector.parseGeminiUsageLabels(labels, now: fixedNow)
        #expect(match != nil)
        #expect(match?.weeklyPercent == 80)
        #expect(match?.shortWindowPercent == 95)
        #expect(Int(match?.weeklyResetAt?.timeIntervalSince(fixedNow) ?? 0) == (5 * 86400 + 12 * 3600))
        #expect(Int(match?.shortWindowResetAt?.timeIntervalSince(fixedNow) ?? 0) == (3 * 3600 + 40 * 60))
    }

    @Test("Parses portal-first reversed DFS label order without swapping windows")
    @MainActor
    func parsesReversedDFSLabels() {
        let labels = [
            "Resets in 3h 40m",
            "95% left",
            "5h limit",
            "Resets in 5d 12h",
            "80% left",
            "Weekly limit",
            "Gemini Models"
        ]

        let match = QuotaInspector.parseGeminiUsageLabels(labels, now: fixedNow)
        #expect(match != nil)
        #expect(match?.weeklyPercent == 80)
        #expect(match?.shortWindowPercent == 95)
    }

    @Test("Rejects chat prose without structural popover anchors")
    @MainActor
    func ignoresChatTranscriptFalsePositives() {
        let chatLabels = [
            "You have 80% left",
            "80% left",
            "Resets in 3h 40m",
            "Random assistant reply"
        ]

        #expect(QuotaInspector.parseGeminiUsageLabels(chatLabels, now: fixedNow) == nil)
    }

    @Test("Sanity guard rejects multi-day reset assigned to 5h limit")
    @MainActor
    func guardsShortWindowAgainstMultiDayReset() {
        let labels = [
            "Gemini Models",
            "5h limit",
            "40% left",
            "Resets in 6d 11h"
        ]

        #expect(QuotaInspector.parseGeminiUsageLabels(labels, now: fixedNow) == nil)
    }
}

@Suite("QuotaInspector — Claude")
struct ClaudeQuotaInspectorTests {
    private static func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private static func makeDate(
        year: Int, month: Int, day: Int, hour: Int, minute: Int,
        calendar: Calendar = utcCalendar()
    ) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: 0))!
    }

    @Test("Parses English Settings -> Usage page and ignores Sonnet-only row")
    @MainActor
    func parsesEnglishUsagePage() {
        let cal = Self.utcCalendar()
        let now = Self.makeDate(year: 2026, month: 11, day: 30, hour: 10, minute: 0, calendar: cal)
        let labels = [
            "Settings",
            "Plan usage limits",
            "Current session",
            "Resets in 3 hr 42 min",
            "22% used",
            "Weekly limits",
            "All models",
            "Resets Thu 7:00 PM",
            "45% used",
            "Sonnet only",
            "90% used"
        ]

        let match = QuotaInspector.parseClaudeUsageLabels(labels, now: now, calendar: cal)
        #expect(match != nil)
        #expect(match?.shortWindowPercent == 78)
        #expect(Int(match?.shortWindowResetAt?.timeIntervalSince(now) ?? 0) == (3 * 3600 + 42 * 60))
        #expect(match?.weeklyPercent == 55)
        let expectedThu = Self.makeDate(year: 2026, month: 12, day: 3, hour: 19, minute: 0, calendar: cal)
        #expect(match?.weeklyResetAt == expectedThu)
    }

    @Test("Parses Simplified Chinese Settings -> Usage page")
    @MainActor
    func parsesChineseUsagePage() {
        let cal = Self.utcCalendar()
        let now = Self.makeDate(year: 2026, month: 11, day: 30, hour: 10, minute: 0, calendar: cal)
        let labels = [
            "计划使用限额",
            "当前会话",
            "2 小时 15 分钟后重置",
            "已使用 15%",
            "每周限额",
            "所有模型",
            "周四 19:00 重置",
            "已使用 30%"
        ]

        let match = QuotaInspector.parseClaudeUsageLabels(labels, now: now, calendar: cal)
        #expect(match != nil)
        #expect(match?.shortWindowPercent == 85)
        #expect(Int(match?.shortWindowResetAt?.timeIntervalSince(now) ?? 0) == (2 * 3600 + 15 * 60))
        #expect(match?.weeklyPercent == 70)
        #expect(match?.weeklyResetAt == Self.makeDate(year: 2026, month: 12, day: 3, hour: 19, minute: 0, calendar: cal))
    }

    @Test("Handles year rollover, leap-year Feb 29, rejects non-leap Feb 29 and Feb 30 without falling through")
    @MainActor
    func strictCalendarDateParsing() {
        let cal = Self.utcCalendar()

        // Cross-year rollover: Dec 30, 2026 -> Jan 2, 2027 19:00
        let dec30 = Self.makeDate(year: 2026, month: 12, day: 30, hour: 12, minute: 0, calendar: cal)
        let jan2 = QuotaInspector.parseClaudeResetTime("Resets Jan 2, 7:00 PM", now: dec30, calendar: cal)
        #expect(jan2 == Self.makeDate(year: 2027, month: 1, day: 2, hour: 19, minute: 0, calendar: cal))

        // Leap year 2028: Feb 25 -> Feb 29, 2028 19:00 is valid
        let feb25Leap = Self.makeDate(year: 2028, month: 2, day: 25, hour: 10, minute: 0, calendar: cal)
        let feb29Leap = QuotaInspector.parseClaudeResetTime("Resets Feb 29, 7:00 PM", now: feb25Leap, calendar: cal)
        #expect(feb29Leap == Self.makeDate(year: 2028, month: 2, day: 29, hour: 19, minute: 0, calendar: cal))

        // Non-leap year 2026: Feb 29 MUST return nil (never silently roll over to Mar 1 or fall through to same-day 7 PM!)
        let feb25NonLeap = Self.makeDate(year: 2026, month: 2, day: 25, hour: 10, minute: 0, calendar: cal)
        #expect(QuotaInspector.parseClaudeResetTime("Resets Feb 29, 7:00 PM", now: feb25NonLeap, calendar: cal) == nil)

        // Impossible calendar date Feb 30 MUST return nil (never fall through to same-day clock)
        #expect(QuotaInspector.parseClaudeResetTime("Resets Feb 30, 7:00 PM", now: feb25NonLeap, calendar: cal) == nil)

        // Same-day clock after current time vs next-day rollover when clock has passed
        let morning = Self.makeDate(year: 2026, month: 11, day: 30, hour: 10, minute: 0, calendar: cal)
        #expect(QuotaInspector.parseClaudeResetTime("Resets at 2:30 PM", now: morning, calendar: cal)
            == Self.makeDate(year: 2026, month: 11, day: 30, hour: 14, minute: 30, calendar: cal))
        let evening = Self.makeDate(year: 2026, month: 11, day: 30, hour: 16, minute: 0, calendar: cal)
        #expect(QuotaInspector.parseClaudeResetTime("Resets at 2:30 PM", now: evening, calendar: cal)
            == Self.makeDate(year: 2026, month: 12, day: 1, hour: 14, minute: 30, calendar: cal))
    }

    @Test("Handles DST spring-forward boundary cleanly in America/Los_Angeles")
    @MainActor
    func handlesDSTTransition() {
        var laCal = Calendar(identifier: .gregorian)
        laCal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        // March 7, 2026 22:00 PST (night before US DST spring-forward on March 8, 2026)
        let beforeDST = Self.makeDate(year: 2026, month: 3, day: 7, hour: 22, minute: 0, calendar: laCal)
        let parsed = QuotaInspector.parseClaudeResetTime("Resets at 3:30 AM", now: beforeDST, calendar: laCal)
        let expected = Self.makeDate(year: 2026, month: 3, day: 8, hour: 3, minute: 30, calendar: laCal)
        #expect(parsed == expected)
    }

    @Test("Rejects chat messages mentioning Current session without Usage page context")
    @MainActor
    func rejectsChatFalsePositive() {
        let cal = Self.utcCalendar()
        let now = Self.makeDate(year: 2026, month: 11, day: 30, hour: 10, minute: 0, calendar: cal)
        let labels = [
            "Current session",
            "22% used",
            "Resets in 2 hr 10 min"
        ]
        #expect(QuotaInspector.parseClaudeUsageLabels(labels, now: now, calendar: cal) == nil)
    }
}

@Suite("GeminiQuotaReader")
struct GeminiQuotaReaderTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    @Test("Parses agy CLI JSON envelope with preamble and rounds fractions")
    func parsesEnvelopeWithPreamble() throws {
        let raw = """
        [info] connecting to local session...
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {
                      "id": "gemini-5h",
                      "window": "5h",
                      "remaining_fraction": 0.896,
                      "reset_time": "2026-12-01T15:30:00.250Z"
                    },
                    {
                      "id": "gemini-weekly",
                      "window": "weekly",
                      "remaining_fraction": 0.654,
                      "reset_time": "2026-12-07T08:00:00Z"
                    }
                  ]
                }
              ]
            }
          }
        }
        """

        let quota = try GeminiQuotaReader.parseUsageJSON(Data(raw.utf8), now: fixedNow)
        #expect(quota.remainingPercent == 90)
        #expect(quota.weeklyRemainingPercent == 65)
        #expect(quota.resetAt != nil)
        #expect(quota.weeklyResetAt != nil)
        #expect(quota.source == GeminiQuotaReader.source)
        #expect(quota.weeklySource == GeminiQuotaReader.source)
    }

    @Test("Treats Unix epoch 1970 reset timestamp on unused bucket as nil")
    func treatsEpochResetAsNil() throws {
        let raw = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini",
                  "buckets": [
                    {
                      "id": "gemini-5h",
                      "window": "5h",
                      "remaining_fraction": 1.0,
                      "reset_time": "1970-01-01T00:00:00Z"
                    }
                  ]
                }
              ]
            }
          }
        }
        """

        let quota = try GeminiQuotaReader.parseUsageJSON(Data(raw.utf8), now: fixedNow)
        #expect(quota.remainingPercent == 100)
        #expect(quota.resetAt == nil)
    }

    @Test("Throws invalidOutput for out-of-range finite floats (e.g. 1e30 or -0.5) instead of trapping")
    func rejectsOutOfRangeFractionsWithoutCrash() {
        for badValue in ["1e30", "-0.5", "1.5"] {
            let raw = """
            {
              "status": "SUCCESS",
              "command": {
                "name": "/usage",
                "data": {
                  "groups": [
                    {
                      "name": "Gemini Models",
                      "buckets": [
                        {
                          "id": "gemini-5h",
                          "window": "5h",
                          "remaining_fraction": \(badValue),
                          "reset_time": "2026-12-01T15:30:00Z"
                        }
                      ]
                    }
                  ]
                }
              }
            }
            """
            #expect(throws: GeminiQuotaReader.ReadError.invalidOutput) {
                _ = try GeminiQuotaReader.parseUsageJSON(Data(raw.utf8), now: fixedNow)
            }
        }
    }

    @Test("Distinguishes invalidOutput vs missingQuota errors precisely")
    func distinguishesErrorCases() {
        #expect(throws: GeminiQuotaReader.ReadError.invalidOutput) {
            _ = try GeminiQuotaReader.parseUsageJSON(Data("not json at all".utf8), now: fixedNow)
        }

        let emptyGroups = """
        {"status": "SUCCESS", "command": {"name": "/usage", "data": {"groups": []}}}
        """
        #expect(throws: GeminiQuotaReader.ReadError.missingQuota) {
            _ = try GeminiQuotaReader.parseUsageJSON(Data(emptyGroups.utf8), now: fixedNow)
        }

        let wrongCommand = """
        {"status": "SUCCESS", "command": {"name": "/other", "data": {"groups": []}}}
        """
        #expect(throws: GeminiQuotaReader.ReadError.invalidOutput) {
            _ = try GeminiQuotaReader.parseUsageJSON(Data(wrongCommand.utf8), now: fixedNow)
        }
    }
}

@Suite("CodexQuotaReader")
struct CodexQuotaReaderTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    @Test("Parses dual-window JSON-RPC rateLimits response")
    func parsesDualWindowResponse() throws {
        let line = """
        {"id":1,"result":{"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":1760010800},"secondary":{"usedPercent":62,"windowDurationMins":10080,"resetsAt":1760300000}}}}}
        """
        let quota = try CodexQuotaReader.parseRateLimitsLine(Data(line.utf8), expectedId: 1, now: fixedNow)
        #expect(quota != nil)
        #expect(quota?.remainingPercent == 75)
        #expect(quota?.label == "5h")
        #expect(quota?.weeklyRemainingPercent == 38)
        #expect(quota?.source == CodexQuotaReader.source)
        #expect(quota?.weeklySource == CodexQuotaReader.source)
    }

    @Test("Maps single weekly window in primary slot into weeklyRemainingPercent")
    func handlesWeeklyOnlyPrimarySlot() throws {
        let line = """
        {"id":1,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":40,"windowDurationMins":10080,"resetsAt":1760300000}}}}
        """
        let quota = try CodexQuotaReader.parseRateLimitsLine(Data(line.utf8), expectedId: 1, now: fixedNow)
        #expect(quota != nil)
        #expect(quota?.remainingPercent == nil)
        #expect(quota?.weeklyRemainingPercent == 60)
    }

    @Test("Ignores notifications/other IDs, throws rejected on RPC error, throws invalidOutput on bad matching-ID schema")
    func handlesRPCNotificationsAndErrors() throws {
        let notification = #"{"method":"account/updated","params":{}}"#
        #expect(try CodexQuotaReader.parseRateLimitsLine(Data(notification.utf8), expectedId: 1, now: fixedNow) == nil)

        let otherId = #"{"id":0,"result":{}}"#
        #expect(try CodexQuotaReader.parseRateLimitsLine(Data(otherId.utf8), expectedId: 1, now: fixedNow) == nil)

        let rpcError = #"{"id":1,"error":{"code":-32000,"message":"Unauthorized"}}"#
        #expect(throws: CodexQuotaReader.ReadError.rejected) {
            _ = try CodexQuotaReader.parseRateLimitsLine(Data(rpcError.utf8), expectedId: 1, now: fixedNow)
        }

        let badSchema = #"{"id":1,"result":{"rateLimits":"unexpected_string"}}"#
        #expect(throws: CodexQuotaReader.ReadError.invalidOutput) {
            _ = try CodexQuotaReader.parseRateLimitsLine(Data(badSchema.utf8), expectedId: 1, now: fixedNow)
        }
    }
}

@Suite("ConfigStore, Models & Orchestrator State")
struct ModelsAndOrchestratorStateTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    @Test("ConfigStore distinguishes missing vs corrupt JSON and never overwrites corrupt disk file")
    @MainActor
    func configStorePreservesCorruptFile() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("iac-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fileURL = tmpDir.appendingPathComponent("providers.json")
        let store = ConfigStore(configURL: fileURL)

        // Missing file detected accurately
        if case .missingFile = store.loadResult() {
            // expected
        } else {
            Issue.record("Expected .missingFile when providers.json does not exist")
        }

        // Write deliberately corrupt JSON
        let brokenJSON = "{ \"version\": 1, \"providers\": [ INVALID"
        try Data(brokenJSON.utf8).write(to: fileURL)

        if case .failed = store.loadResult() {
            // expected
        } else {
            Issue.record("Expected .failed when providers.json has syntax error")
        }

        // loadOrInitialize MUST NOT overwrite the broken file on disk
        let result = store.loadOrInitialize()
        #expect(result.error != nil)
        let onDisk = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(onDisk == brokenJSON)
    }

    @Test("Manual short-window edit preserves weekly live-CLI expiry semantics")
    func manualShortEditPreservesWeeklyCLISource() {
        let pastReset = fixedNow.addingTimeInterval(-120)
        var quota = ProviderQuota(
            remainingPercent: 50,
            resetAt: pastReset,
            label: "5h",
            weeklyRemainingPercent: 30,
            weeklyResetAt: pastReset,
            weeklyLabel: "Wk",
            source: CodexQuotaReader.source,
            updatedAt: pastReset.addingTimeInterval(-3600)
        )

        // User edits only the short window manually
        quota.applyManualShortWindowEdit(remainingPercent: 80, resetAt: pastReset, now: pastReset.addingTimeInterval(-1800))

        // Short window follows manual semantics (past reset -> 100% / Reset)
        #expect(quota.effectiveRemainingPercent(now: fixedNow) == 100)
        #expect(quota.formattedCountdown(now: fixedNow) == L10n.t("已恢复", "Reset"))

        // Weekly window STILL follows live-CLI semantics (past reset -> nil / Syncing, NOT false 100%!)
        #expect(quota.effectiveWeeklyRemainingPercent(now: fixedNow) == nil)
        #expect(quota.formattedWeeklyCountdown(now: fixedNow) == L10n.t("待同步", "Syncing"))
    }

    @Test("Baseline comparison prevents same-second manual edits from being overwritten by background sync")
    func sameSecondBaselineProtection() {
        let initial = ProviderQuota(remainingPercent: 40, resetAt: fixedNow.addingTimeInterval(3600), source: CodexQuotaReader.source, updatedAt: fixedNow)
        let editedSameSecond = ProviderQuota(remainingPercent: 90, resetAt: fixedNow.addingTimeInterval(3600), source: "manual", updatedAt: fixedNow)

        #expect(WindowOrchestrator.shouldMergeFetchedQuota(currentOnDisk: initial, baseline: initial) == true)
        #expect(WindowOrchestrator.shouldMergeFetchedQuota(currentOnDisk: editedSameSecond, baseline: initial) == false)
    }

    @Test("Two-pass provider matching keeps dual-installed ChatGPT and Codex separate")
    func dualVariantProviderMatching() {
        let codex = AIProvider(
            id: "chatgpt", name: "Codex", kind: .nativeApp,
            bundleId: "com.openai.codex", alternateBundleIds: ["com.openai.chat"],
            appPath: "/Applications/Codex.app", url: nil, accentHex: "#10A37F", enabled: true
        )
        let standardChatGPT = AIProvider(
            id: "chatgpt-app", name: "ChatGPT", kind: .nativeApp,
            bundleId: "com.openai.chat", alternateBundleIds: nil,
            appPath: "/Applications/ChatGPT.app", url: nil, accentHex: "#10A37F", enabled: true
        )

        // Even though `codex` is first and lists `com.openai.chat` as alternate, exact primary match picks `standardChatGPT`!
        let matchedChat = WindowOrchestrator.bestMatchingProvider(
            in: [codex, standardChatGPT],
            bundleId: "com.openai.chat",
            bundlePath: "/Applications/ChatGPT.app"
        )
        #expect(matchedChat?.id == "chatgpt-app")

        // When only `codex` is configured, fallback alternateBundleIds still matches `com.openai.chat`
        let fallbackMatch = WindowOrchestrator.bestMatchingProvider(
            in: [codex],
            bundleId: "com.openai.chat",
            bundlePath: "/Applications/ChatGPT.app"
        )
        #expect(fallbackMatch?.id == "chatgpt")
    }

    @Test("Manual hide prevents auto-recovery in the same app context, and Cmd+1-9 respects frontmost context")
    func manualHideAndHotkeyPolicies() {
        // Same app still frontmost after ⌃⌥Space hide -> MUST NOT auto-pop back!
        #expect(WindowOrchestrator.shouldAutoRecoverVisibility(
            isTabBarVisible: false,
            isManuallyHidden: true,
            frontmostBundleId: "com.anthropic.claudefordesktop",
            manuallyHiddenBundleId: "com.anthropic.claudefordesktop"
        ) == false)

        // Switched to a different AI app -> auto-recovery allowed
        #expect(WindowOrchestrator.shouldAutoRecoverVisibility(
            isTabBarVisible: false,
            isManuallyHidden: true,
            frontmostBundleId: "com.google.GeminiMacOS",
            manuallyHiddenBundleId: "com.anthropic.claudefordesktop"
        ) == true)

        // Pinned tab bar visible while Safari is frontmost -> ⌘1–9 MUST stay disabled unless global mode is ON
        #expect(WindowOrchestrator.shouldEnableCommandShortcuts(
            globalEnabled: false,
            isTabBarVisible: true,
            isManagedContextFrontmost: false
        ) == false)
        #expect(WindowOrchestrator.shouldEnableCommandShortcuts(
            globalEnabled: false,
            isTabBarVisible: true,
            isManagedContextFrontmost: true
        ) == true)
        #expect(WindowOrchestrator.shouldEnableCommandShortcuts(
            globalEnabled: true,
            isTabBarVisible: false,
            isManagedContextFrontmost: false
        ) == true)
    }

    @Test("AddProviderValidation rejects empty-host URLs and produces collision-free IDs")
    func addProviderValidationChecks() {
        #expect(AddProviderValidation.isValidWebURL("https://") == false)
        #expect(AddProviderValidation.isValidWebURL("http://") == false)
        #expect(AddProviderValidation.isValidWebURL("javascript:alert(1)") == false)
        #expect(AddProviderValidation.isValidWebURL("file:///etc/passwd") == false)
        #expect(AddProviderValidation.isValidWebURL("https://chat.deepseek.com") == true)
        #expect(AddProviderValidation.isValidWebURL("http://localhost:3000") == true)

        let existing: Set<String> = ["deepseek", "deepseek-2"]
        #expect(AddProviderValidation.uniqueProviderId(for: "DeepSeek", existingIds: existing) == "deepseek-3")
        #expect(AddProviderValidation.uniqueProviderId(for: "Perplexity", existingIds: existing) == "perplexity")
    }

    @Test("Decodes legacy providers.json without glassStyle or globalCommandShortcuts and round-trips GlassStyle")
    func backwardsCompatibleSettingsDecoding() throws {
        let legacyJSON = """
        {
          "version": 1,
          "settings": {
            "layoutMode": "auto",
            "autoHideWhenUnrelatedAppActive": true,
            "autoAlignWindows": true,
            "tabBarHeight": 42,
            "stageManagerLeftMargin": 176
          },
          "providers": []
        }
        """

        let decoded = try JSONDecoder().decode(ChancellorConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.settings.glassStyle == .clear)
        #expect(decoded.settings.globalCommandShortcuts == false)

        var updated = decoded
        updated.settings.glassStyle = .regular
        let encoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(ChancellorConfig.self, from: encoded)
        #expect(roundTripped.settings.glassStyle == .regular)
    }
}
