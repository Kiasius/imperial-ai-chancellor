import Foundation
import Testing
@testable import ImperialAIChancellor

@Suite("CoordinateConverter")
struct CoordinateConverterTests {
    @Test("AppKit <-> AX coordinate round-trip preserves origin and size")
    @MainActor
    func roundTripPreservesRect() {
        let samples: [NSRect] = [
            NSRect(x: 0, y: 0, width: 1280, height: 800),
            NSRect(x: 180, y: 120, width: 1024, height: 720),
            NSRect(x: -1440, y: 50, width: 1440, height: 900)
        ]

        for rect in samples {
            let ax = CoordinateConverter.appKitToAX(rect)
            let restored = CoordinateConverter.axToAppKit(ax)
            #expect(abs(restored.origin.x - rect.origin.x) < 0.001)
            #expect(abs(restored.origin.y - rect.origin.y) < 0.001)
            #expect(abs(restored.width - rect.width) < 0.001)
            #expect(abs(restored.height - rect.height) < 0.001)
        }
    }

    @Test("AppKit top edge maps to AX top-left origin relative to primary screen height")
    @MainActor
    func flipsVerticalAxis() {
        let primaryH = CoordinateConverter.primaryScreenHeight
        let appKitRect = NSRect(x: 100, y: 150, width: 800, height: 500)
        let axRect = CoordinateConverter.appKitToAX(appKitRect)
        #expect(abs(axRect.origin.y - (primaryH - 650)) < 0.001)
        #expect(axRect.origin.x == 100)
        #expect(axRect.size == appKitRect.size)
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

        let match = QuotaInspector.parseGeminiUsageLabels(chatLabels, now: fixedNow)
        #expect(match == nil)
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

        let match = QuotaInspector.parseGeminiUsageLabels(labels, now: fixedNow)
        #expect(match == nil)
    }
}

@Suite("QuotaInspector — Claude")
struct ClaudeQuotaInspectorTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    @Test("Parses English Settings -> Usage page and ignores Sonnet-only row")
    @MainActor
    func parsesEnglishUsagePage() {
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

        let match = QuotaInspector.parseClaudeUsageLabels(labels, now: fixedNow)
        #expect(match != nil)
        #expect(match?.shortWindowPercent == 78)
        #expect(Int(match?.shortWindowResetAt?.timeIntervalSince(fixedNow) ?? 0) == (3 * 3600 + 42 * 60))
        #expect(match?.weeklyPercent == 55)
        #expect(match?.weeklyResetAt != nil)
        #expect((match?.weeklyResetAt ?? .distantPast) > fixedNow)
    }

    @Test("Parses Simplified Chinese Settings -> Usage page")
    @MainActor
    func parsesChineseUsagePage() {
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

        let match = QuotaInspector.parseClaudeUsageLabels(labels, now: fixedNow)
        #expect(match != nil)
        #expect(match?.shortWindowPercent == 85)
        #expect(Int(match?.shortWindowResetAt?.timeIntervalSince(fixedNow) ?? 0) == (2 * 3600 + 15 * 60))
        #expect(match?.weeklyPercent == 70)
        #expect(match?.weeklyResetAt != nil)
    }

    @Test("Parses month/day and same-day clock reset strings")
    @MainActor
    func parsesResetTimeFormats() {
        let decReset = QuotaInspector.parseClaudeResetTime("Resets Dec 4, 7:00 PM", now: fixedNow)
        #expect(decReset != nil)
        #expect((decReset ?? .distantPast) > fixedNow)

        let sameDay = QuotaInspector.parseClaudeResetTime("Resets at 2:30 PM", now: fixedNow)
        #expect(sameDay != nil)
        #expect((sameDay ?? .distantPast) > fixedNow)

        let nonReset = QuotaInspector.parseClaudeResetTime("Today at 2:30 PM", now: fixedNow)
        #expect(nonReset == nil)
    }

    @Test("Rejects chat messages mentioning Current session without Usage page context")
    @MainActor
    func rejectsChatFalsePositive() {
        let labels = [
            "Current session",
            "22% used",
            "Resets in 2 hr 10 min"
        ]
        #expect(QuotaInspector.parseClaudeUsageLabels(labels, now: fixedNow) == nil)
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
          "status": "ok",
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
    }

    @Test("Treats Unix epoch 1970 reset timestamp on unused bucket as nil")
    func treatsEpochResetAsNil() throws {
        let raw = """
        {
          "status": "ok",
          "command": {
            "name": "/usage",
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

    @Test("Throws invalidOutput on non-JSON input and missingQuota when Gemini group absent")
    func throwsOnMalformedOrEmptyOutput() {
        #expect(throws: GeminiQuotaReader.ReadError.self) {
            _ = try GeminiQuotaReader.parseUsageJSON(Data("not json at all".utf8), now: fixedNow)
        }

        let emptyGroups = """
        {"status": "ok", "command": {"name": "/usage", "data": {"groups": []}}}
        """
        #expect(throws: GeminiQuotaReader.ReadError.self) {
            _ = try GeminiQuotaReader.parseUsageJSON(Data(emptyGroups.utf8), now: fixedNow)
        }
    }
}

@Suite("ProviderQuota & Config Models")
struct ModelsTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    @Test("Formats day/hour/minute countdowns cleanly")
    func formatsCountdowns() {
        let qDays = ProviderQuota(
            remainingPercent: 40,
            resetAt: fixedNow.addingTimeInterval(3 * 86400 + 16 * 3600 + 120),
            source: "manual"
        )
        #expect(qDays.formattedCountdown(now: fixedNow) == "3d16h")

        let qHours = ProviderQuota(
            remainingPercent: 80,
            resetAt: fixedNow.addingTimeInterval(4 * 3600 + 49 * 60 + 10),
            source: "manual"
        )
        #expect(qHours.formattedCountdown(now: fixedNow) == "4h49m")

        let qSubMinute = ProviderQuota(
            remainingPercent: 10,
            resetAt: fixedNow.addingTimeInterval(25),
            source: "manual"
        )
        #expect(qSubMinute.formattedCountdown(now: fixedNow) == "1m")
    }

    @Test("Distinguishes expired manual quota (auto-100%) from live CLI quota awaiting refresh")
    func expiredQuotaSemantics() {
        let pastReset = fixedNow.addingTimeInterval(-120)

        let manualExpired = ProviderQuota(
            remainingPercent: 20,
            resetAt: pastReset,
            source: "manual",
            updatedAt: pastReset.addingTimeInterval(-3600)
        )
        #expect(manualExpired.effectiveRemainingPercent(now: fixedNow) == 100)
        #expect(manualExpired.formattedCountdown(now: fixedNow) == L10n.t("已恢复", "Reset"))

        let cliExpired = ProviderQuota(
            remainingPercent: 0,
            resetAt: pastReset,
            source: CodexQuotaReader.source,
            updatedAt: pastReset.addingTimeInterval(-3600)
        )
        #expect(cliExpired.effectiveRemainingPercent(now: fixedNow) == nil)
        #expect(cliExpired.formattedCountdown(now: fixedNow) == L10n.t("待同步", "Syncing"))
    }

    @Test("Decodes legacy providers.json without glassStyle or globalCommandShortcuts")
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
    }

    @Test("Round-trips regular GlassStyle cleanly")
    func roundTripsGlassStyle() throws {
        var config = ChancellorConfig.fallback
        config.settings.glassStyle = .regular
        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ChancellorConfig.self, from: encoded)
        #expect(decoded.settings.glassStyle == .regular)
    }
}
