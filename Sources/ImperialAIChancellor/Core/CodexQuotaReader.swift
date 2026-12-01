import Darwin
import Foundation

/// Reads the signed-in Codex account through the official App Server stdio protocol.
enum CodexQuotaReader {
    static let bundleID = "com.openai.codex"
    static let expectedTeamID = "2DC432GLL2"
    static let source = "codex_live"
    static let usagePage = "https://chatgpt.com/codex/settings/usage"
    private static let maxBufferBytes = 1_048_576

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
        let resources = appURL.appendingPathComponent("Contents/Resources")
        return [
            "codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "codex",
            "codex-cli/bin/codex"
        ].map {
            resources.appendingPathComponent($0)
        }.first { BundleSecurityVerifier.isExecutableContained($0, inside: appURL) }
    }

    enum ReadError: LocalizedError, Equatable {
        case untrustedBundle
        case launch
        case connection
        case timeout
        case cancelled
        case notSignedIn
        case rejected
        case invalidOutput
        case missingQuota

        var errorDescription: String? {
            switch self {
            case .untrustedBundle:
                return L10n.t(
                    "ChatGPT 应用签名校验未通过，已跳过自动执行内置 Codex CLI。",
                    "ChatGPT bundle code-signature verification failed; skipped executing bundled Codex CLI."
                )
            case .launch:
                return L10n.t("无法启动 Codex 用量服务。", "Failed to start the Codex usage service.")
            case .connection:
                return L10n.t("Codex 用量服务连接已中断。", "Connection to the Codex usage service was interrupted.")
            case .timeout:
                return L10n.t("读取 Codex 额度超时，请稍后重试。", "Timed out reading Codex quota. Please try again.")
            case .cancelled:
                return L10n.t("已取消读取 Codex 额度。", "Codex quota sync was cancelled.")
            case .notSignedIn:
                return L10n.t("请先在 Codex 中登录 ChatGPT 账户。", "Sign in to a ChatGPT account in Codex first.")
            case .rejected:
                return L10n.t("Codex 未返回额度，请检查 ChatGPT 登录状态和网络连接。", "Codex did not return quota data. Check your ChatGPT sign-in and network.")
            case .invalidOutput:
                return L10n.t("Codex 返回的数据格式不受支持，请稍后重试。", "Codex returned an unsupported response format. Please try again.")
            case .missingQuota:
                return L10n.t("当前 Codex 账户未返回可显示的额度。", "The signed-in Codex account returned no displayable quota.")
            }
        }

        var passiveRetryDelay: TimeInterval? {
            switch self {
            case .notSignedIn, .launch: return 600
            case .untrustedBundle, .missingQuota: return 1800
            default: return nil
            }
        }
    }

    private struct RPCError: Decodable {
        let message: String?

        var readError: ReadError {
            let message = message?.lowercased() ?? ""
            if message.contains("codex account authentication required")
                || message.contains("chatgpt authentication required")
                || message.contains("not signed in")
                || message.contains("not logged in") {
                return .notSignedIn
            }
            return .rejected
        }
    }

    private struct EnvelopeHeader: Decodable {
        let id: Int?
        let method: String?
        let error: RPCError?
    }

    private struct Reply: Decodable {
        let id: Int
        let method: String?
        let result: RateLimits?
    }

    private struct RateLimits: Decodable {
        let rateLimits: Bucket?
        let rateLimitsByLimitId: [String: Bucket]?

        var codex: Bucket? {
            if let bucket = rateLimitsByLimitId?["codex"] { return bucket }
            guard let rateLimits, rateLimits.limitId == nil || rateLimits.limitId == "codex" else { return nil }
            return rateLimits
        }
    }

    private struct Bucket: Decodable {
        let limitId: String?
        let primary: Window?
        let secondary: Window?
    }

    private struct Window: Decodable {
        let usedPercent: Int
        let windowDurationMins: Int?
        let resetsAt: Int64?

        var remainingPercent: Int { 100 - min(100, max(0, usedPercent)) }

        var reset: Date? {
            guard let resetsAt, resetsAt > 0 else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(resetsAt))
        }

        func label(default fallback: String) -> String {
            guard let minutes = windowDurationMins, minutes > 0 else { return fallback }
            if minutes == 10_080 { return L10n.t("周", "Wk") }
            if minutes.isMultiple(of: 1440) { return "\(minutes / 1440)d" }
            if minutes.isMultiple(of: 60) { return "\(minutes / 60)h" }
            return "\(minutes)m"
        }
    }

    /// Parses a single JSON-RPC line for `expectedId`.
    /// Returns `nil` for unrelated notifications or other IDs; throws immediately on matching-ID errors or schema mismatch.
    static func parseRateLimitsLine(_ line: Data, expectedId: Int, now: Date = Date()) throws -> ProviderQuota? {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(EnvelopeHeader.self, from: line),
              header.id == expectedId,
              header.method == nil else {
            return nil
        }
        if let error = header.error {
            throw error.readError
        }
        let reply: Reply
        do {
            reply = try decoder.decode(Reply.self, from: line)
        } catch {
            throw ReadError.invalidOutput
        }
        guard let limits = reply.result else {
            throw ReadError.rejected
        }
        guard let bucket = limits.codex else {
            throw ReadError.missingQuota
        }

        // Some plans may return a single weekly window in the primary slot.
        let primaryIsWeekly = bucket.primary?.windowDurationMins == 10_080
        let short = primaryIsWeekly ? bucket.secondary : bucket.primary
        let long = primaryIsWeekly ? bucket.primary : bucket.secondary
        guard short != nil || long != nil else { throw ReadError.missingQuota }
        return ProviderQuota(
            remainingPercent: short?.remainingPercent, resetAt: short?.reset,
            label: short?.label(default: L10n.t("短期", "Short")),
            weeklyRemainingPercent: long?.remainingPercent, weeklyResetAt: long?.reset,
            weeklyLabel: long?.label(default: L10n.t("长期", "Long")),
            source: source, weeklySource: long != nil ? source : nil,
            updatedAt: now, usageURL: usagePage
        )
    }

    /// Parses an `initialize` ack line for `expectedId`.
    /// Returns `true` on matching valid ack, `false` for unrelated lines, or throws on matching-ID error.
    private static func isInitializeReply(_ line: Data, expectedId: Int) throws -> Bool {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(EnvelopeHeader.self, from: line),
              header.id == expectedId,
              header.method == nil else {
            return false
        }
        if let error = header.error {
            throw error.readError
        }
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            throw ReadError.invalidOutput
        }
        guard obj["result"] is [String: Any] else {
            throw ReadError.invalidOutput
        }
        return true
    }

    /// Private, persistent SQLite home for the usage-only app-server (never the desktop app's own data).
    static var sqliteHomeDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ImperialAIChancellor", isDirectory: true)
            .appendingPathComponent("codex-usage-home", isDirectory: true)
    }

    static func minimalEnvironment(from inherited: [String: String]) -> [String: String] {
        let passthrough = [
            "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "CODEX_HOME",
            "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
            "http_proxy", "https_proxy", "all_proxy", "no_proxy",
            "SSL_CERT_FILE", "SSL_CERT_DIR", "CODEX_CA_CERTIFICATE"
        ]
        var env = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            // Best effort on app-server versions that support this stdio remote-control opt-out.
            "CODEX_INTERNAL_APP_SERVER_REMOTE_CONTROL_DISABLED": "1"
        ]
        for key in passthrough { env[key] = inherited[key] }
        return env
    }

    static func ensurePrivateDirectory(_ url: URL) throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let attributes = try fm.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  attributes[.ownerAccountID] as? UInt == UInt(geteuid()),
                  attributes[.posixPermissions] as? Int == 0o700 else { throw ReadError.launch }
        } catch {
            throw ReadError.launch
        }
    }

    // The pipes perform blocking work on a background task, with one monotonic deadline for the whole session.
    static func read(executable: URL, appURL: URL? = nil, timeout: TimeInterval = 20) throws -> ProviderQuota {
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

        // Keep this short-lived process's databases and logs separate from the desktop app. The SQLite
        // home persists between syncs so each run doesn't rebuild its databases; logs stay per-run and
        // are deleted, so nothing grows over time.
        let sqliteHome = sqliteHomeDirectory
        try ensurePrivateDirectory(sqliteHome)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("imperial-codex-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw ReadError.launch
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let sqlitePath = String(decoding: try encoder.encode(sqliteHome.path), as: UTF8.self)
        let path = String(decoding: try encoder.encode(directory.path), as: UTF8.self)
        let input = Pipe()
        let output = Pipe()
        let writer = input.fileHandleForWriting
        let inputFD = writer.fileDescriptor
        let flags = fcntl(inputFD, F_GETFL)
        guard flags != -1, fcntl(inputFD, F_SETFL, flags | O_NONBLOCK) != -1,
              fcntl(inputFD, F_SETNOSIGPIPE, 1) != -1 else { throw ReadError.connection }

        let process = Process()
        process.executableURL = executableToRun
        // Never start a thread or request MCP discovery. An empty mcp_servers override merges
        // with existing entries rather than clearing them. Disable connector/plugin features too.
        process.arguments = [
            "-c", "sqlite_home=\(sqlitePath)", "-c", "log_dir=\(path)",
            "-c", "analytics.enabled=false",
            "-c", #"otel.exporter="none""#,
            "-c", #"otel.trace_exporter="none""#,
            "-c", #"otel.metrics_exporter="none""#,
            "-c", "check_for_update_on_startup=false",
            "-c", "features.apps=false",
            "-c", "features.plugins=false",
            "app-server", "--listen", "stdio://"
        ]
        process.currentDirectoryURL = directory
        process.environment = minimalEnvironment(from: ProcessInfo.processInfo.environment)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw ReadError.launch }
        defer {
            try? writer.close()
            if process.isRunning { process.terminate() }
            for _ in 0..<10 where process.isRunning { Thread.sleep(forTimeInterval: 0.02) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }

        let deadline = DispatchTime.now() + timeout
        var response = Data()
        var responseBytes = 0
        let stdout = output.fileHandleForReading.fileDescriptor
        var bytes = [UInt8](repeating: 0, count: 4096)

        func writeAll(_ payload: Data) throws {
            var written = 0
            try payload.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                while written < payload.count {
                    if Task.isCancelled { throw ReadError.cancelled }
                    let nowNs = DispatchTime.now().uptimeNanoseconds
                    if nowNs >= deadline.uptimeNanoseconds { throw ReadError.timeout }
                    let remainingMs = Int32(min(200, max(1, (deadline.uptimeNanoseconds - nowNs + 999_999) / 1_000_000)))
                    var pfd = pollfd(fd: inputFD, events: Int16(POLLOUT), revents: 0)
                    let ready = poll(&pfd, 1, remainingMs)
                    if ready == 0 { continue }
                    if ready < 0 {
                        if errno == EINTR { continue }
                        throw ReadError.connection
                    }
                    if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                        throw ReadError.connection
                    }
                    let n = Darwin.write(inputFD, base.advanced(by: written), payload.count - written)
                    if n > 0 {
                        written += n
                    } else if n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) {
                        continue
                    } else {
                        throw ReadError.connection
                    }
                }
            }
        }

        func readLinesUntil<T>(_ matcher: (Data) throws -> T?) throws -> T {
            while true {
                if Task.isCancelled { throw ReadError.cancelled }
                while let newline = response.firstIndex(of: 10) {
                    let line = Data(response.prefix(upTo: newline))
                    response.removeFirst(line.count + 1)
                    if let matched = try matcher(line) {
                        return matched
                    }
                }

                let nowNs = DispatchTime.now().uptimeNanoseconds
                if nowNs >= deadline.uptimeNanoseconds { throw ReadError.timeout }
                let remainingMs = Int32(min(200, max(1, (deadline.uptimeNanoseconds - nowNs + 999_999) / 1_000_000)))

                var descriptor = pollfd(fd: stdout, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
                let ready = poll(&descriptor, 1, remainingMs)
                if ready == 0 { continue }
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw ReadError.connection
                }
                if (descriptor.revents & Int16(POLLNVAL | POLLERR)) != 0 {
                    throw ReadError.connection
                }

                let count = Darwin.read(stdout, &bytes, bytes.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw ReadError.connection }
                responseBytes += count
                guard responseBytes <= maxBufferBytes else { throw ReadError.invalidOutput }
                response.append(contentsOf: bytes.prefix(count))
            }
        }

        try writeAll(Data(("""
        {"id":0,"method":"initialize","params":{"clientInfo":{"name":"imperial_ai_chancellor","title":"Imperial AI Chancellor","version":"1.0"}}}
        """ + "\n").utf8))

        _ = try readLinesUntil { line -> Bool? in
            try isInitializeReply(line, expectedId: 0) ? true : nil
        }

        try writeAll(Data(("""
        {"method":"initialized"}
        {"id":1,"method":"account/rateLimits/read"}
        """ + "\n").utf8))

        return try readLinesUntil { line in
            try parseRateLimitsLine(line, expectedId: 1)
        }
    }
}
