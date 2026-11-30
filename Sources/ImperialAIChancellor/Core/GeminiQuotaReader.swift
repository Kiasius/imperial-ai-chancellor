import Darwin
import Foundation

/// Reads the signed-in Gemini / Antigravity account quota in the background via the official
/// bundled `agy` CLI (`--print /usage --output-format json`), consuming zero model tokens.
enum GeminiQuotaReader {
    static let bundleID = "com.google.GeminiMacOS"
    static let source = "agy_cli"
    static let usagePage = "https://antigravity.google"

    @MainActor
    static func supports(_ provider: AIProvider) -> Bool {
        guard provider.kind == .nativeApp else { return false }
        if let appURL = provider.resolvedAppURL, executable(in: appURL) != nil {
            return true
        }
        return provider.resolvedBundleId == bundleID
    }

    static func executable(in appURL: URL) -> URL? {
        guard Bundle(url: appURL)?.bundleIdentifier == bundleID else { return nil }
        let candidate = appURL.appendingPathComponent("Contents/Helpers/agy")
        return FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : nil
    }

    enum ReadError: LocalizedError {
        case launch
        case timeout
        case notSignedIn
        case invalidOutput
        case missingQuota

        var errorDescription: String? {
            switch self {
            case .launch:
                return L10n.t("无法启动 Antigravity CLI（agy）。", "Failed to start the Antigravity CLI (agy).")
            case .timeout:
                return L10n.t("读取 Gemini 额度超时，请稍后重试。", "Timed out reading Gemini quota. Please try again.")
            case .notSignedIn:
                return L10n.t(
                    "Antigravity CLI 尚未登录，请在终端运行 \"/Applications/Gemini.app/Contents/Helpers/agy\" acp --login 完成一次登录。",
                    "Antigravity CLI is not signed in. Run \"/Applications/Gemini.app/Contents/Helpers/agy\" acp --login in Terminal once."
                )
            case .invalidOutput:
                return L10n.t("Antigravity CLI 返回格式异常，请稍后重试。", "Unexpected response format from Antigravity CLI. Please try again.")
            case .missingQuota:
                return L10n.t("当前 Antigravity 账户未返回 Gemini 额度分组。", "No Gemini quota group was returned for this Antigravity account.")
            }
        }
    }

    private struct Envelope: Decodable {
        let status: String?
        let command: CommandPayload?
    }

    private struct CommandPayload: Decodable {
        let name: String?
        let data: UsageData?
    }

    private struct UsageData: Decodable {
        let groups: [ModelGroup]?
    }

    private struct ModelGroup: Decodable {
        let name: String?
        let buckets: [Bucket]?
    }

    private struct Bucket: Decodable {
        let id: String?
        let name: String?
        let window: String?
        let remainingFraction: Double?
        let resetTime: String?

        enum CodingKeys: String, CodingKey {
            case id, name, window
            case remainingFraction = "remaining_fraction"
            case resetTime = "reset_time"
        }
    }

    static func read(executable: URL, timeout: TimeInterval = 18) throws -> ProviderQuota {
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        let process = Process()
        process.executableURL = executable
        process.arguments = ["--print", "/usage", "--output-format", "json", "--print-timeout", "14s"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw ReadError.launch
        }

        let outFD = stdoutPipe.fileHandleForReading.fileDescriptor
        let errFD = stderrPipe.fileHandleForReading.fileDescriptor
        let deadline = Date().addingTimeInterval(timeout)

        var outData = Data()
        var errData = Data()
        var outOpen = true
        var errOpen = true
        var buffer = [UInt8](repeating: 0, count: 4096)
        var timedOut = false

        defer {
            if process.isRunning { process.terminate() }
            for _ in 0..<10 where process.isRunning { Thread.sleep(forTimeInterval: 0.02) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }

        while outOpen || errOpen {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                timedOut = true
                break
            }

            var fds: [pollfd] = []
            if outOpen { fds.append(pollfd(fd: outFD, events: Int16(POLLIN | POLLHUP), revents: 0)) }
            if errOpen { fds.append(pollfd(fd: errFD, events: Int16(POLLIN | POLLHUP), revents: 0)) }

            let waitMs = Int32(max(1, min(250, Int(remaining * 1000))))
            let ready = fds.withUnsafeMutableBufferPointer { ptr -> Int32 in
                poll(ptr.baseAddress, nfds_t(ptr.count), waitMs)
            }
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 {
                // Early exit if agy prompted for interactive auth on stdout/stderr
                if containsAuthPrompt(outData) || containsAuthPrompt(errData) {
                    throw ReadError.notSignedIn
                }
                continue
            }

            for pfd in fds {
                guard pfd.revents != 0 else { continue }
                let n = Darwin.read(pfd.fd, &buffer, buffer.count)
                if n > 0 {
                    if pfd.fd == outFD {
                        outData.append(buffer, count: n)
                    } else {
                        errData.append(buffer, count: n)
                    }
                    if containsAuthPrompt(outData) || containsAuthPrompt(errData) {
                        throw ReadError.notSignedIn
                    }
                } else {
                    if pfd.fd == outFD { outOpen = false } else { errOpen = false }
                }
            }
        }

        if timedOut {
            throw ReadError.timeout
        }

        if containsAuthPrompt(outData) || containsAuthPrompt(errData) {
            throw ReadError.notSignedIn
        }

        return try parseUsageJSON(outData)
    }

    static func parseUsageJSON(_ data: Data, now: Date = Date()) throws -> ProviderQuota {
        // Trim any non-JSON preamble if present
        let jsonData: Data
        if let start = data.firstIndex(of: UInt8(ascii: "{")),
           let end = data.lastIndex(of: UInt8(ascii: "}")),
           start <= end {
            jsonData = data.subdata(in: start..<(end + 1))
        } else {
            throw ReadError.invalidOutput
        }

        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: jsonData)
        } catch {
            throw ReadError.invalidOutput
        }

        guard let groups = envelope.command?.data?.groups, !groups.isEmpty else {
            throw ReadError.missingQuota
        }

        let geminiGroup = groups.first(where: {
            ($0.name ?? "").lowercased().contains("gemini")
        }) ?? groups.first(where: { group in
            (group.buckets ?? []).contains(where: { ($0.id ?? "").lowercased().hasPrefix("gemini-") })
        })

        guard let buckets = geminiGroup?.buckets, !buckets.isEmpty else {
            throw ReadError.missingQuota
        }

        let fiveHourBucket = buckets.first(where: {
            ($0.window ?? "").lowercased() == "5h"
                || ($0.id ?? "").lowercased().contains("5h")
                || ($0.name ?? "").lowercased().contains("five hour")
        })
        let weeklyBucket = buckets.first(where: {
            ($0.window ?? "").lowercased() == "weekly"
                || ($0.id ?? "").lowercased().contains("weekly")
                || ($0.name ?? "").lowercased().contains("weekly")
        })

        let shortPct = percentFromFraction(fiveHourBucket?.remainingFraction)
        let shortReset = parseResetDate(fiveHourBucket?.resetTime)
        let weeklyPct = percentFromFraction(weeklyBucket?.remainingFraction)
        let weeklyReset = parseResetDate(weeklyBucket?.resetTime)

        guard shortPct != nil || weeklyPct != nil else {
            throw ReadError.missingQuota
        }

        return ProviderQuota(
            remainingPercent: shortPct,
            resetAt: shortReset,
            label: shortPct != nil ? "5h" : nil,
            weeklyRemainingPercent: weeklyPct,
            weeklyResetAt: weeklyReset,
            weeklyLabel: weeklyPct != nil ? L10n.t("周", "Wk") : nil,
            source: source,
            updatedAt: now,
            usageURL: usagePage
        )
    }

    // MARK: - Helpers

    private static func percentFromFraction(_ fraction: Double?) -> Int? {
        guard let fraction, fraction.isFinite else { return nil }
        return max(0, min(100, Int((fraction * 100.0).rounded())))
    }

    private static func parseResetDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var parsed = iso.date(from: raw)
        if parsed == nil {
            iso.formatOptions = [.withInternetDateTime]
            parsed = iso.date(from: raw)
        }
        guard let date = parsed, date.timeIntervalSince1970 > 60 else {
            // Treat 1970-01-01T00:00:00Z (unused 100% bucket) as no active reset timer
            return nil
        }
        return date
    }

    private static func containsAuthPrompt(_ data: Data) -> Bool {
        guard !data.isEmpty, let str = String(data: data, encoding: .utf8)?.lowercased() else { return false }
        return str.contains("authentication required")
            || str.contains("please sign in")
            || str.contains("accounts.google.com/o/oauth2")
    }
}
