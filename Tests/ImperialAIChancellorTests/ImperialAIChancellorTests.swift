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
        #expect(throws: GeminiQuotaReader.ReadError.notLocalCommand) {
            _ = try GeminiQuotaReader.parseUsageJSON(Data(wrongCommand.utf8), now: fixedNow)
        }
    }

    @Test("Rejects an unnamed slash command and a contradictory failed usage response")
    func requiresUsageCommandIdentity() {
        let unnamed = #"{"status":"SUCCESS","num_turns":0,"command":{"data":{"groups":[]}}}"#
        #expect(throws: GeminiQuotaReader.ReadError.notLocalCommand) {
            _ = try GeminiQuotaReader.parseUsageJSON(Data(unnamed.utf8), now: fixedNow)
        }
        let failed = #"{"status":"ERROR","num_turns":0,"command":{"name":"usage","data":{"groups":[]}}}"#
        for response in [failed, #"{"status":"ERROR","num_turns":0}"#, #"{"error":"network unavailable"}"#] {
            #expect(throws: GeminiQuotaReader.ReadError.invalidOutput) {
                _ = try GeminiQuotaReader.parseUsageJSON(Data(response.utf8), now: fixedNow)
            }
        }
    }

    @Test("Throws notLocalCommand if agy ran a model turn (num_turns > 0) or omitted command payload")
    func guardsAgainstNonLocalCommandSpendingTokens() {
        let modelTurn = """
        {
          "conversation_id": "abc-123",
          "status": "SUCCESS",
          "num_turns": 1,
          "response": "Here is your usage summary."
        }
        """
        #expect(throws: GeminiQuotaReader.ReadError.notLocalCommand) {
            _ = try GeminiQuotaReader.parseUsageJSON(Data(modelTurn.utf8), now: fixedNow)
        }

        let missingCommand = """
        {
          "status": "SUCCESS",
          "num_turns": 0,
          "response": "plain text"
        }
        """
        #expect(throws: GeminiQuotaReader.ReadError.notLocalCommand) {
            _ = try GeminiQuotaReader.parseUsageJSON(Data(missingCommand.utf8), now: fixedNow)
        }
    }

    @Test("Cached ISO-8601 formatter parses fractional and whole-second timestamps consistently across repeated calls")
    func parsesRepeatedISO8601TimestampsStably() throws {
        let raw = """
        {
          "status": "SUCCESS",
          "num_turns": 0,
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {"id": "gemini-5h", "window": "5h", "remaining_fraction": 0.75, "reset_time": "2026-12-01T15:30:00.500Z"},
                    {"id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.50, "reset_time": "2026-12-07T08:00:00Z"}
                  ]
                }
              ]
            }
          }
        }
        """
        let first = try GeminiQuotaReader.parseUsageJSON(Data(raw.utf8), now: fixedNow)
        let second = try GeminiQuotaReader.parseUsageJSON(Data(raw.utf8), now: fixedNow)
        #expect(first.resetAt != nil)
        #expect(first.weeklyResetAt != nil)
        #expect(first.resetAt == second.resetAt)
        #expect(first.weeklyResetAt == second.weeklyResetAt)
    }
}

@Suite("CodexQuotaReader")
struct CodexQuotaReaderTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    @Test("Quota probe inherits sign-in and proxy locations without unrelated variables")
    func limitsProbeEnvironment() {
        let environment = CodexQuotaReader.minimalEnvironment(from: [
            "HOME": "/users/example", "CODEX_HOME": "/profiles/example",
            "HTTPS_PROXY": "http://example.invalid:8080", "SSL_CERT_FILE": "/proxy/ca.pem",
            "PATH": "/unrelated/bin", "OPENAI_API_KEY": "fixture-only", "DYLD_INSERT_LIBRARIES": "/unrelated.dylib"
        ])
        #expect(environment["HOME"] == "/users/example")
        #expect(environment["CODEX_HOME"] == "/profiles/example")
        #expect(environment["HTTPS_PROXY"] == "http://example.invalid:8080")
        #expect(environment["SSL_CERT_FILE"] == "/proxy/ca.pem")
        #expect(environment["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(environment["OPENAI_API_KEY"] == nil)
        #expect(environment["DYLD_INSERT_LIBRARIES"] == nil)
    }

    @Test("Maps the installed app-server's signed-out error and backs off durable failures")
    func classifiesAuthenticationAndBackoff() {
        let signedOut = #"{"id":1,"error":{"code":-32603,"message":"codex account authentication required to read rate limits"}}"#
        #expect(throws: CodexQuotaReader.ReadError.notSignedIn) {
            _ = try CodexQuotaReader.parseRateLimitsLine(Data(signedOut.utf8), expectedId: 1, now: fixedNow)
        }
        #expect(CodexQuotaReader.ReadError.notSignedIn.passiveRetryDelay == 600)
        #expect(CodexQuotaReader.ReadError.untrustedBundle.passiveRetryDelay == 1800)
        #expect(CodexQuotaReader.ReadError.timeout.passiveRetryDelay == nil)
    }

    @Test("Codex probes reject a non-directory or a non-private SQLite home as launch errors")
    func checksPrivateSQLiteHome() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try CodexQuotaReader.ensurePrivateDirectory(directory)
        try CodexQuotaReader.ensurePrivateDirectory(directory)
        let occupied = directory.appendingPathComponent("file")
        try Data().write(to: occupied)
        #expect(throws: CodexQuotaReader.ReadError.launch) {
            try CodexQuotaReader.ensurePrivateDirectory(occupied)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        #expect(throws: CodexQuotaReader.ReadError.launch) {
            try CodexQuotaReader.ensurePrivateDirectory(directory)
        }
    }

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

        // User edits only the short window manually, after the weekly reset has already passed
        quota.applyManualShortWindowEdit(remainingPercent: 80, resetAt: pastReset)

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

@Suite("ClaudeQuotaReader")
@MainActor
struct ClaudeQuotaReaderTests {
    /// 2026-12-01 10:56 UTC (London is on UTC in December).
    private let fixedNow = ISO8601DateFormatter().date(from: "2026-12-01T10:56:00Z")!

    private func iso(_ string: String) -> Date {
        ISO8601DateFormatter().date(from: string)!
    }

    private func envelope(result: String, isError: Bool = false, localCommand: String? = "usage", numTurns: Int = 0) -> Data {
        var object: [String: Any] = ["type": "result", "subtype": "success", "is_error": isError, "num_turns": numTurns, "result": result]
        if let localCommand { object["local_command"] = localCommand }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    @Test("Parses the real claude -p /usage JSON envelope in the zone it names")
    func parsesRealEnvelope() throws {
        let text = """
        You are currently using your subscription to power your Claude Code usage

        Current session: 16% used · resets Dec 1 at 3:40pm (Europe/London)
        Current week (all models): 3% used · resets Dec 3 at 7am (Europe/London)

        What's contributing to your usage?
        Last 24h · 39 requests · 2 sessions
          46%  See what fills your context · run /context
        """
        let quota = try ClaudeQuotaReader.parseUsageOutput(envelope(result: text), now: fixedNow)
        #expect(quota.remainingPercent == 84)
        #expect(quota.resetAt == iso("2026-12-01T15:40:00Z"))
        #expect(quota.label == "5h")
        #expect(quota.weeklyRemainingPercent == 97)
        #expect(quota.weeklyResetAt == iso("2026-12-03T07:00:00Z"))
        #expect(quota.source == ClaudeQuotaReader.source)
        #expect(quota.weeklySource == ClaudeQuotaReader.source)
        #expect(quota.updatedAt == fixedNow)
    }

    @Test("Resolves reset clock in the CLI's named zone, not the Mac's")
    func usesNamedTimeZone() throws {
        let text = "Current session: 40% used · resets Dec 1 at 3:40pm (America/New_York)"
        let quota = try ClaudeQuotaReader.parseUsageText(text, now: fixedNow)
        #expect(quota.remainingPercent == 60)
        #expect(quota.resetAt == iso("2026-12-01T20:40:00Z"))
        #expect(quota.weeklyRemainingPercent == nil)
    }

    @Test("Prefers the all-models weekly row and ignores model-only rows")
    func ignoresModelSpecificWeeklyRows() throws {
        let text = """
        Current week (Sonnet only): 90% used · resets Dec 3 at 7am (Europe/London)
        Current week (all models): 25% used · resets Dec 3 at 7am (Europe/London)
        """
        let quota = try ClaudeQuotaReader.parseUsageText(text, now: fixedNow)
        #expect(quota.remainingPercent == nil)
        #expect(quota.weeklyRemainingPercent == 75)

        let plain = try ClaudeQuotaReader.parseUsageText("Current week: 10% used", now: fixedNow)
        #expect(plain.weeklyRemainingPercent == 90)
        #expect(plain.weeklyResetAt == nil)
    }

    @Test("Drops a stale or out-of-window reset but keeps the percentage")
    func dropsStaleReset() throws {
        // 9:00am already passed on Dec 1, so the parser rolls to next year: outside a 5h window.
        let text = "Current session: 50% used · resets Dec 1 at 9am (Europe/London)"
        let quota = try ClaudeQuotaReader.parseUsageText(text, now: fixedNow)
        #expect(quota.remainingPercent == 50)
        #expect(quota.resetAt == nil)
    }

    @Test("Maps sign-in, non-local, API-key and malformed output to precise errors")
    func mapsErrors() {
        #expect(throws: ClaudeQuotaReader.ReadError.notSignedIn) {
            _ = try ClaudeQuotaReader.parseUsageOutput(
                envelope(result: "Not logged in · Please run /login", isError: true), now: fixedNow)
        }
        #expect(throws: ClaudeQuotaReader.ReadError.rejected) {
            _ = try ClaudeQuotaReader.parseUsageOutput(envelope(result: "Server error", isError: true), now: fixedNow)
        }
        #expect(throws: ClaudeQuotaReader.ReadError.notLocalCommand) {
            _ = try ClaudeQuotaReader.parseUsageOutput(
                envelope(result: "Current session: 10% used", localCommand: nil), now: fixedNow)
        }
        #expect(throws: ClaudeQuotaReader.ReadError.missingQuota) {
            _ = try ClaudeQuotaReader.parseUsageOutput(
                envelope(result: "You are currently using API usage billing"), now: fixedNow)
        }
        #expect(throws: ClaudeQuotaReader.ReadError.invalidOutput) {
            _ = try ClaudeQuotaReader.parseUsageOutput(Data("not json".utf8), now: fixedNow)
        }
    }

    @Test("A failed exit reports sign-in when the envelope says so, otherwise the exit status")
    func interpretsExitStatus() throws {
        let signedOut = ClaudeQuotaReader.RawOutput(
            data: envelope(result: "Not logged in · Please run /login", isError: true),
            exitedCleanly: false, exitStatus: 1)
        #expect(throws: ClaudeQuotaReader.ReadError.notSignedIn) {
            _ = try ClaudeQuotaReader.interpret(signedOut, now: fixedNow)
        }

        let crashed = ClaudeQuotaReader.RawOutput(
            data: envelope(result: "Current session: 10% used"), exitedCleanly: false, exitStatus: 2)
        #expect(throws: ClaudeQuotaReader.ReadError.processFailed(2)) {
            _ = try ClaudeQuotaReader.interpret(crashed, now: fixedNow)
        }
        let networkFailure = ClaudeQuotaReader.RawOutput(
            data: Data(#"{"error":"network unavailable"}"#.utf8), exitedCleanly: false, exitStatus: 2)
        #expect(throws: ClaudeQuotaReader.ReadError.processFailed(2)) {
            _ = try ClaudeQuotaReader.interpret(networkFailure, now: fixedNow)
        }

        let ok = ClaudeQuotaReader.RawOutput(
            data: envelope(result: "Current session: 10% used"), exitedCleanly: true, exitStatus: 0)
        #expect(try ClaudeQuotaReader.interpret(ok, now: fixedNow).remainingPercent == 90)
    }

    @Test("Nonzero Claude turns stop polling even when marked as usage or the CLI exits nonzero")
    func detectsModelTurnDespiteUsageMarker() {
        let result = envelope(result: "Current session: 10% used", numTurns: 1)
        #expect(throws: ClaudeQuotaReader.ReadError.notLocalCommand) {
            _ = try ClaudeQuotaReader.parseUsageOutput(result, now: fixedNow)
        }
        #expect(throws: ClaudeQuotaReader.ReadError.notLocalCommand) {
            _ = try ClaudeQuotaReader.interpret(.init(data: result, exitedCleanly: false, exitStatus: 1), now: fixedNow)
        }
    }

    @Test("Claude CLI quotas wait for the next sync after a reset instead of showing a false 100%")
    func cliSourceIsLive() throws {
        let quota = try ClaudeQuotaReader.parseUsageText(
            "Current session: 70% used · resets Dec 1 at 3:40pm (Europe/London)", now: fixedNow)
        let afterReset = iso("2026-12-01T15:45:00Z")
        #expect(quota.effectiveRemainingPercent(now: afterReset) == nil)
        #expect(quota.formattedCountdown(now: afterReset) == L10n.t("待同步", "Syncing"))
    }
}

@Suite("Manual weekly quota edits")
struct ManualWeeklyEditTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    @Test("Setting weekly values keeps the short window's live source and values")
    func weeklyEditKeepsShortWindow() {
        var quota = ProviderQuota(
            remainingPercent: 40,
            resetAt: fixedNow.addingTimeInterval(3600),
            label: "5h",
            weeklyRemainingPercent: 70,
            weeklyResetAt: fixedNow.addingTimeInterval(86400),
            source: CodexQuotaReader.source,
            updatedAt: fixedNow.addingTimeInterval(-60)
        )
        let newReset = fixedNow.addingTimeInterval(3 * 86400)
        quota.applyManualWeeklyEdit(.set(remainingPercent: 55, resetAt: newReset))

        #expect(quota.weeklyRemainingPercent == 55)
        #expect(quota.weeklyResetAt == newReset)
        #expect(quota.weeklySource == "manual")
        #expect(quota.source == CodexQuotaReader.source)
        #expect(quota.remainingPercent == 40)
        // updatedAt records the last live reading, so a manual edit leaves it alone.
        #expect(quota.updatedAt == fixedNow.addingTimeInterval(-60))

        // Manual weekly semantics: once the reset passes it shows 100% / Reset rather than Syncing.
        #expect(quota.effectiveWeeklyRemainingPercent(now: newReset.addingTimeInterval(60)) == 100)
    }

    @Test("Re-entering the stored weekly values changes nothing")
    func identicalWeeklyEditIsNoOp() {
        let reset = fixedNow.addingTimeInterval(86400)
        let original = ProviderQuota(
            weeklyRemainingPercent: 70, weeklyResetAt: reset,
            source: GeminiQuotaReader.source, weeklySource: GeminiQuotaReader.source,
            updatedAt: fixedNow.addingTimeInterval(-60)
        )
        var quota = original
        quota.applyManualWeeklyEdit(.set(remainingPercent: 70, resetAt: reset))
        #expect(quota == original)
    }

    @Test("Clearing removes the weekly window only")
    func clearRemovesWeeklyWindow() {
        var quota = ProviderQuota(
            remainingPercent: 40, label: "5h",
            weeklyRemainingPercent: 70, weeklyResetAt: fixedNow.addingTimeInterval(86400), weeklyLabel: "Wk",
            source: "manual", weeklySource: "manual"
        )
        quota.applyManualWeeklyEdit(.clear)
        #expect(quota.weeklyRemainingPercent == nil)
        #expect(quota.weeklyResetAt == nil)
        #expect(quota.weeklySource == nil)
        #expect(quota.remainingPercent == 40)
        #expect(quota.compactPillText(now: fixedNow) == "5h 40%")
    }
}

@Suite("Review fixes (2026-12-01)")
struct ReviewFixTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    @Test("Bundled CLI containment rejects a symlink pointing to an executable outside the app")
    func checksResolvedBundleContainment() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bundle = directory.appendingPathComponent("Example.app")
        let nested = bundle.appendingPathComponent("cli")
        let outside = directory.appendingPathComponent("outside-cli")
        defer { try? fm.removeItem(at: directory) }
        try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
        try Data().write(to: nested)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: nested.path)
        #expect(BundleSecurityVerifier.isExecutableContained(nested, inside: bundle))
        #expect(BundleSecurityVerifier.verifiedVendorBundleExecutable(
            appURL: bundle, containing: nested, expectedTeamID: CodexQuotaReader.expectedTeamID) == nil)
        try fm.moveItem(at: nested, to: outside)
        try fm.createSymbolicLink(at: nested, withDestinationURL: outside)
        #expect(!BundleSecurityVerifier.isExecutableContained(nested, inside: bundle))
    }

    @Test("A short-window AX reading leaves the other CLI window awaiting refresh")
    func partialAccessibilityReadingKeepsWeeklyCLIState() {
        let lastCLIRead = fixedNow.addingTimeInterval(-300)
        var quota = ProviderQuota(remainingPercent: 40, weeklyRemainingPercent: 70,
                                  weeklyResetAt: fixedNow.addingTimeInterval(-60),
                                  source: ClaudeQuotaReader.source, updatedAt: lastCLIRead)
        quota.applyUIReading(ParsedQuotaMatch(shortWindowPercent: 20), resetTolerance: 0, now: fixedNow)
        #expect(quota.source == "ax_live")
        #expect(quota.weeklySource == ClaudeQuotaReader.source)
        #expect(quota.updatedAt == lastCLIRead)
        #expect(quota.effectiveWeeklyRemainingPercent(now: fixedNow) == nil)
        #expect(quota.formattedWeeklyCountdown(now: fixedNow) == L10n.t("待同步", "Syncing"))
    }

    @Test("A weekly-only sync resets the short editor fields to empty-window defaults")
    @MainActor
    func weeklyOnlyEditorSnapshot() {
        let quota = ProviderQuota(weeklyRemainingPercent: 60, weeklyResetAt: fixedNow.addingTimeInterval(24 * 3600))
        let fields = QuotaEditorView.shortFields(from: quota, now: fixedNow)
        #expect(fields.percent == 100)
        #expect(!fields.hasReset)
        #expect(fields.resetDate == fixedNow.addingTimeInterval(5 * 3600))
    }

    @Test("A manual weekly edit after a live 5h reset keeps the 5h window on Syncing, not its stale %")
    func manualWeeklyEditKeepsLiveShortWindowSyncing() {
        let shortReset = fixedNow.addingTimeInterval(-300)
        var quota = ProviderQuota(
            remainingPercent: 22, resetAt: shortReset, label: "5h",
            weeklyRemainingPercent: 80, weeklyResetAt: fixedNow.addingTimeInterval(86400),
            source: ClaudeQuotaReader.source, weeklySource: ClaudeQuotaReader.source,
            updatedAt: shortReset.addingTimeInterval(-600)
        )
        quota.applyManualEdit(ManualQuotaEdit(short: nil, weekly: .set(remainingPercent: 60, resetAt: nil)))

        #expect(quota.weeklyRemainingPercent == 60)
        #expect(quota.effectiveRemainingPercent(now: fixedNow) == nil)
        #expect(quota.formattedCountdown(now: fixedNow) == L10n.t("待同步", "Syncing"))
    }

    @Test("Saving with untouched 5h controls leaves a live 5h window exactly as synced")
    func untouchedShortControlsChangeNothing() {
        let original = ProviderQuota(
            remainingPercent: 46, resetAt: fixedNow.addingTimeInterval(-60), label: "5h",
            source: CodexQuotaReader.source, updatedAt: fixedNow.addingTimeInterval(-3600)
        )
        var quota = original
        quota.applyManualEdit(ManualQuotaEdit(short: nil, weekly: nil))
        #expect(quota == original)

        quota.applyManualEdit(ManualQuotaEdit(short: .init(remainingPercent: 70, resetAt: nil), weekly: nil))
        #expect(quota.remainingPercent == 70)
        #expect(quota.source == "manual")
    }

    @Test("Cancelling the caller reaches the detached CLI work")
    func cancellationReachesDetachedWork() async {
        let started = AsyncStream<Void>.makeStream()
        let caller = Task {
            try await WindowOrchestrator.runCancellableOffMain { () throws -> Bool in
                started.continuation.yield()
                let deadline = Date().addingTimeInterval(5)
                while Date() < deadline {
                    if Task.isCancelled { throw CancellationError() }
                    Thread.sleep(forTimeInterval: 0.01)
                }
                return false
            }
        }
        for await _ in started.stream { break }
        let cancelledAt = Date()
        caller.cancel()

        let outcome = await caller.result
        #expect(throws: CancellationError.self) { try outcome.get() }
        // The worker stopped promptly instead of running to its 5 s deadline.
        #expect(Date().timeIntervalSince(cancelledAt) < 2)
    }

    @Test("Usage surfaces follow the app's bundle ID, not the tab's id")
    func usageSurfaceByBundleId() {
        #expect(QuotaInspector.usageSurface(forBundleId: "com.anthropic.claudefordesktop") == .claudeUsagePage)
        #expect(QuotaInspector.usageSurface(forBundleId: "com.google.GeminiMacOS") == .geminiPopover)
        #expect(QuotaInspector.usageSurface(forBundleId: "com.openai.codex") == nil)
        #expect(QuotaInspector.usageSurface(forBundleId: nil) == nil)
    }

    @Test("Reset clock text is stable across repeated (cached-formatter) calls")
    func cachedClockFormatting() {
        var cal = Calendar.current
        cal.timeZone = .autoupdatingCurrent
        let reset = cal.date(bySettingHour: 23, minute: 30, second: 0, of: fixedNow)!
        let quota = ProviderQuota(remainingPercent: 50, resetAt: reset)
        let now = cal.date(bySettingHour: 8, minute: 0, second: 0, of: fixedNow)!
        #expect(quota.formattedResetClock(now: now) == "23:30")
        #expect(quota.formattedResetClock(now: now) == "23:30")
    }
}
