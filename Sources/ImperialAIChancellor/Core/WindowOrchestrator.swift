import AppKit
import Combine
import Foundation

@MainActor
final class WindowOrchestrator: ObservableObject {
    @Published private(set) var config: ChancellorConfig
    @Published private(set) var usageConfig: UsageConfig
    @Published private(set) var clockTick: Date = Date()
    @Published private(set) var activeProviderId: String?
    @Published private(set) var runningBundleIds: Set<String> = []
    @Published private(set) var isAccessibilityTrusted: Bool = false
    @Published private(set) var stageManagerState: StageManagerState = .init(isEnabled: false, isStripAutoHidden: false)
    @Published var isPinnedVisible: Bool = false
    @Published private(set) var isTabBarVisible: Bool = false
    @Published private(set) var statusHint: String?

    let configStore: ConfigStore
    let usageStore: UsageStore
    private var _webWindowController: WebProviderWindowController?
    private lazy var addProviderPresenter = AddProviderWindowPresenter()
    private lazy var quotaEditorPresenter = QuotaEditorWindowPresenter()

    private var isWebWindowVisible: Bool {
        _webWindowController?.isVisible == true
    }

    private func ensureWebWindowController() -> WebProviderWindowController {
        if let existing = _webWindowController {
            return existing
        }
        let controller = WebProviderWindowController()
        controller.onWindowMovedOrResized = { [weak self] newFrame in
            guard let self, !self.isDraggingTabBar else { return }
            if let active = self.activeProvider, active.kind == .web {
                self.dockTabBarAbove(contentRect: newFrame)
            }
        }
        _webWindowController = controller
        return controller
    }

    private var tabBarPanel: TabBarPanel?
    private var workspaceFrame: NSRect = .zero
    private var hasCustomDraggedWorkspace: Bool = false
    private var isDraggingTabBar: Bool = false
    private var isSwitchingTab: Bool = false
    private var dragStartTabBarOrigin: NSPoint = .zero
    private var dragStartActiveWindowFrame: NSRect?
    private var dragActiveAXWindow: AXUIElement?
    private var trackingTimer: Timer?
    private var trustPollTimer: Timer?
    private var quotaPollTimer: Timer?
    private var uiQuotaScanTimer: Timer?
    private var trackingIdleTickCount: Int = 0
    private var lastPassiveQuotaSyncAt: [String: Date] = [:]
    private var codexQuotaRequest: (providerID: String, task: Task<(ProviderQuota?, String), Never>)?
    private var nextCodexQuotaRefreshAt: Date = .distantPast
    private var geminiQuotaRequest: (providerID: String, task: Task<(ProviderQuota?, String), Never>)?
    private var nextGeminiQuotaRefreshAt: Date = .distantPast
    private var switchTask: Task<Void, Never>?
    private var tabSwitchRequestID = UUID()
    private var lastOverlapCorrectionAt: Date = .distantPast
    private var lastLoadedConfigModDate: Date?
    private var lastLoadedUsageModDate: Date?
    private var manualSummonGraceUntil: Date = Date().addingTimeInterval(15)

    var onCommandHotkeysShouldUpdate: ((Bool) -> Void)?
    var onGlassStyleChanged: ((GlassStyle) -> Void)?

    var enabledProviders: [AIProvider] {
        config.providers.filter { $0.enabled }
    }

    var shouldEnableCommandNumberHotkeys: Bool {
        config.settings.globalCommandShortcuts || isTabBarVisible
    }

    var effectiveStageManagerSafeMode: Bool {
        StageManagerDetector.shouldUseSafeMode(
            layoutMode: config.settings.layoutMode,
            state: stageManagerState
        )
    }

    var tabBarHeight: CGFloat {
        CGFloat(max(36, min(60, config.settings.tabBarHeight)))
    }

    private let gapBetweenBarAndWindow: CGFloat = 6

    init(configStore: ConfigStore = ConfigStore()) {
        self.configStore = configStore
        self.usageStore = UsageStore(configURL: configStore.configURL)
        self.config = configStore.load()
        self.usageConfig = (try? self.usageStore.load()) ?? .empty
        self.lastLoadedConfigModDate = Self.fileModDate(at: configStore.configURL)
        self.lastLoadedUsageModDate = self.usageStore.modDate()

        refreshEnvironmentState()
        workspaceFrame = computeDefaultWorkspaceFrame()

        setupWorkspaceObservers()
        startTimers()
    }

    var activeProvider: AIProvider? {
        guard let activeProviderId else { return nil }
        return enabledProviders.first { $0.id == activeProviderId }
    }

    func attach(tabBarPanel: TabBarPanel) {
        self.tabBarPanel = tabBarPanel
        positionTabBarAtWorkspaceTop()
        showTabBar(force: true)
        Task {
            async let codex: Void = refreshCodexQuotaIfVisible()
            async let gemini: Void = refreshGeminiQuotaIfVisible()
            _ = await (codex, gemini)
        }
    }

    // MARK: - Config Management

    private static func fileModDate(at url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    private func persistConfig(_ updated: ChancellorConfig) {
        config = updated
        configStore.save(updated)
        lastLoadedConfigModDate = Self.fileModDate(at: configStore.configURL)
    }

    /// Merges setting changes onto the latest on-disk providers list so an older running process
    /// can never clobber edits made to `config/providers.json` by another AI or editor.
    private func mutateSettings(_ mutate: (inout ChancellorSettings) -> Void) {
        var latest = configStore.load()
        mutate(&latest.settings)
        persistConfig(latest)
    }

    func reloadConfig(showHint: Bool = true) {
        config = configStore.load()
        lastLoadedConfigModDate = Self.fileModDate(at: configStore.configURL)
        refreshEnvironmentState()
        notifyCommandHotkeyPolicy()
        onGlassStyleChanged?(config.settings.glassStyle)
        if showHint {
            statusHint = L10n.t("配置已重新加载", "Configuration reloaded")
            clearHintSoon()
        }
    }

    func updateLayoutMode(_ mode: LayoutMode) {
        mutateSettings { $0.layoutMode = mode }
        refreshEnvironmentState()
        if isTabBarVisible {
            alignActiveWindowToWorkspace()
        }
    }

    func updateGlassStyle(_ style: GlassStyle) {
        mutateSettings { $0.glassStyle = style }
        onGlassStyleChanged?(style)
    }

    func toggleLaunchAtLogin() {
        let target = !LoginItemManager.isEnabled
        do {
            try LoginItemManager.setEnabled(target)
            statusHint = target
                ? L10n.t("已开启开机自启动", "Launch at Login enabled")
                : L10n.t("已关闭开机自启动", "Launch at Login disabled")
        } catch {
            statusHint = L10n.t(
                "无法更改开机自启动，请将应用移至「应用程序」后重试",
                "Could not update Launch at Login; move the app to /Applications and retry"
            )
        }
        clearHintSoon()
    }

    func toggleAutoAlign() {
        mutateSettings { $0.autoAlignWindows.toggle() }
    }

    func toggleAutoHide() {
        mutateSettings { $0.autoHideWhenUnrelatedAppActive.toggle() }
        if !config.settings.autoHideWhenUnrelatedAppActive {
            showTabBar(force: true)
        }
    }

    func toggleGlobalCommandShortcuts() {
        mutateSettings { $0.globalCommandShortcuts.toggle() }
        notifyCommandHotkeyPolicy()
    }

    private func notifyCommandHotkeyPolicy() {
        onCommandHotkeysShouldUpdate?(shouldEnableCommandNumberHotkeys)
    }

    func togglePinVisible() {
        isPinnedVisible.toggle()
        if isPinnedVisible {
            showTabBar(force: true)
        }
    }

    func presentAddProvider() {
        addProviderPresenter.present { [weak self] newProvider in
            guard let self else { return }
            var latest = self.configStore.load()
            latest.providers.append(newProvider)
            self.persistConfig(latest)
            self.refreshRunningApps()
            self.switchTo(provider: newProvider)
        }
    }

    func removeProvider(id: String) {
        var latest = configStore.load()
        latest.providers.removeAll { $0.id == id }
        persistConfig(latest)
        if activeProviderId == id {
            activeProviderId = nil
        }
    }

    func rescanInstalledProviders() {
        var latest = configStore.load()
        let newlyFound = ProviderDiscovery.newlyDiscoveredProviders(notIn: latest.providers)
        guard !newlyFound.isEmpty else {
            statusHint = L10n.t("已扫描，未发现新的 AI 应用", "Scan complete — no new AI apps found")
            clearHintSoon()
            return
        }
        latest.providers.append(contentsOf: newlyFound)
        persistConfig(latest)
        refreshRunningApps()
        let names = newlyFound.map(\.name).joined(separator: L10n.t("、", ", "))
        statusHint = L10n.t("已自动发现：\(names)", "Discovered: \(names)")
        clearHintSoon()
    }

    func openConfigInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([configStore.configURL])
    }

    func openUsageConfigInFinder() {
        do {
            if !FileManager.default.fileExists(atPath: usageStore.usageURL.path) {
                try usageStore.save(.empty)
            }
            NSWorkspace.shared.activateFileViewerSelecting([usageStore.usageURL])
        } catch {
            statusHint = L10n.t("无法创建用量配置文件", "Unable to create usage.json")
            clearHintSoon()
        }
    }

    // MARK: - Usage Quota & Reset Time

    func quota(for providerId: String) -> ProviderQuota {
        usageConfig.quotas[providerId] ?? ProviderQuota()
    }

    @discardableResult
    private func mutateQuota(for providerId: String, _ mutate: (inout ProviderQuota) -> Void) throws -> ProviderQuota {
        var latest = try usageStore.load()
        let previous = latest.quotas[providerId] ?? ProviderQuota()
        var quota = previous
        mutate(&quota)
        if quota != previous {
            latest.quotas[providerId] = quota
            try usageStore.save(latest)
            lastLoadedUsageModDate = nil
        }
        if usageConfig != latest {
            usageConfig = latest
            clockTick = Date()
        }
        return quota
    }

    func presentQuotaEditor(for provider: AIProvider) {
        var current = quota(for: provider.id)
        if CodexQuotaReader.supports(provider), current.usageURL == nil {
            current.usageURL = CodexQuotaReader.usagePage
        }
        quotaEditorPresenter.present(
            provider: provider,
            quota: current,
            onScanLive: { [weak self] in
                guard let self else {
                    return (nil, L10n.t("内部状态不可用", "Internal state unavailable"))
                }
                if CodexQuotaReader.supports(provider) { return await self.refreshCodexQuota(for: provider) }
                if GeminiQuotaReader.supports(provider) { return await self.refreshGeminiQuota(for: provider) }
                return self.scanVisibleQuotaNow(for: provider)
            },
            onSave: { [weak self] percent, resetAt in
                guard let self else { return false }
                do {
                    try self.mutateQuota(for: provider.id) { quota in
                        guard quota.remainingPercent != percent || quota.resetAt != resetAt else { return }
                        quota.remainingPercent = percent
                        quota.resetAt = resetAt
                        quota.source = "manual"
                        quota.updatedAt = Date()
                    }
                    self.statusHint = L10n.t("\(provider.name) 用量已更新", "\(provider.name) quota updated")
                    self.clearHintSoon()
                    return true
                } catch {
                    return false
                }
            },
            onClear: { [weak self] in
                guard let self else { return false }
                do {
                    try self.mutateQuota(for: provider.id) { quota in
                        quota = ProviderQuota(source: "none", updatedAt: Date(), usageURL: quota.usageURL)
                    }
                    return true
                } catch {
                    return false
                }
            }
        )
    }

    private func refreshCodexQuota(for provider: AIProvider) async -> (ProviderQuota?, String) {
        if let request = codexQuotaRequest {
            guard request.providerID == provider.id else {
                return (nil, L10n.t("正在读取另一个 Codex 标签，请稍后重试。", "Another Codex tab is currently syncing. Please try again shortly."))
            }
            return await request.task.value
        }
        let startedAt = Date()
        nextCodexQuotaRefreshAt = startedAt.addingTimeInterval(180)

        let appURL = runningApp(for: provider)?.bundleURL ?? provider.resolvedAppURL
        guard let appURL, let executable = CodexQuotaReader.executable(in: appURL) else {
            return (nil, L10n.t("未找到 Codex CLI，请检查 ChatGPT 桌面应用的安装。", "Codex CLI not found. Check your ChatGPT desktop installation."))
        }
        let task = Task { @MainActor [weak self] () -> (ProviderQuota?, String) in
            guard let self else {
                return (nil, L10n.t("内部状态不可用", "Internal state unavailable"))
            }
            defer { self.codexQuotaRequest = nil }
            let fetched: ProviderQuota
            do {
                fetched = try await Task.detached(priority: .utility) {
                    try CodexQuotaReader.read(executable: executable)
                }.value
            } catch {
                return (nil, error.localizedDescription)
            }

            guard self.enabledProviders.contains(provider) else {
                return (nil, L10n.t("ChatGPT 标签已变更，请重试。", "ChatGPT tab changed. Please try again."))
            }
            do {
                let saved = try self.mutateQuota(for: provider.id) { quota in
                    // Preserve a newer edit made while this request was in flight.
                    guard (quota.updatedAt ?? .distantPast) <= startedAt else { return }
                    quota = fetched
                }
                guard saved == fetched else {
                    return (nil, L10n.t("用量已在读取期间更新，请再试一次。", "Quota was updated while syncing. Please try again."))
                }
                let now = Date()
                let nextReset = [saved.resetAt, saved.weeklyResetAt].compactMap { $0 }
                    .filter { $0 > now }.min()
                if let nextReset {
                    self.nextCodexQuotaRefreshAt = min(
                        self.nextCodexQuotaRefreshAt, max(nextReset, now.addingTimeInterval(10))
                    )
                }
                let summary = saved.compactPillText() ?? ""
                return (saved, L10n.t("已从 Codex 同步。\(summary)", "Synced from Codex. \(summary)"))
            } catch {
                return (nil, L10n.t("已读到 Codex 额度，但无法写入用量配置文件。", "Read Codex quota, but failed to write usage.json."))
            }
        }
        codexQuotaRequest = (provider.id, task)
        return await task.value
    }

    private func refreshCodexQuotaIfVisible() async {
        guard isTabBarVisible, Date() >= nextCodexQuotaRefreshAt,
              let provider = enabledProviders.first(where: CodexQuotaReader.supports) else { return }
        _ = await refreshCodexQuota(for: provider)
    }

    private func refreshGeminiQuota(for provider: AIProvider) async -> (ProviderQuota?, String) {
        if let request = geminiQuotaRequest {
            guard request.providerID == provider.id else {
                return (nil, L10n.t("正在读取另一个 Gemini 标签，请稍后重试。", "Another Gemini tab is currently syncing. Please try again shortly."))
            }
            return await request.task.value
        }
        let startedAt = Date()
        nextGeminiQuotaRefreshAt = startedAt.addingTimeInterval(180)

        let appURL = runningApp(for: provider)?.bundleURL ?? provider.resolvedAppURL
        guard let appURL, let executable = GeminiQuotaReader.executable(in: appURL) else {
            return (nil, L10n.t("未找到 Antigravity CLI（agy），请检查 Gemini.app 安装。", "Antigravity CLI (agy) not found. Check your Gemini.app installation."))
        }

        let task = Task { @MainActor [weak self] () -> (ProviderQuota?, String) in
            guard let self else {
                return (nil, L10n.t("内部状态不可用", "Internal state unavailable"))
            }
            defer { self.geminiQuotaRequest = nil }

            let fetched: ProviderQuota
            do {
                fetched = try await Task.detached(priority: .utility) {
                    try GeminiQuotaReader.read(executable: executable)
                }.value
            } catch {
                // If not signed in, back off passive background polling to avoid repeating failed launches every minute.
                if case GeminiQuotaReader.ReadError.notSignedIn = error {
                    self.nextGeminiQuotaRefreshAt = Date().addingTimeInterval(600)
                }
                return (nil, error.localizedDescription)
            }

            guard self.enabledProviders.contains(provider) else {
                return (nil, L10n.t("Gemini 标签已变更，请重试。", "Gemini tab changed. Please try again."))
            }
            do {
                let saved = try self.mutateQuota(for: provider.id) { quota in
                    guard (quota.updatedAt ?? .distantPast) <= startedAt else { return }
                    quota = fetched
                }
                guard saved == fetched else {
                    return (nil, L10n.t("用量已在读取期间更新，请再试一次。", "Quota was updated while syncing. Please try again."))
                }
                let now = Date()
                let nextReset = [saved.resetAt, saved.weeklyResetAt].compactMap { $0 }
                    .filter { $0 > now }.min()
                if let nextReset {
                    self.nextGeminiQuotaRefreshAt = min(
                        self.nextGeminiQuotaRefreshAt, max(nextReset, now.addingTimeInterval(10))
                    )
                }
                let summary = saved.compactPillText() ?? ""
                return (saved, L10n.t("已从 Antigravity CLI 同步。\(summary)", "Synced from Antigravity CLI. \(summary)"))
            } catch {
                return (nil, L10n.t("已读到 Gemini 额度，但无法写入用量配置文件。", "Read Gemini quota, but failed to write usage.json."))
            }
        }
        geminiQuotaRequest = (provider.id, task)
        return await task.value
    }

    private func refreshGeminiQuotaIfVisible() async {
        guard isTabBarVisible, Date() >= nextGeminiQuotaRefreshAt,
              let provider = enabledProviders.first(where: GeminiQuotaReader.supports) else { return }
        _ = await refreshGeminiQuota(for: provider)
    }

    func scanVisibleQuotaNow(for provider: AIProvider) -> (ProviderQuota?, String) {
        guard provider.id == "gemini" || provider.id == "claude" else {
            return (nil, L10n.t("此标签暂未接入自动读取，可手动填写额度。", "Auto-sync is not configured for this tab. Enter values manually below."))
        }
        guard isAccessibilityTrusted else {
            return (nil, L10n.t(
                "需要先授予辅助功能权限，才能读取 \(provider.name) 界面上显示的额度信息。",
                "Grant Accessibility permission first to read quota labels from \(provider.name)."
            ))
        }
        guard let app = runningApp(for: provider) else {
            return (nil, L10n.t(
                "\(provider.name) 当前尚未运行，请先打开 \(provider.name)。",
                "\(provider.name) is not running. Open \(provider.name) first."
            ))
        }
        guard let match = QuotaInspector.inspectVisibleQuota(for: app.processIdentifier, providerId: provider.id) else {
            if provider.id == "claude" {
                return (nil, L10n.t(
                    "未检测到 Claude 用量页。请先在 Claude 内打开 Settings → Usage 页面停留 1~2 秒即可自动同步，或在下方手动校准。",
                    "Claude Usage page not detected. Open Settings → Usage inside Claude for 1–2 seconds to sync automatically, or set it manually below."
                ))
            }
            return (nil, L10n.t(
                "未检测到 View Usage 弹窗。请把鼠标移到 Gemini 模型菜单里的「View Usage >」停留 1~2 秒即可自动同步，或在下方手动校准。",
                "View Usage popover not detected. Hover over “View Usage >” in Gemini's model menu for 1–2 seconds to sync, or set it manually below."
            ))
        }

        do {
            let merged = try mergeUIQuota(match, into: provider.id, resetTolerance: 0)
            let summary = merged.compactPillText() ?? ""
            return (merged, L10n.t("已从 \(provider.name) 同步。\(summary)", "Synced from \(provider.name). \(summary)"))
        } catch {
            return (nil, L10n.t(
                "已读到 \(provider.name) 额度，但无法写入用量配置文件。",
                "Read \(provider.name) quota, but failed to write usage.json."
            ))
        }
    }

    private func mergeUIQuota(_ match: ParsedQuotaMatch, into providerId: String, resetTolerance: TimeInterval) throws -> ProviderQuota {
        try mutateQuota(for: providerId) { quota in
            let previous = quota
            if let percent = match.shortWindowPercent { quota.remainingPercent = percent }
            if let reset = match.shortWindowResetAt,
               abs(reset.timeIntervalSince(quota.resetAt ?? .distantPast)) > resetTolerance {
                quota.resetAt = reset
            }
            if let percent = match.weeklyPercent { quota.weeklyRemainingPercent = percent }
            if let reset = match.weeklyResetAt,
               abs(reset.timeIntervalSince(quota.weeklyResetAt ?? .distantPast)) > resetTolerance {
                quota.weeklyResetAt = reset
            }
            quota.label = "5h"
            quota.weeklyLabel = L10n.t("周", "Wk")
            quota.source = "ax_live"
            if quota != previous { quota.updatedAt = Date() }
        }
    }

    private func recentPointerActivity(within seconds: TimeInterval) -> Bool {
        let moved = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
        if moved <= seconds { return true }
        let down = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        if down <= seconds { return true }
        let dragged = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDragged)
        return dragged <= seconds
    }

    private func recentUserInput(within seconds: TimeInterval) -> Bool {
        if recentPointerActivity(within: seconds) { return true }
        let key = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        return key <= seconds
    }

    private func pollActiveUIQuotaIfVisible() {
        // Passive UI scanning is now only needed for Claude (ChatGPT uses Codex CLI, Gemini uses Antigravity CLI).
        // Only runs when Claude.app is frontmost AND user recently moved/clicked the pointer.
        guard isAccessibilityTrusted, isTabBarVisible, !isDraggingTabBar, !isSwitchingTab else { return }
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              let matched = matchedNativeProvider(for: frontmost),
              matched.id == "claude" else {
            return
        }
        guard recentPointerActivity(within: 3.5) else { return }
        if let lastSync = lastPassiveQuotaSyncAt[matched.id], Date().timeIntervalSince(lastSync) < 45 {
            return
        }
        guard hasOnScreenWindow(forPID: frontmost.processIdentifier) else { return }

        guard let match = QuotaInspector.inspectVisibleQuota(for: frontmost.processIdentifier, providerId: matched.id) else {
            return
        }

        lastPassiveQuotaSyncAt[matched.id] = Date()
        let previous = quota(for: matched.id)
        if let saved = try? mergeUIQuota(match, into: matched.id, resetTolerance: 90), saved != previous {
            statusHint = L10n.t("\(matched.name) 用量已同步", "\(matched.name) quota synced")
            clearHintSoon()
        }
    }

    // MARK: - Tab Switching & Window Orchestration

    func switchToTab(index: Int) {
        let list = enabledProviders
        guard index >= 0 && index < list.count else { return }
        switchTo(provider: list[index])
    }

    func switchTo(provider: AIProvider) {
        switchTask?.cancel()
        tabSwitchRequestID = UUID()
        refreshEnvironmentState()

        activeProviderId = provider.id
        isSwitchingTab = true
        showTabBar(force: true)

        switch provider.kind {
        case .nativeApp:
            switchToNativeProvider(provider)
        case .web:
            switchToWebProvider(provider)
        }
    }

    private func switchToNativeProvider(_ provider: AIProvider) {
        _webWindowController?.hide()

        let useSafeMode = effectiveStageManagerSafeMode
        let targetContentRect = currentContentRect()

        // Find running app or launch it
        if let running = runningApp(for: provider) {
            activateAndAlign(
                app: running,
                provider: provider,
                targetContentRect: targetContentRect,
                useSafeMode: useSafeMode,
                initialDelayMs: useSafeMode ? 220 : 40
            )
        } else if let appURL = provider.resolvedAppURL {
            statusHint = L10n.t("正在启动 \(provider.name)…", "Launching \(provider.name)…")
            let requestID = tabSwitchRequestID
            let openConfig = NSWorkspace.OpenConfiguration()
            openConfig.activates = false
            NSWorkspace.shared.openApplication(at: appURL, configuration: openConfig) { [weak self] app, error in
                Task { @MainActor in
                    guard let self, self.tabSwitchRequestID == requestID,
                          self.activeProviderId == provider.id else { return }
                    if let error {
                        self.statusHint = L10n.t(
                            "启动 \(provider.name) 失败: \(error.localizedDescription)",
                            "Failed to launch \(provider.name): \(error.localizedDescription)"
                        )
                        self.isSwitchingTab = false
                        self.clearHintSoon()
                        return
                    }
                    self.refreshRunningApps()
                    if let app {
                        self.activateAndAlign(
                            app: app,
                            provider: provider,
                            targetContentRect: targetContentRect,
                            useSafeMode: useSafeMode,
                            initialDelayMs: 650
                        )
                    } else {
                        self.isSwitchingTab = false
                    }
                }
            }
        } else {
            statusHint = L10n.t(
                "未找到 \(provider.name) 应用，请检查 providers.json",
                "\(provider.name) app not found. Check providers.json."
            )
            isSwitchingTab = false
            clearHintSoon()
        }
    }

    private func activateAndAlign(
        app: NSRunningApplication,
        provider: AIProvider,
        targetContentRect: NSRect,
        useSafeMode: Bool,
        initialDelayMs: UInt64
    ) {
        app.unhide()
        app.activate()

        // In Classic mode (Stage Manager OFF), hide other managed native apps for a true single-app tab feel.
        // In Stage Manager Safe Mode, let macOS Stage Manager handle switching without calling hide().
        if !useSafeMode {
            hideOtherManagedNativeApps(exceptBundleId: app.bundleIdentifier)
        }

        switchTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: initialDelayMs * 1_000_000)
            guard !Task.isCancelled else { return }

            if self.isAccessibilityTrusted && self.config.settings.autoAlignWindows {
                // Retry briefly if the app just launched and is still creating its main window
                for attempt in 0..<10 {
                    guard !Task.isCancelled else { return }
                    if let axWindow = AccessibilityHelper.primaryWindow(for: app.processIdentifier) {
                        let safeRect = self.clampedContentRect(targetContentRect)
                        AccessibilityHelper.setFrame(safeRect, of: axWindow)
                        AccessibilityHelper.raise(axWindow)
                        if let actualFrame = AccessibilityHelper.getFrame(of: axWindow) {
                            let finalFrame = self.ensureNoTopOverlap(axWindow: axWindow, currentFrame: actualFrame, force: true)
                            self.dockTabBarAbove(contentRect: finalFrame)
                        } else {
                            self.positionTabBarAtWorkspaceTop()
                        }
                        // Verification pass: some Electron/SwiftUI apps restore their previous frame ~150ms after activate()
                        try? await Task.sleep(nanoseconds: 220_000_000)
                        if !Task.isCancelled,
                           let freshWin = AccessibilityHelper.primaryWindow(for: app.processIdentifier),
                           let freshFrame = AccessibilityHelper.getFrame(of: freshWin) {
                            if abs(freshFrame.minY - safeRect.minY) > 12 || abs(freshFrame.height - safeRect.height) > 12 {
                                AccessibilityHelper.setFrame(safeRect, of: freshWin)
                            }
                            let verifiedRaw = AccessibilityHelper.getFrame(of: freshWin) ?? safeRect
                            let verified = self.ensureNoTopOverlap(axWindow: freshWin, currentFrame: verifiedRaw, force: true)
                            self.dockTabBarAbove(contentRect: verified)
                        }
                        break
                    }
                    if attempt < 9 {
                        try? await Task.sleep(nanoseconds: 180_000_000)
                    }
                }
            } else if self.isAccessibilityTrusted,
                      let axWindow = AccessibilityHelper.primaryWindow(for: app.processIdentifier),
                      let actualFrame = AccessibilityHelper.getFrame(of: axWindow) {
                let finalFrame = self.ensureNoTopOverlap(axWindow: axWindow, currentFrame: actualFrame, force: true)
                self.dockTabBarAbove(contentRect: finalFrame)
            } else {
                self.positionTabBarAtWorkspaceTop()
            }

            guard !Task.isCancelled else { return }
            self.statusHint = nil
            self.isSwitchingTab = false
            self.showTabBar(force: true)
        }
    }

    private func switchToWebProvider(_ provider: AIProvider) {
        if !effectiveStageManagerSafeMode {
            hideOtherManagedNativeApps(exceptBundleId: nil)
        }

        let contentRect = currentContentRect()
        ensureWebWindowController().show(provider: provider, frame: contentRect)
        dockTabBarAbove(contentRect: contentRect)
        isSwitchingTab = false
        showTabBar(force: true)
    }

    func launchAllNativeProviders() {
        for provider in enabledProviders where provider.kind == .nativeApp {
            if runningApp(for: provider) == nil, let url = provider.resolvedAppURL {
                let openConfig = NSWorkspace.OpenConfiguration()
                openConfig.activates = false
                NSWorkspace.shared.openApplication(at: url, configuration: openConfig)
            }
        }
        statusHint = L10n.t("已在后台唤醒全部原生 AI", "Launched all native AI apps in background")
        clearHintSoon()
    }

    // MARK: - Dragging & Alignment

    func beginTabBarDrag() {
        guard let panel = tabBarPanel else { return }
        isDraggingTabBar = true
        dragStartTabBarOrigin = panel.frame.origin

        if let active = activeProvider {
            switch active.kind {
            case .nativeApp:
                if isAccessibilityTrusted,
                   let app = runningApp(for: active),
                   let axWin = AccessibilityHelper.primaryWindow(for: app.processIdentifier),
                   let frame = AccessibilityHelper.getFrame(of: axWin) {
                    dragActiveAXWindow = axWin
                    dragStartActiveWindowFrame = frame
                } else {
                    dragActiveAXWindow = nil
                    dragStartActiveWindowFrame = nil
                }
            case .web:
                dragActiveAXWindow = nil
                dragStartActiveWindowFrame = isWebWindowVisible ? _webWindowController?.windowFrame : nil
            }
        }
    }

    func updateTabBarDrag(deltaX: CGFloat, deltaY: CGFloat) {
        guard let panel = tabBarPanel else { return }
        hasCustomDraggedWorkspace = true
        let screen = screenFor(rect: panel.frame)
        let visible = screen.visibleFrame
        let maxBarY = visible.maxY - tabBarHeight - 2

        let clampedBarY = min(maxBarY, max(visible.minY + 120, dragStartTabBarOrigin.y + deltaY))
        let effectiveDeltaY = clampedBarY - dragStartTabBarOrigin.y

        let newBarOrigin = NSPoint(
            x: dragStartTabBarOrigin.x + deltaX,
            y: clampedBarY
        )
        panel.setFrameOrigin(newBarOrigin)

        if let startWinFrame = dragStartActiveWindowFrame {
            let newWinFrame = NSRect(
                x: startWinFrame.origin.x + deltaX,
                y: min(startWinFrame.origin.y + effectiveDeltaY, clampedBarY - gapBetweenBarAndWindow - startWinFrame.height),
                width: startWinFrame.width,
                height: startWinFrame.height
            )
            if let axWin = dragActiveAXWindow {
                AccessibilityHelper.setOrigin(
                    CGPoint(x: newWinFrame.origin.x, y: newWinFrame.maxY),
                    currentSize: newWinFrame.size,
                    of: axWin
                )
            } else if activeProvider?.kind == .web {
                _webWindowController?.setFrame(newWinFrame)
            }
            updateWorkspaceFrameFrom(tabBarFrame: panel.frame, contentFrame: newWinFrame)
        } else {
            workspaceFrame.origin.x = newBarOrigin.x
            workspaceFrame.origin.y = newBarOrigin.y + tabBarHeight - workspaceFrame.height
        }
    }

    func endTabBarDrag() {
        isDraggingTabBar = false
        dragActiveAXWindow = nil
        dragStartActiveWindowFrame = nil
    }

    func alignActiveWindowToWorkspace() {
        refreshEnvironmentState()
        hasCustomDraggedWorkspace = false
        workspaceFrame = computeDefaultWorkspaceFrame()
        let contentRect = currentContentRect()

        guard let active = activeProvider else {
            positionTabBarAtWorkspaceTop()
            return
        }

        switch active.kind {
        case .nativeApp:
            guard isAccessibilityTrusted else {
                AccessibilityHelper.openAccessibilitySettings()
                return
            }
            if let app = runningApp(for: active),
               let axWin = AccessibilityHelper.primaryWindow(for: app.processIdentifier) {
                app.activate()
                AccessibilityHelper.setFrame(contentRect, of: axWin)
                if let actual = AccessibilityHelper.getFrame(of: axWin) {
                    dockTabBarAbove(contentRect: actual)
                } else {
                    positionTabBarAtWorkspaceTop()
                }
            } else {
                positionTabBarAtWorkspaceTop()
            }
        case .web:
            _webWindowController?.setFrame(contentRect)
            dockTabBarAbove(contentRect: contentRect)
        }
    }

    // MARK: - Visibility

    func toggleTabBarVisibility() {
        if isTabBarVisible {
            hideTabBar()
        } else {
            manualSummonGraceUntil = Date().addingTimeInterval(15)
            showTabBar(force: true)
            if activeProviderId == nil, let first = enabledProviders.first {
                switchTo(provider: first)
            }
        }
    }

    func showTabBar(force: Bool = false) {
        guard let panel = tabBarPanel else { return }
        if !isTabBarVisible || force {
            if !isTabBarVisible {
                clockTick = Date()
            }
            panel.orderFrontRegardless()
            isTabBarVisible = true
            notifyCommandHotkeyPolicy()
        }
    }

    func hideTabBar() {
        tabBarPanel?.orderOut(nil)
        isTabBarVisible = false
        notifyCommandHotkeyPolicy()
    }

    // MARK: - Geometry Helpers

    private func activeScreen() -> NSScreen {
        let mouseLoc = NSEvent.mouseLocation
        if let screenWithMouse = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) {
            return screenWithMouse
        }
        return NSScreen.main ?? NSScreen.screens.first!
    }

    private func computeDefaultWorkspaceFrame(on screen: NSScreen? = nil) -> NSRect {
        let targetScreen = screen ?? activeScreen()
        let visible = targetScreen.visibleFrame
        let leftSafeMargin: CGFloat = (effectiveStageManagerSafeMode && !stageManagerState.isStripAutoHidden)
            ? CGFloat(config.settings.stageManagerLeftMargin)
            : 6
        let rightMargin: CGFloat = 6
        let topPadding: CGFloat = 2
        let bottomMargin: CGFloat = 4

        let x = visible.minX + leftSafeMargin
        let y = visible.minY + bottomMargin
        let width = max(720, visible.width - leftSafeMargin - rightMargin)
        let height = max(480, visible.height - topPadding - bottomMargin)

        return NSRect(x: round(x), y: round(y), width: round(width), height: round(height))
    }

    private func screenFor(rect: NSRect) -> NSScreen {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        if let containing = NSScreen.screens.first(where: { NSMouseInRect(center, $0.frame, false) }) {
            return containing
        }
        return NSScreen.screens.first(where: { $0.frame.intersects(rect) }) ?? activeScreen()
    }

    /// Maximum allowed top edge (`maxY`) for any managed AI window so the tab bar
    /// ALWAYS sits strictly above it and never covers the AI app's titlebar or top controls.
    private func maxAllowedContentTop(on screen: NSScreen) -> CGFloat {
        let topPadding: CGFloat = 2
        return round(screen.visibleFrame.maxY - tabBarHeight - gapBetweenBarAndWindow - topPadding)
    }

    private func clampedContentRect(_ rect: NSRect) -> NSRect {
        let screen = screenFor(rect: rect)
        let visible = screen.visibleFrame
        let maxTop = maxAllowedContentTop(on: screen)

        var adjusted = rect
        if adjusted.maxY > maxTop {
            let excess = adjusted.maxY - maxTop
            let minHeight: CGFloat = 360
            if adjusted.height - excess >= minHeight {
                // Keep bottom edge anchored and trim top cleanly below tab bar (ideal for maximized windows).
                adjusted.size.height = round(adjusted.height - excess)
            } else {
                // Window is compact; shift it downward so its top clears the tab bar.
                adjusted.size.height = min(adjusted.height, max(minHeight, maxTop - visible.minY))
                adjusted.origin.y = round(max(visible.minY, maxTop - adjusted.size.height))
            }
        }
        return adjusted
    }

    /// If a native AI window extends up into the tab bar's reserved top strip,
    /// cleanly shrink/shift its top edge down so zero pixels are overlapped.
    @discardableResult
    private func ensureNoTopOverlap(axWindow: AXUIElement, currentFrame: NSRect, force: Bool = false) -> NSRect {
        let screen = screenFor(rect: currentFrame)
        let maxTop = maxAllowedContentTop(on: screen)
        guard currentFrame.maxY > maxTop + 1 else {
            return currentFrame
        }

        if !force && Date().timeIntervalSince(lastOverlapCorrectionAt) < 0.35 {
            return currentFrame
        }

        lastOverlapCorrectionAt = Date()
        let safeRect = clampedContentRect(currentFrame)
        AccessibilityHelper.setFrame(safeRect, of: axWindow)
        return AccessibilityHelper.getFrame(of: axWindow) ?? safeRect
    }

    private func currentContentRect() -> NSRect {
        // Unless the user manually dragged the workspace to a custom position,
        // always compute fresh full-canvas bounds from the Dock (`visible.minY + 4`)
        // up to right below the top tab bar so no single smaller app can shrink other AI windows.
        if !hasCustomDraggedWorkspace {
            workspaceFrame = computeDefaultWorkspaceFrame()
        }
        let screen = screenFor(rect: workspaceFrame)
        let maxTop = maxAllowedContentTop(on: screen)
        let bottomY = hasCustomDraggedWorkspace
            ? round(workspaceFrame.origin.y)
            : round(screen.visibleFrame.minY + 4)
        let h = max(360, round(maxTop - bottomY))
        let raw = NSRect(
            x: round(workspaceFrame.origin.x),
            y: bottomY,
            width: round(workspaceFrame.width),
            height: h
        )
        return clampedContentRect(raw)
    }

    private func positionTabBarAtWorkspaceTop() {
        guard tabBarPanel != nil else { return }
        let content = currentContentRect()
        dockTabBarAbove(contentRect: content)
    }

    private func dockTabBarAbove(contentRect: NSRect) {
        guard let panel = tabBarPanel else { return }
        let screen = screenFor(rect: contentRect)
        let visible = screen.visibleFrame

        let barWidth = max(520, contentRect.width)
        var barX = contentRect.origin.x
        var barY = contentRect.maxY + gapBetweenBarAndWindow

        // Clamp within screen visible bounds
        if barY + tabBarHeight > visible.maxY - 2 {
            barY = visible.maxY - tabBarHeight - 2
        }
        if barX < visible.minX + 6 {
            barX = visible.minX + 6
        }
        if barX + barWidth > visible.maxX - 6 {
            barX = max(visible.minX + 6, visible.maxX - barWidth - 6)
        }

        let barRect = NSRect(
            x: round(barX),
            y: round(barY),
            width: round(min(barWidth, visible.width - 12)),
            height: tabBarHeight
        )
        panel.setFrame(barRect, display: true)
    }

    private func updateWorkspaceFrameFrom(tabBarFrame: NSRect, contentFrame: NSRect) {
        workspaceFrame = NSRect(
            x: contentFrame.origin.x,
            y: contentFrame.origin.y,
            width: contentFrame.width,
            height: max(contentFrame.height + tabBarHeight + gapBetweenBarAndWindow, tabBarFrame.maxY - contentFrame.minY)
        )
    }

    // MARK: - Running Apps & System Observers

    func isProviderRunning(_ provider: AIProvider) -> Bool {
        switch provider.kind {
        case .nativeApp:
            if provider.allBundleIds.contains(where: { runningBundleIds.contains($0) }) {
                return true
            }
            return runningApp(for: provider) != nil
        case .web:
            return activeProviderId == provider.id && isWebWindowVisible
        }
    }

    private func runningApp(for provider: AIProvider) -> NSRunningApplication? {
        for bid in provider.allBundleIds {
            if let match = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first {
                return match
            }
        }
        if let appPath = provider.appPath {
            let targetURL = URL(fileURLWithPath: appPath).standardizedFileURL
            if let match = NSWorkspace.shared.runningApplications.first(where: {
                $0.bundleURL?.standardizedFileURL == targetURL
            }) {
                return match
            }
        }
        return nil
    }

    private func hideOtherManagedNativeApps(exceptBundleId: String?) {
        for provider in enabledProviders where provider.kind == .nativeApp {
            guard let app = runningApp(for: provider) else { continue }
            if let exceptBundleId, app.bundleIdentifier == exceptBundleId {
                continue
            }
            app.hide()
        }
    }

    func refreshEnvironmentState() {
        isAccessibilityTrusted = AccessibilityHelper.isTrusted(prompt: false)
        stageManagerState = StageManagerDetector.currentState()
        refreshRunningApps()
    }

    private func refreshRunningApps() {
        let ids = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier }
        runningBundleIds = Set(ids)
    }

    private func setupWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter

        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                self?.handleFrontmostAppChanged(app)
            }
        }

        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshRunningApps()
            }
        }

        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshRunningApps()
            }
        }

        nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                // Brief delay lets macOS finish updating on-screen window list for the new Space
                try? await Task.sleep(nanoseconds: 120_000_000)
                self?.syncVisibilityForCurrentSpace()
            }
        }
    }

    private func matchedNativeProvider(for app: NSRunningApplication) -> AIProvider? {
        enabledProviders.first { $0.matches(runningApp: app) }
    }

    /// Uses CGWindowListCopyWindowInfo(.optionOnScreenOnly) to verify whether a process
    /// actually has a visible standard window on the CURRENT macOS Desktop / Space.
    private func hasOnScreenWindow(forPID pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }
        for info in list {
            guard let ownerNum = info["kCGWindowOwnerPID"] as? NSNumber,
                  ownerNum.int32Value == pid else { continue }
            let layer = (info["kCGWindowLayer"] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }
            if let alpha = (info["kCGWindowAlpha"] as? NSNumber)?.doubleValue, alpha <= 0.01 { continue }
            if let boundsDict = info["kCGWindowBounds"] as? [String: Any],
               let w = (boundsDict["Width"] as? NSNumber)?.doubleValue,
               let h = (boundsDict["Height"] as? NSNumber)?.doubleValue,
               w >= 200, h >= 140 {
                return true
            }
        }
        return false
    }

    private func syncVisibilityForCurrentSpace() {
        guard !isSwitchingTab, !isDraggingTabBar else { return }
        if isPinnedVisible || !config.settings.autoHideWhenUnrelatedAppActive {
            return
        }

        // Check if our own WebView window is visible on this Space
        if isWebWindowVisible && hasOnScreenWindow(forPID: ProcessInfo.processInfo.processIdentifier) {
            showTabBar(force: false)
            return
        }

        // Check if the frontmost app is one of our managed AI apps AND actually lives on THIS Space
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           let matched = matchedNativeProvider(for: frontmost),
           hasOnScreenWindow(forPID: frontmost.processIdentifier) {
            activeProviderId = matched.id
            if isAccessibilityTrusted,
               let axWin = AccessibilityHelper.primaryWindow(for: frontmost.processIdentifier),
               let frame = AccessibilityHelper.getFrame(of: axWin) {
                let safeFrame = ensureNoTopOverlap(axWindow: axWin, currentFrame: frame, force: true)
                dockTabBarAbove(contentRect: safeFrame)
            }
            showTabBar(force: false)
            return
        }

        // Otherwise, we are on another Desktop/Space (or fullscreen app) with no active AI window here.
        hideTabBar()
    }

    private func handleFrontmostAppChanged(_ app: NSRunningApplication?) {
        guard !isSwitchingTab else { return }
        refreshEnvironmentState()

        guard let app else { return }

        // If our own app activated (e.g. WebView tab or Add Provider sheet), keep tab bar visible
        if app.bundleIdentifier == Bundle.main.bundleIdentifier {
            if isWebWindowVisible {
                showTabBar(force: false)
            }
            return
        }

        // Check if newly focused app is one of our managed AI apps AND visible on the current Space
        if let matched = matchedNativeProvider(for: app) {
            activeProviderId = matched.id
            _webWindowController?.hide()
            if hasOnScreenWindow(forPID: app.processIdentifier) {
                if isAccessibilityTrusted,
                   let axWin = AccessibilityHelper.primaryWindow(for: app.processIdentifier),
                   let frame = AccessibilityHelper.getFrame(of: axWin) {
                    let safeFrame = ensureNoTopOverlap(axWindow: axWin, currentFrame: frame, force: true)
                    dockTabBarAbove(contentRect: safeFrame)
                }
                showTabBar(force: true)
            } else {
                // App may still be launching, unminimizing, or animating into the current Space (common with Gemini.app).
                // Retry briefly before hiding so the tab bar reliably appears as soon as the window opens.
                let targetPID = app.processIdentifier
                let matchedId = matched.id
                Task { @MainActor [weak self] in
                    for delayMs in [150 as UInt64, 300, 500, 700] {
                        try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
                        guard let self, !self.isSwitchingTab else { return }
                        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else { return }
                        if self.hasOnScreenWindow(forPID: targetPID) {
                            self.activeProviderId = matchedId
                            if self.isAccessibilityTrusted,
                               let axWin = AccessibilityHelper.primaryWindow(for: targetPID),
                               let frame = AccessibilityHelper.getFrame(of: axWin) {
                                let safeFrame = self.ensureNoTopOverlap(axWindow: axWin, currentFrame: frame, force: true)
                                self.dockTabBarAbove(contentRect: safeFrame)
                            }
                            self.showTabBar(force: true)
                            return
                        }
                    }
                    if let self, self.config.settings.autoHideWhenUnrelatedAppActive && !self.isPinnedVisible,
                       NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID,
                       !self.hasOnScreenWindow(forPID: targetPID) {
                        self.hideTabBar()
                    }
                }
            }
        } else {
            // Unrelated app activated (Safari, Xcode, WeChat, Finder...)
            if config.settings.autoHideWhenUnrelatedAppActive && !isPinnedVisible {
                hideTabBar()
            }
        }
    }

    private func startTimers() {
        // Low-overhead adaptive dock tracker (0.6s): skips CGWindowList/AX completely when idle or in unrelated apps.
        trackingTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncTabBarWithActiveNativeWindow()
            }
        }
        trackingTimer?.tolerance = 0.2

        // Polls Accessibility trust and external edits to providers.json / usage.json (3.0s)
        trustPollTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let wasTrusted = self.isAccessibilityTrusted
                self.isAccessibilityTrusted = AccessibilityHelper.isTrusted(prompt: false)
                if self.isTabBarVisible {
                    self.stageManagerState = StageManagerDetector.currentState()
                }

                if let diskMod = Self.fileModDate(at: self.configStore.configURL),
                   diskMod != self.lastLoadedConfigModDate {
                    self.reloadConfig(showHint: false)
                }

                let usageMod = self.usageStore.modDate()
                if usageMod != self.lastLoadedUsageModDate, let usage = try? self.usageStore.load() {
                    self.usageConfig = usage
                    self.lastLoadedUsageModDate = usageMod
                }

                if !wasTrusted && self.isAccessibilityTrusted {
                    self.statusHint = L10n.t("辅助功能权限已生效", "Accessibility permission granted")
                    self.clearHintSoon()
                    self.alignActiveWindowToWorkspace()
                }
            }
        }
        trustPollTimer?.tolerance = 0.6

        // Refreshes minute-granularity countdown labels every 30s (only while tab bar is visible)
        // and runs background CLI quota refreshes for Codex (ChatGPT) and Antigravity (Gemini).
        quotaPollTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isTabBarVisible else { return }
                self.clockTick = Date()
                async let codex: Void = self.refreshCodexQuotaIfVisible()
                async let gemini: Void = self.refreshGeminiQuotaIfVisible()
                _ = await (codex, gemini)
            }
        }
        quotaPollTimer?.tolerance = 3.0

        // Pointer-gated 2.0s UI quota detector (only runs when user recently moved/clicked in Gemini/Claude)
        uiQuotaScanTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollActiveUIQuotaIfVisible()
            }
        }
        uiQuotaScanTimer?.tolerance = 0.4
    }

    private func syncTabBarWithActiveNativeWindow() {
        guard !isDraggingTabBar, !isSwitchingTab else { return }

        // Auto-recover visibility: fast zero-cost bundleId check first before touching CGWindowList/AX.
        if !isTabBarVisible {
            guard let frontmost = NSWorkspace.shared.frontmostApplication,
                  let matched = matchedNativeProvider(for: frontmost) else {
                return
            }
            if hasOnScreenWindow(forPID: frontmost.processIdentifier) {
                activeProviderId = matched.id
                if isAccessibilityTrusted,
                   let axWin = AccessibilityHelper.primaryWindow(for: frontmost.processIdentifier),
                   let frame = AccessibilityHelper.getFrame(of: axWin) {
                    let safeFrame = ensureNoTopOverlap(axWindow: axWin, currentFrame: frame, force: true)
                    dockTabBarAbove(contentRect: safeFrame)
                }
                showTabBar(force: true)
            }
            return
        }

        // Skip expensive CGWindowList / AX IPC when user hasn't touched mouse or keyboard recently,
        // running a lightweight space-presence sanity check only once every ~3 seconds (5 ticks) while idle.
        let activeInput = recentUserInput(within: 3.0)
        trackingIdleTickCount = activeInput ? 0 : (trackingIdleTickCount + 1)
        if !activeInput && (trackingIdleTickCount % 5 != 0) {
            return
        }

        // If user switched to another Space/Desktop or hid/minimized the AI window, hide the tab bar cleanly.
        if !isPinnedVisible && config.settings.autoHideWhenUnrelatedAppActive && Date() > manualSummonGraceUntil {
            let webOnScreen = isWebWindowVisible
                && hasOnScreenWindow(forPID: ProcessInfo.processInfo.processIdentifier)
            let nativeAIOnScreen: Bool = {
                guard let frontmost = NSWorkspace.shared.frontmostApplication,
                      matchedNativeProvider(for: frontmost) != nil else {
                    return false
                }
                return hasOnScreenWindow(forPID: frontmost.processIdentifier)
            }()
            if !webOnScreen && !nativeAIOnScreen {
                hideTabBar()
                return
            }
        }

        // Only poll AX window move/resize when user actually interacted recently.
        guard activeInput, isAccessibilityTrusted else { return }
        guard let active = activeProvider, active.kind == .nativeApp else { return }
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              active.matches(runningApp: frontmost),
              hasOnScreenWindow(forPID: frontmost.processIdentifier),
              let axWin = AccessibilityHelper.primaryWindow(for: frontmost.processIdentifier),
              let rawFrame = AccessibilityHelper.getFrame(of: axWin) else {
            return
        }

        // If user dragged or maximized the AI window up into the tab bar strip, push its top cleanly below the bar.
        let frame = ensureNoTopOverlap(axWindow: axWin, currentFrame: rawFrame, force: false)

        guard let panel = tabBarPanel else { return }
        let expectedX = frame.origin.x
        let expectedWidth = frame.width
        let deltaX = abs(panel.frame.origin.x - expectedX)
        let deltaW = abs(panel.frame.width - expectedWidth)
        let deltaY = abs(panel.frame.origin.y - (frame.maxY + gapBetweenBarAndWindow))

        if deltaX > 3 || deltaW > 3 || deltaY > 3 {
            dockTabBarAbove(contentRect: frame)
        }
    }

    private func clearHintSoon() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            self.statusHint = nil
        }
    }
}
