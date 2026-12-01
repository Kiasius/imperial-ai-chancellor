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
        /// The CLI did not answer `/usage` as a local zero-turn command, which would risk spending tokens.
        case notLocalCommand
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
            case .notLocalCommand:
                return L10n.t(
                    "此版本的 Antigravity CLI 未将 /usage 作为本地命令处理，为避免消耗额度已暂停自动同步。",
                    "This Antigravity CLI version did not handle /usage as a local command. Auto-sync has been paused to avoid further quota use."
                )
            case .missingQuota:
                return L10n.t("当前 Antigravity 账户未返回 Gemini 额度分组。", "No Gemini quota group was returned for this Antigravity account.")
            }
        }
    }

    private struct Envelope: Decodable {
        let status: String?
        let numTurns: Int?
        let command: CommandPayload?

        enum CodingKeys: String, CodingKey {
            case status, command
            case numTurns = "num_turns"
        }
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

    /// Empty private working directory so `agy` never loads workspace rules, hooks or MCP servers during quota probes.
    static var probeDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ImperialAIChancellor", isDirectory: true)
            .appendingPathComponent("gemini-usage-probe", isDirectory: true)
    }

    private static func ensureProbeDirectory() throws -> URL {
        let dir = probeDirectory
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    private static func minimalEnvironment() -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let passthrough = [
            "HOME", "USER", "LOGNAME", "TMPDIR", "LANG",
            "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME",
            "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "https_proxy", "http_proxy", "no_proxy"
        ]
        for key in passthrough {
            if let value = inherited[key] { env[key] = value }
        }
        return env
    }

    static func read(executable: URL, appURL: URL? = nil, timeout: TimeInterval = 18) throws -> ProviderQuota {
        if Task.isCancelled { throw ReadError.cancelled }

        let executableToRun: URL
        if let appURL {
            guard let verified = BundleSecurityVerifier.verifiedVendorBundleExecutable(
                appURL: appURL,
                containing: executable,
                expectedTeamID: expectedTeamID
            ) else {
                throw ReadError.untrustedBundle
            }
            executableToRun = verified
        } else {
            executableToRun = executable
        }

        // Never fall back to the app's own cwd: in a repo checkout `agy` would load workspace rules and MCP servers.
        let workDir: URL
        do {
            workDir = try ensureProbeDirectory()
        } catch {
            throw ReadError.launch
        }

        let cliPath = executable.path.isEmpty ? defaultCLIPath : executable.path
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        let process = Process()
        process.executableURL = executableToRun
        process.arguments = [
            "--disable-slash-commands=false",
            "--print", "/usage",
            "--output-format", "json",
            "--print-timeout", "14s"
        ]
        process.currentDirectoryURL = workDir
        process.environment = minimalEnvironment()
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

        let parsed = Result { try parseUsageJSON(outData) }
        if case let .failure(error as ReadError) = parsed, error == .notLocalCommand { throw error }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw ReadError.processFailed(process.terminationStatus)
        }

        return try parsed.get()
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

        // Guard against any future CLI change where `/usage` triggers a real LLM turn instead of a local command.
        if let turns = envelope.numTurns, turns != 0 {
            throw ReadError.notLocalCommand
        }
        if let status = envelope.status, status != "SUCCESS" {
            throw ReadError.invalidOutput
        }
        guard envelope.status != nil || envelope.command != nil || envelope.numTurns != nil else {
            throw ReadError.invalidOutput
        }
        guard let command = envelope.command,
              let commandName = command.name?.lowercased(),
              commandName == "usage" || commandName == "/usage" else {
            throw ReadError.notLocalCommand
        }
        guard let groups = command.data?.groups, !groups.isEmpty else {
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

    private static let isoFormatterCache = ISO8601FormatterCache()

    private static func parseResetDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        guard let date = isoFormatterCache.parse(raw), date.timeIntervalSince1970 > 60 else {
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
        guard !data.isEmpty else { return false }
        let str = String(decoding: data, as: UTF8.self).lowercased()
        return str.contains("authentication required")
            || str.contains("please sign in")
            || str.contains("accounts.google.com/o/oauth2")
    }
}

/// Lock-protected reusable ISO-8601 parsers (avoids allocating `ISO8601DateFormatter` on every bucket).
private final class ISO8601FormatterCache: @unchecked Sendable {
    private let lock = NSLock()
    private let withFractional: ISO8601DateFormatter
    private let wholeSeconds: ISO8601DateFormatter

    init() {
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.withFractional = frac

        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        self.wholeSeconds = whole
    }

    func parse(_ raw: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return withFractional.date(from: raw) ?? wholeSeconds.date(from: raw)
    }
}
