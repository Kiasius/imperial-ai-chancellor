import Darwin
import Foundation

/// Reads the signed-in Gemini / Antigravity account quota in the background via the official
/// bundled `agy` CLI (`--disable-slash-commands=false --print /usage --output-format json`),
/// consuming zero model tokens when handled as a built-in `/usage` slash command.
enum GeminiQuotaReader {
    static let bundleID = "com.google.GeminiMacOS"
    static let expectedTeamID = "EQHXZ8M8AV"
    static let source = "agy_cli"
    static let usagePage = "https://antigravity.google"
    private static let defaultCLIPath = "/Applications/Gemini.app/Contents/Helpers/agy"
    private static let maxOutputBytes = 1_048_576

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
        return BundleSecurityVerifier.isExecutableContained(candidate, inside: appURL) ? candidate : nil
    }

    enum ReadError: LocalizedError, Equatable {
        case untrustedBundle
        case launch
        case ioError
        case timeout
        case cancelled
        case notSignedIn(cliPath: String)
        case processFailed(Int32)
        case invalidOutput
        case missingQuota

        var errorDescription: String? {
            switch self {
            case .untrustedBundle:
                return L10n.t(
                    "Gemini 应用签名校验未通过，已跳过自动执行内置 Antigravity CLI。",
                    "Gemini bundle code-signature verification failed; skipped executing bundled Antigravity CLI."
                )
            case .launch:
                return L10n.t("无法启动 Antigravity CLI（agy）。", "Failed to start the Antigravity CLI (agy).")
            case .ioError:
                return L10n.t("读取 Antigravity CLI 输出时发生管道错误。", "Pipe I/O error while reading Antigravity CLI output.")
            case .timeout:
                return L10n.t("读取 Gemini 额度超时，请稍后重试。", "Timed out reading Gemini quota. Please try again.")
            case .cancelled:
                return L10n.t("已取消读取 Gemini 额度。", "Gemini quota sync was cancelled.")
            case let .notSignedIn(cliPath):
                return L10n.t(
                    "Antigravity CLI 尚未登录，请在终端运行 \"\(cliPath)\" acp --login 完成一次登录。",
                    "Antigravity CLI is not signed in. Run \"\(cliPath)\" acp --login in Terminal once."
                )
            case let .processFailed(code):
                return L10n.t(
                    "Antigravity CLI 异常退出（退出码 \(code)），请检查登录状态和网络。",
                    "Antigravity CLI exited with status \(code). Check your sign-in state and network."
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

    static func read(executable: URL, appURL: URL? = nil, timeout: TimeInterval = 18) throws -> ProviderQuota {
        if Task.isCancelled { throw ReadError.cancelled }

        if let appURL {
            guard BundleSecurityVerifier.verifyVendorBundle(
                appURL: appURL,
                containing: executable,
                expectedTeamID: expectedTeamID
            ) else {
                throw ReadError.untrustedBundle
            }
        }

        let cliPath = executable.path.isEmpty ? defaultCLIPath : executable.path
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        let process = Process()
        process.executableURL = executable
        process.arguments = [
            "--disable-slash-commands=false",
            "--print", "/usage",
            "--output-format", "json",
            "--print-timeout", "14s"
        ]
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
        let deadline = DispatchTime.now() + timeout

        var outData = Data()
        var errData = Data()
        var outOpen = true
        var errOpen = true
        var buffer = [UInt8](repeating: 0, count: 4096)

        defer {
            if process.isRunning { process.terminate() }
            for _ in 0..<10 where process.isRunning { Thread.sleep(forTimeInterval: 0.02) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }

        while outOpen || errOpen {
            if Task.isCancelled { throw ReadError.cancelled }
            let nowNs = DispatchTime.now().uptimeNanoseconds
            if nowNs >= deadline.uptimeNanoseconds {
                throw ReadError.timeout
            }

            var fds: [pollfd] = []
            if outOpen { fds.append(pollfd(fd: outFD, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)) }
            if errOpen { fds.append(pollfd(fd: errFD, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)) }

            let remainingMs = Int32(min(200, max(1, (deadline.uptimeNanoseconds - nowNs + 999_999) / 1_000_000)))
            let ready = fds.withUnsafeMutableBufferPointer { ptr -> Int32 in
                poll(ptr.baseAddress, nfds_t(ptr.count), remainingMs)
            }
            if ready < 0 {
                if errno == EINTR { continue }
                throw ReadError.ioError
            }
            if ready == 0 {
                continue
            }

            for pfd in fds {
                guard pfd.revents != 0 else { continue }
                if (pfd.revents & Int16(POLLNVAL | POLLERR)) != 0 {
                    throw ReadError.ioError
                }

                let n = Darwin.read(pfd.fd, &buffer, buffer.count)
                if n > 0 {
                    if pfd.fd == outFD {
                        guard outData.count + n <= maxOutputBytes else { throw ReadError.invalidOutput }
                        outData.append(buffer, count: n)
                        if containsAuthPrompt(tailSlice(of: outData)) {
                            throw ReadError.notSignedIn(cliPath: cliPath)
                        }
                    } else {
                        guard errData.count + n <= maxOutputBytes else { throw ReadError.invalidOutput }
                        errData.append(buffer, count: n)
                        if containsAuthPrompt(tailSlice(of: errData)) {
                            throw ReadError.notSignedIn(cliPath: cliPath)
                        }
                    }
                } else if n == 0 {
                    if pfd.fd == outFD { outOpen = false } else { errOpen = false }
                } else {
                    if errno == EINTR { continue }
                    throw ReadError.ioError
                }
            }
        }

        // Wait for clean exit within the remaining monotonic deadline before trusting stdout.
        while process.isRunning {
            if Task.isCancelled { throw ReadError.cancelled }
            if DispatchTime.now().uptimeNanoseconds >= deadline.uptimeNanoseconds {
                throw ReadError.timeout
            }
            Thread.sleep(forTimeInterval: 0.02)
        }

        if containsAuthPrompt(tailSlice(of: outData)) || containsAuthPrompt(tailSlice(of: errData)) {
            throw ReadError.notSignedIn(cliPath: cliPath)
        }

        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw ReadError.processFailed(process.terminationStatus)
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

        if let cmdName = envelope.command?.name?.lowercased(), !cmdName.isEmpty,
           cmdName != "usage" && cmdName != "/usage" {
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

        let shortPct = try percentFromFraction(fiveHourBucket?.remainingFraction)
        let shortReset = parseResetDate(fiveHourBucket?.resetTime)
        let weeklyPct = try percentFromFraction(weeklyBucket?.remainingFraction)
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
            weeklySource: weeklyPct != nil ? source : nil,
            updatedAt: now,
            usageURL: usagePage
        )
    }

    // MARK: - Helpers

    /// Validates fraction in `Double` space (`0.0...1.0`) BEFORE converting to `Int` so out-of-range
    /// values (such as `1e30` or `-0.5`) can never trap the host process.
    private static func percentFromFraction(_ fraction: Double?) throws -> Int? {
        guard let fraction else { return nil }
        guard fraction.isFinite, fraction >= 0.0, fraction <= 1.0 else {
            throw ReadError.invalidOutput
        }
        return Int((fraction * 100.0).rounded())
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

    private static func tailSlice(of data: Data, maxBytes: Int = 4096) -> Data {
        guard data.count > maxBytes else { return data }
        return data.suffix(maxBytes)
    }

    private static func containsAuthPrompt(_ data: Data) -> Bool {
        guard !data.isEmpty, let str = String(data: data, encoding: .utf8)?.lowercased() else { return false }
        return str.contains("authentication required")
            || str.contains("please sign in")
            || str.contains("accounts.google.com/o/oauth2")
    }
}
