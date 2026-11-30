import Darwin
import Foundation

/// Reads the signed-in Codex account through the official App Server stdio protocol.
enum CodexQuotaReader {
    static let bundleID = "com.openai.codex"
    static let source = "codex_live"
    static let usagePage = "https://chatgpt.com/codex/settings/usage"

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
        return ["codex-cli/bin/codex", "codex"].map {
            resources.appendingPathComponent($0)
        }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    enum ReadError: LocalizedError {
        case launch
        case connection
        case timeout
        case rejected
        case missingQuota

        var errorDescription: String? {
            switch self {
            case .launch:
                return L10n.t("无法启动 Codex 用量服务。", "Failed to start the Codex usage service.")
            case .connection:
                return L10n.t("Codex 用量服务连接已中断。", "Connection to the Codex usage service was interrupted.")
            case .timeout:
                return L10n.t("读取 Codex 额度超时，请稍后重试。", "Timed out reading Codex quota. Please try again.")
            case .rejected:
                return L10n.t("Codex 未返回额度，请检查 ChatGPT 登录状态和网络连接。", "Codex did not return quota data. Check your ChatGPT sign-in and network.")
            case .missingQuota:
                return L10n.t("当前 Codex 账户未返回可显示的额度。", "The signed-in Codex account returned no displayable quota.")
            }
        }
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

    // The pipes perform blocking work on a background task, with one deadline for the two requests.
    static func read(executable: URL, timeout: TimeInterval = 20) throws -> ProviderQuota {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("imperial-codex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        // Keep this short-lived process's databases and logs separate from the desktop app.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let path = String(decoding: try encoder.encode(directory.path), as: UTF8.self)
        let input = Pipe()
        let output = Pipe()
        let writer = input.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw ReadError.connection }

        let process = Process()
        process.executableURL = executable
        process.arguments = ["-c", "sqlite_home=\(path)", "-c", "log_dir=\(path)", "app-server", "--listen", "stdio://"]
        process.currentDirectoryURL = directory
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
        let decoder = JSONDecoder()
        let stdout = output.fileHandleForReading.fileDescriptor

        func waitForReply(id: Int) throws -> RateLimits {
            while DispatchTime.now() < deadline {
                while let newline = response.firstIndex(of: 10) {
                    let line = response.prefix(upTo: newline)
                    response.removeFirst(line.count + 1)
                    guard let reply = try? decoder.decode(Reply.self, from: line),
                          reply.id == id, reply.method == nil else { continue }
                    guard let result = reply.result else { throw ReadError.rejected }
                    return result
                }

                var descriptor = pollfd(fd: stdout, events: Int16(POLLIN), revents: 0)
                let remaining = deadline.uptimeNanoseconds - min(
                    deadline.uptimeNanoseconds, DispatchTime.now().uptimeNanoseconds
                )
                let ready = poll(&descriptor, 1, Int32((remaining + 999_999) / 1_000_000))
                if ready == 0 { throw ReadError.timeout }
                if ready < 0 && errno == EINTR { continue }
                guard ready > 0 else { throw ReadError.connection }
                var bytes = [UInt8](repeating: 0, count: 4096)
                let count = Darwin.read(stdout, &bytes, bytes.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0, response.count + count <= 1_048_576 else { throw ReadError.connection }
                response.append(contentsOf: bytes.prefix(count))
            }
            throw ReadError.timeout
        }

        try writer.write(contentsOf: Data(("""
        {"id":0,"method":"initialize","params":{"clientInfo":{"name":"imperial_ai_chancellor","title":"Imperial AI Chancellor","version":"1.0"}}}
        """ + "\n").utf8))
        _ = try waitForReply(id: 0)
        try writer.write(contentsOf: Data(("""
        {"method":"initialized"}
        {"id":1,"method":"account/rateLimits/read"}
        """ + "\n").utf8))
        guard let bucket = try waitForReply(id: 1).codex else { throw ReadError.missingQuota }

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
            source: source, updatedAt: Date(), usageURL: usagePage
        )
    }
}
