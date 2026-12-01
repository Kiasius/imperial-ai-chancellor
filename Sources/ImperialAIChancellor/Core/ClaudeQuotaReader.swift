import Darwin
import Foundation

/// Reads the signed-in Claude subscription limits in the background via the official Claude Code CLI
/// (`claude -p /usage --output-format json`).
///
/// `/usage` is a local Claude Code command: it reports plan limits without starting a model turn, so it
/// consumes zero tokens (the result envelope reports `num_turns: 0` and `local_command: "usage"`). The CLI
/// uses its own sign-in (`claude auth login`); this app never reads Claude's Keychain items or cookies.
enum ClaudeQuotaReader {
    static let bundleID = "com.anthropic.claudefordesktop"
    static let expectedTeamID = "Q6L2SF6YDW"
    static let source = "claude_cli"
    static let usagePage = "https://claude.ai/settings/usage"
    private static let maxOutputBytes = 1_048_576

    /// `--setting-sources project` run from an empty private folder keeps the user's hooks, plugins and
    /// MCP servers from starting on every background check; `--no-session-persistence` keeps the check
    /// out of the user's session history.
    static let arguments = [
        "-p", "/usage",
        "--output-format", "json",
        "--no-session-persistence",
        "--strict-mcp-config",
        "--setting-sources", "project"
    ]

    @MainActor
    static func supports(_ provider: AIProvider) -> Bool {
        guard provider.kind == .nativeApp else { return false }
        return provider.resolvedBundleId == bundleID || provider.bundleId == bundleID
    }

    /// Install locations of the native Claude Code CLI, in the order the official installers use them.
    static func candidateExecutables(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [
            home.appendingPathComponent(".local/bin/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude")
        ]
    }

    static func locateExecutable() -> URL? {
        candidateExecutables().first { candidate in
            FileManager.default.isExecutableFile(atPath: candidate.resolvingSymlinksInPath().path)
        }
    }

    enum ReadError: LocalizedError, Equatable {
        case executableNotFound
        case untrustedBinary
        case launch
        case ioError
        case timeout
        case cancelled
        case notSignedIn
        case rejected
        case processFailed(Int32)
        case invalidOutput
        /// The CLI answered `/usage` with something other than its local command, which would mean a model turn.
        case notLocalCommand
        case missingQuota

        var errorDescription: String? {
            switch self {
            case .executableNotFound:
                return L10n.t(
                    "未找到 Claude Code CLI（claude）。安装后在终端运行 claude auth login 登录一次即可自动同步。",
                    "Claude Code CLI (claude) not found. Install it, then run claude auth login once in Terminal to enable sync."
                )
            case .untrustedBinary:
                return L10n.t(
                    "Claude Code CLI 签名校验未通过（需 Anthropic 开发者签名），已跳过自动执行。",
                    "Claude Code CLI code-signature check failed (Anthropic signature required); skipped running it."
                )
            case .launch:
                return L10n.t("无法启动 Claude Code CLI。", "Failed to start the Claude Code CLI.")
            case .ioError:
                return L10n.t("读取 Claude Code CLI 输出时发生管道错误。", "Pipe I/O error while reading Claude Code CLI output.")
            case .timeout:
                return L10n.t("读取 Claude 额度超时，请稍后重试。", "Timed out reading Claude quota. Please try again.")
            case .cancelled:
                return L10n.t("已取消读取 Claude 额度。", "Claude quota sync was cancelled.")
            case .notSignedIn:
                return L10n.t(
                    "Claude Code CLI 尚未登录，请在终端运行 claude auth login 完成一次登录。",
                    "Claude Code CLI is not signed in. Run claude auth login in Terminal once."
                )
            case .rejected:
                return L10n.t("Claude Code CLI 拒绝了 /usage 请求，请检查登录状态和网络。", "Claude Code CLI rejected the /usage request. Check your sign-in state and network.")
            case let .processFailed(code):
                return L10n.t(
                    "Claude Code CLI 异常退出（退出码 \(code)），请检查登录状态和网络。",
                    "Claude Code CLI exited with status \(code). Check your sign-in state and network."
                )
            case .invalidOutput:
                return L10n.t("Claude Code CLI 返回格式异常，请稍后重试。", "Unexpected response format from Claude Code CLI. Please try again.")
            case .notLocalCommand:
                return L10n.t(
                    "此版本的 Claude Code 未把 /usage 作为本地命令处理，为避免消耗额度已暂停自动同步。",
                    "This Claude Code version did not handle /usage as a local command. Auto-sync has been paused to avoid further quota use."
                )
            case .missingQuota:
                return L10n.t(
                    "Claude Code 未返回订阅额度（仅 Claude 订阅账户提供 5 小时与每周限额）。",
                    "Claude Code reported no subscription limits (5-hour and weekly limits apply to Claude subscription accounts only)."
                )
            }
        }
    }

    private struct ResultEnvelope: Decodable {
        let type: String?
        let isError: Bool?
        let result: String?
        let localCommand: String?
        let numTurns: Int?

        enum CodingKeys: String, CodingKey {
            case type, result
            case isError = "is_error"
            case localCommand = "local_command"
            case numTurns = "num_turns"
        }
    }

    // MARK: - CLI Execution

    /// What one CLI run produced. Parsing happens on the main actor because it reuses `QuotaInspector`.
    struct RawOutput: Sendable {
        let data: Data
        let exitedCleanly: Bool
        let exitStatus: Int32
    }

    /// Spawns the verified CLI off the main thread and collects its stdout; no parsing happens here.
    static func run(executable: URL, timeout: TimeInterval = 20) throws -> RawOutput {
        if Task.isCancelled { throw ReadError.cancelled }

        guard let verified = BundleSecurityVerifier.verifiedStandaloneExecutable(
            executable,
            expectedTeamID: expectedTeamID
        ) else {
            throw ReadError.untrustedBinary
        }

        // Never fall back to the app's own cwd: in a repo checkout `--setting-sources project` would
        // then load that project's hooks and CLAUDE.md on every background check.
        let workDir: URL
        do {
            workDir = try ensureProbeDirectory()
        } catch {
            throw ReadError.launch
        }

        let stdoutPipe = Pipe()
        let process = Process()
        process.executableURL = verified
        process.arguments = arguments
        process.currentDirectoryURL = workDir
        process.environment = minimalEnvironment()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw ReadError.launch
        }

        defer {
            if process.isRunning { process.terminate() }
            for _ in 0..<10 where process.isRunning { Thread.sleep(forTimeInterval: 0.02) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }

        let fd = stdoutPipe.fileHandleForReading.fileDescriptor
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)

        readLoop: while true {
            if Task.isCancelled { throw ReadError.cancelled }
            let nowNs = DispatchTime.now().uptimeNanoseconds
            guard nowNs < deadline else { throw ReadError.timeout }

            var pfd = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
            let waitMs = Int32(min(200, max(1, (deadline - nowNs + 999_999) / 1_000_000)))
            let ready = poll(&pfd, 1, waitMs)
            if ready < 0 {
                if errno == EINTR { continue }
                throw ReadError.ioError
            }
            if ready == 0 { continue }
            if (pfd.revents & Int16(POLLNVAL | POLLERR)) != 0 { throw ReadError.ioError }

            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                guard output.count + n <= maxOutputBytes else { throw ReadError.invalidOutput }
                output.append(buffer, count: n)
            } else if n == 0 {
                break readLoop
            } else {
                if errno == EINTR { continue }
                throw ReadError.ioError
            }
        }

        while process.isRunning {
            if Task.isCancelled { throw ReadError.cancelled }
            if DispatchTime.now().uptimeNanoseconds >= deadline { throw ReadError.timeout }
            Thread.sleep(forTimeInterval: 0.02)
        }

        return RawOutput(
            data: output,
            exitedCleanly: process.terminationReason == .exit && process.terminationStatus == 0,
            exitStatus: process.terminationStatus
        )
    }

    @MainActor
    static func interpret(_ raw: RawOutput, now: Date = Date()) throws -> ProviderQuota {
        // A signed-out CLI exits non-zero but still explains why in its JSON envelope, so parse first.
        let parsed = Result { try parseUsageOutput(raw.data, now: now) }
        if case let .failure(error as ReadError) = parsed, error == .notSignedIn || error == .notLocalCommand {
            throw error
        }
        guard raw.exitedCleanly else { throw ReadError.processFailed(raw.exitStatus) }
        return try parsed.get()
    }

    /// One fixed, empty working folder, so the CLI never picks up a project's `CLAUDE.md` or settings.
    static var probeDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ImperialAIChancellor", isDirectory: true)
            .appendingPathComponent("claude-usage-probe", isDirectory: true)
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

    /// Only what the CLI needs to find its sign-in and network. Non-essential traffic (auto-update
    /// checks, telemetry, error reporting) is off for these short checks: measured 0.4 s / 0.35 s CPU
    /// per run instead of 1.4 s / 0.55 s, and the user's own Claude Code sessions still update normally.
    private static func minimalEnvironment() -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var env = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"
        ]
        let passthrough = [
            "HOME", "USER", "LOGNAME", "TMPDIR", "LANG",
            "CLAUDE_CONFIG_DIR",
            "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "https_proxy", "http_proxy", "no_proxy"
        ]
        for key in passthrough {
            if let value = inherited[key] { env[key] = value }
        }
        return env
    }

    // MARK: - Parsing

    @MainActor
    static func parseUsageOutput(_ data: Data, now: Date = Date()) throws -> ProviderQuota {
        guard let start = data.firstIndex(of: UInt8(ascii: "{")),
              let end = data.lastIndex(of: UInt8(ascii: "}")),
              start <= end else {
            throw ReadError.invalidOutput
        }

        let envelope: ResultEnvelope
        do {
            envelope = try JSONDecoder().decode(ResultEnvelope.self, from: data.subdata(in: start..<(end + 1)))
        } catch {
            throw ReadError.invalidOutput
        }

        if let type = envelope.type, type != "result" { throw ReadError.invalidOutput }
        guard envelope.type != nil || envelope.localCommand != nil || envelope.numTurns != nil else {
            throw ReadError.invalidOutput
        }

        if let turns = envelope.numTurns, turns != 0 { throw ReadError.notLocalCommand }

        if envelope.isError == true {
            let message = (envelope.result ?? "").lowercased()
            if message.contains("not logged in") || message.contains("/login")
                || message.contains("auth login") || message.contains("please log in") {
                throw ReadError.notSignedIn
            }
            throw ReadError.rejected
        }

        guard envelope.localCommand == "usage" else { throw ReadError.notLocalCommand }
        guard let text = envelope.result else { throw ReadError.invalidOutput }
        return try parseUsageText(text, now: now)
    }

    /// Parses the plan-limit rows of Claude Code's `/usage` text, for example:
    /// `Current session: 16% used · resets Dec 1 at 3:40pm (Europe/London)`
    /// `Current week (all models): 3% used · resets Dec 3 at 7am (Europe/London)`
    /// Model-specific weekly rows such as `Current week (Sonnet only)` are ignored.
    @MainActor
    static func parseUsageText(_ text: String, now: Date = Date()) throws -> ProviderQuota {
        var session: (percent: Int, resetAt: Date?)?
        var allModelsWeek: (percent: Int, resetAt: Date?)?
        var plainWeek: (percent: Int, resetAt: Date?)?

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let title = line[..<colon].lowercased()
            let row = String(line[line.index(after: colon)...])

            if title == "current session" {
                if session == nil { session = parseRow(row, now: now, maxResetInterval: 24 * 3600) }
            } else if title == "current week (all models)" {
                if allModelsWeek == nil { allModelsWeek = parseRow(row, now: now, maxResetInterval: 8 * 86400) }
            } else if title == "current week" {
                if plainWeek == nil { plainWeek = parseRow(row, now: now, maxResetInterval: 8 * 86400) }
            }
        }

        let week = allModelsWeek ?? plainWeek
        guard session != nil || week != nil else { throw ReadError.missingQuota }

        return ProviderQuota(
            remainingPercent: session?.percent,
            resetAt: session?.resetAt,
            label: session != nil ? "5h" : nil,
            weeklyRemainingPercent: week?.percent,
            weeklyResetAt: week?.resetAt,
            weeklyLabel: week != nil ? L10n.t("周", "Wk") : nil,
            source: source,
            weeklySource: week != nil ? source : nil,
            updatedAt: now,
            usageURL: usagePage
        )
    }

    private static let reUsedPercent = try? NSRegularExpression(pattern: #"(\d{1,3}(?:\.\d+)?)\s*%\s*used"#)
    private static let reLeftPercent = try? NSRegularExpression(pattern: #"(\d{1,3}(?:\.\d+)?)\s*%\s*(?:left|remaining)"#)
    private static let reTrailingTimeZone = try? NSRegularExpression(pattern: #"\s*\(([A-Za-z]+(?:/[A-Za-z0-9_+\-]+)*)\)\s*$"#)

    /// Returns remaining percent and reset date for one row; `nil` when the row has no percentage.
    @MainActor
    private static func parseRow(_ row: String, now: Date, maxResetInterval: TimeInterval) -> (percent: Int, resetAt: Date?)? {
        var remaining: Int?
        var resetAt: Date?

        for rawSegment in row.split(separator: "·") {
            let segment = rawSegment.trimmingCharacters(in: .whitespaces)
            let lower = segment.lowercased()
            if remaining == nil {
                if let used = firstNumber(in: lower, regex: reUsedPercent), (0...100).contains(used) {
                    remaining = 100 - used
                } else if let left = firstNumber(in: lower, regex: reLeftPercent), (0...100).contains(left) {
                    remaining = left
                }
            }
            if resetAt == nil, lower.hasPrefix("resets") {
                resetAt = parseReset(segment, now: now, maxResetInterval: maxResetInterval)
            }
        }

        guard let remaining else { return nil }
        return (remaining, resetAt)
    }

    /// Strips the trailing `(Area/City)` zone and resolves the clock time in that zone, not the Mac's.
    @MainActor
    private static func parseReset(_ segment: String, now: Date, maxResetInterval: TimeInterval) -> Date? {
        var text = segment
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current

        if let regex = reTrailingTimeZone {
            let ns = text as NSString
            if let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                if let zone = TimeZone(identifier: ns.substring(with: match.range(at: 1))) {
                    calendar.timeZone = zone
                }
                text = ns.replacingCharacters(in: match.range, with: "")
            }
        }

        guard let date = QuotaInspector.parseClaudeResetTime(text, now: now, calendar: calendar) else { return nil }
        let interval = date.timeIntervalSince(now)
        // A reset in the past or beyond the window length means the text was stale or misread.
        guard interval > 0, interval <= maxResetInterval else { return nil }
        return date
    }

    private static func firstNumber(in text: String, regex: NSRegularExpression?) -> Int? {
        guard let regex else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let value = Double(ns.substring(with: match.range(at: 1))),
              value.isFinite else {
            return nil
        }
        return Int(value.rounded())
    }
}
