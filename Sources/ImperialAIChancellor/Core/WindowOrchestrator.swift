import AppKit
import Combine
import Foundation

@MainActor
final class WindowOrchestrator: ObservableObject {
    @Published private(set) var config: ChancellorConfig
    @Published private(set) var usageConfig: UsageConfig
    @Published private(set) var clockTick: Date = Date()
    @Published private(set) var activeProviderId: String? {
        didSet {
            if activeProviderId != oldValue {
                syncTimersForCurrentState()
            }
        }
    }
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

    // Cached provider metadata (recomputed only when config or running/installed apps change)
    private var codexSupportedIds: Set<String> = []
    private var geminiSupportedIds: Set<String> = []
    private var claudeSupportedIds: Set<String> = []
    private var usageSurfaces: [String: QuotaInspector.UsageSurface] = [:]
    private var cachedResolvedAppPaths: [String: String] = [:]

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

    private struct OnScreenWindowInfo {
        let pid: pid_t
        let windowNumber: Int
        let frame: NSRect
    }

    private var tabBarPanel: TabBarPanel?
    private var workspaceFrame: NSRect = .zero
    private var hasCustomDraggedWorkspace: Bool = false
    private var isDraggingTabBar: Bool = false
    private var isSwitchingTab: Bool = false
    private var isManagedContextFrontmost: Bool = false
    private var isManuallyHidden: Bool = false
    private var manuallyHiddenBundleId: String?
    private var dragStartTabBarOrigin: NSPoint = .zero
    private var dragStartActiveWindowFrame: NSRect?
    private var dragActiveAXWindow: AXUIElement?
    private var trackingTimer: Timer?
    private var trustPollTimer: Timer?
    private var trustPollInterval: TimeInterval = 0
    private var quotaPollTimer: Timer?
    private var uiQuotaScanTimer: Timer?
    private var trackingIdleTickCount: Int = 0
    private var lastPassiveQuotaSyncAt: [String: Date] = [:]
    private var lastClaudeScanMissAt: Date = .distantPast
    private var codexQuotaRequest: (providerID: String, task: Task<(ProviderQuota?, String), Never>)?
    private var nextCodexQuotaRefreshAt: Date = .distantPast
    private var geminiQuotaRequest: (providerID: String, task: Task<(ProviderQuota?, String), Never>)?
    private var nextGeminiQuotaRefreshAt: Date = .distantPast
    private var claudeQuotaRequest: (providerID: String, task: Task<(ProviderQuota?, String), Never>)?
    private var nextClaudeQuotaRefreshAt: Date = .distantPast
    private static let claudePassiveRefreshInterval: TimeInterval = 600
    private var switchTask: Task<Void, Never>?
    private var clearHintTask: Task<Void, Never>?
    private var tabSwitchRequestID = UUID()
    private var lastOverlapCorrectionAt: Date = .distantPast
    private var lastLoadedConfigModDate: Date?
    private var lastLoadedUsageModDate: Date?
    private var manualSummonGraceUntil: Date = Date().addingTimeInterval(15)
    private var workspaceObserverTokens: [NSObjectProtocol] = []

    var onCommandHotkeysShouldUpdate: ((Bool) -> Void)?
    var onGlassStyleChanged: ((GlassStyle) -> Void)?

    var enabledProviders: [AIProvider] {
        config.providers.filter { $0.enabled }
    }

    var shouldEnableCommandNumberHotkeys: Bool {
        Self.shouldEnableCommandShortcuts(
            globalEnabled: config.settings.globalCommandShortcuts,
            isTabBarVisible: isTabBarVisible,
            isManagedContextFrontmost: isManagedContextFrontmost
        )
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
        let loaded = configStore.loadOrInitialize()
        self.config = loaded.config
        self.usageConfig = (try? self.usageStore.load()) ?? .empty
        self.lastLoadedConfigModDate = Self.fileModDate(at: configStore.configURL)
        self.lastLoadedUsageModDate = self.usageStore.modDate()

        if loaded.error != nil {
            self.statusHint = L10n.t(
                "providers.json 解析失败，已保留默认配置（不会覆盖原文件）",
                "Failed to parse providers.json; using fallback without overwriting disk"
            )
        }

        rebuildProviderMetadataCache()
        refreshEnvironmentState()
        updateManagedFrontmostState(app: NSWorkspace.shared.frontmostApplication)
        workspaceFrame = computeDefaultWorkspaceFrame()

        setupWorkspaceObservers()
        syncTimersForCurrentState()
    }

    func shutdown() {
        trackingTimer?.invalidate()
        trackingTimer = nil
        trustPollTimer?.invalidate()
        trustPollTimer = nil
        quotaPollTimer?.invalidate()
        quotaPollTimer = nil
        uiQuotaScanTimer?.invalidate()
        uiQuotaScanTimer = nil
        switchTask?.cancel()
        clearHintTask?.cancel()
        codexQuotaRequest?.task.cancel()
        codexQuotaRequest = nil
        geminiQuotaRequest?.task.cancel()
        geminiQuotaRequest = nil
        claudeQuotaRequest?.task.cancel()
        claudeQuotaRequest = nil
        let nc = NSWorkspace.shared.notificationCenter
        for token in workspaceObserverTokens {
            nc.removeObserver(token)
        }
        workspaceObserverTokens.removeAll()
    }

    var activeProvider: AIProvider? {
        guard let activeProviderId else { return nil }
        return enabledProviders.first { $0.id == activeProviderId }
    }

    func supportsCodexQuota(for providerId: String) -> Bool {
        codexSupportedIds.contains(providerId)
    }

    func supportsGeminiQuota(for providerId: String) -> Bool {
        geminiSupportedIds.contains(providerId)
    }

    func supportsClaudeQuota(for providerId: String) -> Bool {
        claudeSupportedIds.contains(providerId)
    }

    func cachedAppPath(for providerId: String) -> String? {
        cachedResolvedAppPaths[providerId]
    }

    func attach(tabBarPanel: TabBarPanel) {
        self.tabBarPanel = tabBarPanel
        positionTabBarAtWorkspaceTop()
        showTabBar(force: true)
        Task {
            async let codex: Void = refreshCodexQuotaIfVisible()
            async let gemini: Void = refreshGeminiQuotaIfVisible()
            async let claude: Void = refreshClaudeQuotaIfVisible()
            _ = await (codex, gemini, claude)
        }
    }

    // MARK: - Pure Testable Helpers

    nonisolated static func shouldMergeFetchedQuota(
        currentOnDisk: ProviderQuota?,
        baseline: ProviderQuota?
    ) -> Bool {
        (currentOnDisk ?? ProviderQuota()) == (baseline ?? ProviderQuota())
    }

    /// Runs blocking CLI work off the main actor and forwards cancellation into it. A bare
    /// `Task.detached` does not inherit cancellation, so a cancelled sync (tab removed, app quitting)
    /// used to leave the reader's `Task.isCancelled` checks false and its child process running to timeout.
    nonisolated static func runCancellableOffMain<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let worker = Task.detached(priority: .utility) { try work() }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    nonisolated static func shouldEnableCommandShortcuts(
        globalEnabled: Bool,
        isTabBarVisible: Bool,
        isManagedContextFrontmost: Bool
    ) -> Bool {
        globalEnabled || (isTabBarVisible && isManagedContextFrontmost)
    }

    nonisolated static func shouldAutoRecoverVisibility(
        isTabBarVisible: Bool,
        isManuallyHidden: Bool,
        frontmostBundleId: String?,
        manuallyHiddenBundleId: String?
    ) -> Bool {
        guard !isTabBarVisible else { return false }
        if isManuallyHidden {
            if let hiddenBid = manuallyHiddenBundleId, let frontBid = frontmostBundleId, hiddenBid == frontBid {
                return false
            }
            if manuallyHiddenBundleId == nil {
                return false
            }
        }
        return true
    }

    /// Two-pass provider matching: Pass 1 checks exact configured `appPath` or primary `bundleId`;
    /// Pass 2 checks `alternateBundleIds` ONLY if no enabled provider claimed the app in Pass 1.
    nonisolated static func bestMatchingProvider(
        in providers: [AIProvider],
        bundleId: String?,
        bundlePath: String?
    ) -> AIProvider? {
        let stdBundlePath = bundlePath.map { URL(fileURLWithPath: $0).standardizedFileURL.path }

        // Pass 1: exact path or primary bundle ID
        for provider in providers where provider.kind == .nativeApp {
            if let appPath = provider.appPath,
               let stdBundlePath,
               URL(fileURLWithPath: appPath).standardizedFileURL.path == stdBundlePath {
                return provider
            }
            if let bid = bundleId, !bid.isEmpty, provider.bundleId == bid {
                return provider
            }
        }

        // Pass 2: fallback alternateBundleIds
        if let bid = bundleId, !bid.isEmpty {
            for provider in providers where provider.kind == .nativeApp {
                if let alternates = provider.alternateBundleIds, alternates.contains(bid) {
                    return provider
                }
            }
        }
        return nil
    }

    // MARK: - Config Management

    private static func fileModDate(at url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    private func rebuildProviderMetadataCache() {
        var codexSet: Set<String> = []
        var geminiSet: Set<String> = []
        var claudeSet: Set<String> = []
        var surfaces: [String: QuotaInspector.UsageSurface] = [:]
        var pathMap: [String: String] = [:]

        for provider in config.providers where provider.kind == .nativeApp {
            if let url = provider.resolvedAppURL {
                pathMap[provider.id] = url.path
            }
            if CodexQuotaReader.supports(provider) {
                codexSet.insert(provider.id)
            }
            if GeminiQuotaReader.supports(provider) {
                geminiSet.insert(provider.id)
            }
            if ClaudeQuotaReader.supports(provider) {
                claudeSet.insert(provider.id)
            }
            if let surface = QuotaInspector.usageSurface(forBundleId: provider.resolvedBundleId) {
                surfaces[provider.id] = surface
            }
        }
        codexSupportedIds = codexSet
        geminiSupportedIds = geminiSet
        claudeSupportedIds = claudeSet
        usageSurfaces = surfaces
        cachedResolvedAppPaths = pathMap
    }

    /// Safely loads the latest on-disk config, applies `mutate`, writes atomically, and only publishes
    /// in-memory state if persistence succeeds. Refuses to overwrite a syntactically broken `providers.json`.
    @discardableResult
    private func mutateAndPersistConfig(_ mutate: (inout ChancellorConfig) -> Void) -> Bool {
        var latest: ChancellorConfig
        switch configStore.loadResult() {
        case let .loaded(decoded):
            latest = decoded
        case .missingFile:
            latest = config
        case .failed:
            setStatusHint(L10n.t(
                "providers.json 格式有误，已取消写入以防覆盖原配置",
                "providers.json is invalid; save skipped to protect your file"
            ))
            return false
        }

        mutate(&latest)
        do {
            try configStore.save(latest)
            config = latest
            lastLoadedConfigModDate = Self.fileModDate(at: configStore.configURL)
            rebuildProviderMetadataCache()
            pruneWebViewsAndCancelStaleRequests()
            return true
        } catch {
            setStatusHint(L10n.t(
                "保存 providers.json 失败：\(error.localizedDescription)",
                "Failed to save providers.json: \(error.localizedDescription)"
            ))
            return false
        }
    }

    private func pruneWebViewsAndCancelStaleRequests() {
        let activeWeb = enabledProviders.filter { $0.kind == .web }
        _webWindowController?.pruneWebViews(keeping: activeWeb)

        let enabledIds = Set(enabledProviders.map(\.id))
        if let activeId = activeProviderId, !enabledIds.contains(activeId) {
            activeProviderId = nil
        }
        if let req = codexQuotaRequest, !enabledIds.contains(req.providerID) {
            req.task.cancel()
            codexQuotaRequest = nil
        }
        if let req = geminiQuotaRequest, !enabledIds.contains(req.providerID) {
            req.task.cancel()
            geminiQuotaRequest = nil
        }
        if let req = claudeQuotaRequest, !enabledIds.contains(req.providerID) {
            req.task.cancel()
            claudeQuotaRequest = nil
        }
    }

    func reloadConfig(showHint: Bool = true) {
        switch configStore.loadResult() {
        case let .loaded(decoded):
            config = decoded
            lastLoadedConfigModDate = Self.fileModDate(at: configStore.configURL)
            rebuildProviderMetadataCache()
            pruneWebViewsAndCancelStaleRequests()
            refreshEnvironmentState()
            updateManagedFrontmostState(app: NSWorkspace.shared.frontmostApplication)
            notifyCommandHotkeyPolicy()
            onGlassStyleChanged?(config.settings.glassStyle)
            syncTimersForCurrentState()
            if showHint {
                setStatusHint(L10n.t("配置已重新加载", "Configuration reloaded"))
            }
        case .missingFile:
            if showHint {
                setStatusHint(L10n.t("未找到 providers.json，保留当前内存配置", "providers.json not found; keeping active configuration"))
            }
        case .failed:
            lastLoadedConfigModDate = Self.fileModDate(at: configStore.configURL)
            setStatusHint(L10n.t(
                "providers.json 解析失败，已保留上次有效配置",
                "Failed to parse providers.json; keeping last valid configuration"
            ))
        }
    }

    func updateLayoutMode(_ mode: LayoutMode) {
        guard mutateAndPersistConfig({ $0.settings.layoutMode = mode }) else { return }
        refreshEnvironmentState()
        if isTabBarVisible {
            alignActiveWindowToWorkspace()
        }
    }

    func updateGlassStyle(_ style: GlassStyle) {
        guard mutateAndPersistConfig({ $0.settings.glassStyle = style }) else { return }
        onGlassStyleChanged?(style)
    }

    func toggleLaunchAtLogin() {
        switch LoginItemManager.status {
        case .requiresApproval:
            LoginItemManager.openLoginItemsSettings()
            setStatusHint(L10n.t(
                "请在系统设置「登录项」中批准启用",
                "Approve Imperial AI Chancellor in System Settings → Login Items"
            ))
            return
        case .enabled:
            do {
                try LoginItemManager.setEnabled(false)
                setStatusHint(L10n.t("已关闭开机自启动", "Launch at Login disabled"))
            } catch {
                setStatusHint(L10n.t(
                    "无法关闭开机自启动：\(error.localizedDescription)",
                    "Could not disable Launch at Login: \(error.localizedDescription)"
                ))
            }
        default:
            do {
                try LoginItemManager.setEnabled(true)
                if LoginItemManager.requiresApproval {
                    LoginItemManager.openLoginItemsSettings()
                    setStatusHint(L10n.t(
                        "已注册登录项，请在系统设置中批准启用",
                        "Registered — approve in System Settings → Login Items"
                    ))
                } else {
                    setStatusHint(L10n.t("已开启开机自启动", "Launch at Login enabled"))
                }
            } catch {
                setStatusHint(L10n.t(
                    "无法更改开机自启动（\(error.localizedDescription)）",
                    "Could not enable Launch at Login (\(error.localizedDescription))"
                ))
            }
        }
    }

    func toggleAutoAlign() {
        _ = mutateAndPersistConfig { $0.settings.autoAlignWindows.toggle() }
    }

    func toggleAutoHide() {
        guard mutateAndPersistConfig({ $0.settings.autoHideWhenUnrelatedAppActive.toggle() }) else { return }
        if !config.settings.autoHideWhenUnrelatedAppActive {
            isManuallyHidden = false
            manuallyHiddenBundleId = nil
            showTabBar(force: true)
        }
    }

    func toggleGlobalCommandShortcuts() {
        guard mutateAndPersistConfig({ $0.settings.globalCommandShortcuts.toggle() }) else { return }
        notifyCommandHotkeyPolicy()
    }

    private func notifyCommandHotkeyPolicy() {
        onCommandHotkeysShouldUpdate?(shouldEnableCommandNumberHotkeys)
    }

    func togglePinVisible() {
        isPinnedVisible.toggle()
        if isPinnedVisible {
            isManuallyHidden = false
            manuallyHiddenBundleId = nil
            showTabBar(force: true)
        }
        notifyCommandHotkeyPolicy()
    }

    func presentAddProvider() {
        let existingIds = Set(config.providers.map(\.id))
        addProviderPresenter.present(existingIds: existingIds) { [weak self] newProvider in
            guard let self else { return }
            var addedProvider = newProvider
            let saved = self.mutateAndPersistConfig { latest in
                let latestIds = Set(latest.providers.map(\.id))
                if latestIds.contains(addedProvider.id) {
                    addedProvider.id = AddProviderValidation.uniqueProviderId(
                        for: addedProvider.name,
                        existingIds: latestIds
                    )
                }
                latest.providers.append(addedProvider)
            }
            guard saved else { return }
            self.refreshRunningApps()
            self.switchTo(provider: addedProvider)
        }
    }

    func removeProvider(id: String) {
        let removedWasWeb = config.providers.first(where: { $0.id == id })?.kind == .web
        guard mutateAndPersistConfig({ latest in
            latest.providers.removeAll { $0.id == id }
        }) else { return }
        if removedWasWeb {
            _webWindowController?.removeWebView(for: id)
        }
        if activeProviderId == id {
            activeProviderId = nil
        }
        syncVisibilityForCurrentSpace()
    }

    func rescanInstalledProviders() {
        var addedNames: [String] = []
        let saved = mutateAndPersistConfig { latest in
            let newlyFound = ProviderDiscovery.newlyDiscoveredProviders(notIn: latest.providers)
            guard !newlyFound.isEmpty else { return }
            latest.providers.append(contentsOf: newlyFound)
            addedNames = newlyFound.map(\.name)
        }
        guard saved else { return }
        guard !addedNames.isEmpty else {
            setStatusHint(L10n.t("已扫描，未发现新的 AI 应用", "Scan complete — no new AI apps found"))
            return
        }
        refreshRunningApps()
        let names = addedNames.joined(separator: L10n.t("、", ", "))
        setStatusHint(L10n.t("已自动发现：\(names)", "Discovered: \(names)"))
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
            setStatusHint(L10n.t("无法创建用量配置文件", "Unable to create usage.json"))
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
            lastLoadedUsageModDate = usageStore.modDate()
        }
        if usageConfig != latest {
            usageConfig = latest
            clockTick = Date()
        }
        return quota
    }

    func presentQuotaEditor(for provider: AIProvider) {
        var current = quota(for: provider.id)
        if supportsCodexQuota(for: provider.id), current.usageURL == nil {
            current.usageURL = CodexQuotaReader.usagePage
        }
        quotaEditorPresenter.present(
            provider: provider,
            quota: current,
            onScanLive: { [weak self] in
                guard let self else {
                    return (nil, L10n.t("内部状态不可用", "Internal state unavailable"))
                }
                if self.supportsCodexQuota(for: provider.id) { return await self.refreshCodexQuota(for: provider) }
                if self.supportsGeminiQuota(for: provider.id) { return await self.refreshGeminiQuota(for: provider) }
                if self.supportsClaudeQuota(for: provider.id) {
                    let (synced, message) = await self.refreshClaudeQuota(for: provider)
                    if synced != nil { return (synced, message) }
                    // Without the CLI, an open Settings → Usage page in Claude Desktop can still be read.
                    let (scanned, scanMessage) = self.scanVisibleQuotaNow(for: provider)
                    return scanned != nil ? (scanned, scanMessage) : (nil, message)
                }
                return self.scanVisibleQuotaNow(for: provider)
            },
            onSave: { [weak self] edit in
                guard let self else { return false }
                do {
                    try self.mutateQuota(for: provider.id) { $0.applyManualEdit(edit) }
                    self.setStatusHint(L10n.t("\(provider.name) 用量已更新", "\(provider.name) quota updated"))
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
            nextCodexQuotaRefreshAt = startedAt.addingTimeInterval(1800)
            return (nil, L10n.t("未找到 Codex CLI，请检查 ChatGPT 桌面应用的安装。", "Codex CLI not found. Check your ChatGPT desktop installation."))
        }

        // Capture exact on-disk quota baseline before spawning so same-second manual/external edits are never overwritten.
        let baselineQuota = (try? usageStore.load().quotas[provider.id]) ?? usageConfig.quotas[provider.id]

        let task = Task { @MainActor [weak self] () -> (ProviderQuota?, String) in
            guard let self else {
                return (nil, L10n.t("内部状态不可用", "Internal state unavailable"))
            }
            defer { self.codexQuotaRequest = nil }
            let fetched: ProviderQuota
            do {
                fetched = try await Self.runCancellableOffMain {
                    try CodexQuotaReader.read(executable: executable, appURL: appURL)
                }
            } catch {
                if !Task.isCancelled, let delay = (error as? CodexQuotaReader.ReadError)?.passiveRetryDelay {
                    self.nextCodexQuotaRefreshAt = Date().addingTimeInterval(delay)
                }
                return (nil, error.localizedDescription)
            }

            guard !Task.isCancelled else {
                return (nil, CodexQuotaReader.ReadError.cancelled.localizedDescription)
            }
            guard self.enabledProviders.contains(provider) else {
                return (nil, L10n.t("ChatGPT 标签已变更，请重试。", "ChatGPT tab changed. Please try again."))
            }
            do {
                var didMerge = false
                let saved = try self.mutateQuota(for: provider.id) { quota in
                    guard Self.shouldMergeFetchedQuota(currentOnDisk: quota, baseline: baselineQuota) else { return }
                    quota = fetched
                    didMerge = true
                }
                guard didMerge else {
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
              let provider = enabledProviders.first(where: { supportsCodexQuota(for: $0.id) }) else { return }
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
            nextGeminiQuotaRefreshAt = startedAt.addingTimeInterval(1800)
            return (nil, L10n.t("未找到 Antigravity CLI（agy），请检查 Gemini.app 安装。", "Antigravity CLI (agy) not found. Check your Gemini.app installation."))
        }

        let baselineQuota = (try? usageStore.load().quotas[provider.id]) ?? usageConfig.quotas[provider.id]

        let task = Task { @MainActor [weak self] () -> (ProviderQuota?, String) in
            guard let self else {
                return (nil, L10n.t("内部状态不可用", "Internal state unavailable"))
            }
            defer { self.geminiQuotaRequest = nil }

            let fetched: ProviderQuota
            do {
                fetched = try await Self.runCancellableOffMain {
                    try GeminiQuotaReader.read(executable: executable, appURL: appURL)
                }
            } catch {
                // Back off passive polling for errors a retry in 3 minutes will not fix;
                // pause for 24h if `/usage` ever stops being handled as a zero-token local command.
                switch error as? GeminiQuotaReader.ReadError {
                case .notSignedIn:
                    self.nextGeminiQuotaRefreshAt = Date().addingTimeInterval(600)
                case .untrustedBundle:
                    self.nextGeminiQuotaRefreshAt = Date().addingTimeInterval(1800)
                case .notLocalCommand:
                    self.nextGeminiQuotaRefreshAt = Date().addingTimeInterval(86_400)
                default:
                    break
                }
                return (nil, error.localizedDescription)
            }

            guard !Task.isCancelled else {
                return (nil, GeminiQuotaReader.ReadError.cancelled.localizedDescription)
            }
            guard self.enabledProviders.contains(provider) else {
                return (nil, L10n.t("Gemini 标签已变更，请重试。", "Gemini tab changed. Please try again."))
            }
            do {
                var didMerge = false
                let saved = try self.mutateQuota(for: provider.id) { quota in
                    guard Self.shouldMergeFetchedQuota(currentOnDisk: quota, baseline: baselineQuota) else { return }
                    quota = fetched
                    didMerge = true
                }
                guard didMerge else {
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
              let provider = enabledProviders.first(where: { supportsGeminiQuota(for: $0.id) }) else { return }
        _ = await refreshGeminiQuota(for: provider)
    }

    private func refreshClaudeQuota(for provider: AIProvider) async -> (ProviderQuota?, String) {
        if let request = claudeQuotaRequest {
            guard request.providerID == provider.id else {
                return (nil, L10n.t("正在读取另一个 Claude 标签，请稍后重试。", "Another Claude tab is currently syncing. Please try again shortly."))
            }
            return await request.task.value
        }
        let startedAt = Date()
        // Claude's limits change only as it is used, so poll less often than Codex/Gemini; the
        // refresh still snaps to the next reset, and the quota panel's Sync button reads on demand.
        nextClaudeQuotaRefreshAt = startedAt.addingTimeInterval(Self.claudePassiveRefreshInterval)

        guard let executable = ClaudeQuotaReader.locateExecutable() else {
            nextClaudeQuotaRefreshAt = startedAt.addingTimeInterval(1800)
            return (nil, ClaudeQuotaReader.ReadError.executableNotFound.localizedDescription)
        }

        let baselineQuota = (try? usageStore.load().quotas[provider.id]) ?? usageConfig.quotas[provider.id]

        let task = Task { @MainActor [weak self] () -> (ProviderQuota?, String) in
            guard let self else {
                return (nil, L10n.t("内部状态不可用", "Internal state unavailable"))
            }
            defer { self.claudeQuotaRequest = nil }

            let fetched: ProviderQuota
            do {
                let raw = try await Self.runCancellableOffMain {
                    try ClaudeQuotaReader.run(executable: executable)
                }
                fetched = try ClaudeQuotaReader.interpret(raw)
            } catch {
                // Back off passive polling for errors a retry in 3 minutes will not fix.
                switch error as? ClaudeQuotaReader.ReadError {
                case .notSignedIn?:
                    self.nextClaudeQuotaRefreshAt = Date().addingTimeInterval(600)
                case .untrustedBinary?, .missingQuota?:
                    self.nextClaudeQuotaRefreshAt = Date().addingTimeInterval(1800)
                case .notLocalCommand?:
                    self.nextClaudeQuotaRefreshAt = Date().addingTimeInterval(24 * 3600)
                default:
                    break
                }
                return (nil, error.localizedDescription)
            }

            guard !Task.isCancelled else {
                return (nil, ClaudeQuotaReader.ReadError.cancelled.localizedDescription)
            }
            guard self.enabledProviders.contains(provider) else {
                return (nil, L10n.t("Claude 标签已变更，请重试。", "Claude tab changed. Please try again."))
            }
            do {
                var didMerge = false
                let saved = try self.mutateQuota(for: provider.id) { quota in
                    guard Self.shouldMergeFetchedQuota(currentOnDisk: quota, baseline: baselineQuota) else { return }
                    quota = fetched
                    didMerge = true
                }
                guard didMerge else {
                    return (nil, L10n.t("用量已在读取期间更新，请再试一次。", "Quota was updated while syncing. Please try again."))
                }
                let now = Date()
                let nextReset = [saved.resetAt, saved.weeklyResetAt].compactMap { $0 }
                    .filter { $0 > now }.min()
                if let nextReset {
                    self.nextClaudeQuotaRefreshAt = min(
                        self.nextClaudeQuotaRefreshAt, max(nextReset, now.addingTimeInterval(10))
                    )
                }
                let summary = saved.compactPillText() ?? ""
                return (saved, L10n.t("已从 Claude Code 同步。\(summary)", "Synced from Claude Code. \(summary)"))
            } catch {
                return (nil, L10n.t("已读到 Claude 额度，但无法写入用量配置文件。", "Read Claude quota, but failed to write usage.json."))
            }
        }
        claudeQuotaRequest = (provider.id, task)
        return await task.value
    }

    private func refreshClaudeQuotaIfVisible() async {
        guard isTabBarVisible, Date() >= nextClaudeQuotaRefreshAt,
              let provider = enabledProviders.first(where: { supportsClaudeQuota(for: $0.id) }) else { return }
        _ = await refreshClaudeQuota(for: provider)
    }

    /// True while the Claude Code CLI keeps this provider's quota fresh, so the AX page scanner can rest.
    private func hasFreshClaudeCLIQuota(for providerId: String, now: Date = Date()) -> Bool {
        let current = quota(for: providerId)
        guard current.source == ClaudeQuotaReader.source, let updatedAt = current.updatedAt else { return false }
        return now.timeIntervalSince(updatedAt) < 600
    }

    func scanVisibleQuotaNow(for provider: AIProvider) -> (ProviderQuota?, String) {
        guard let surface = usageSurfaces[provider.id] else {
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
        guard let match = QuotaInspector.inspectVisibleQuota(for: app.processIdentifier, surface: surface) else {
            if surface == .claudeUsagePage {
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
            quota.applyUIReading(match, resetTolerance: resetTolerance)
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
        // Passive UI scanning is only used when Claude.app is frontmost and user recently interacted.
        guard isAccessibilityTrusted, isTabBarVisible, !isDraggingTabBar, !isSwitchingTab else { return }
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              let matched = matchedNativeProvider(for: frontmost),
              usageSurfaces[matched.id] == .claudeUsagePage else {
            return
        }
        guard recentPointerActivity(within: 3.5) else { return }
        let now = Date()
        if hasFreshClaudeCLIQuota(for: matched.id, now: now) { return }
        if let lastSync = lastPassiveQuotaSyncAt[matched.id], now.timeIntervalSince(lastSync) < 45 {
            return
        }
        // Back off 12s after a miss so normal Claude chatting doesn't walk the AX tree every 2 seconds.
        if now.timeIntervalSince(lastClaudeScanMissAt) < 12 {
            return
        }
        let snapshot = snapshotOnScreenWindows()
        guard hasOnScreenWindow(forPID: frontmost.processIdentifier, in: snapshot) else { return }

        guard let match = QuotaInspector.inspectVisibleQuota(for: frontmost.processIdentifier, surface: .claudeUsagePage) else {
            lastClaudeScanMissAt = now
            return
        }

        lastPassiveQuotaSyncAt[matched.id] = now
        let previous = quota(for: matched.id)
        if let saved = try? mergeUIQuota(match, into: matched.id, resetTolerance: 90), saved != previous {
            setStatusHint(L10n.t("\(matched.name) 用量已同步", "\(matched.name) quota synced"))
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
        isManuallyHidden = false
        manuallyHiddenBundleId = nil
        refreshEnvironmentState()

        activeProviderId = provider.id
        isManagedContextFrontmost = true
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

        let targetContentRect = currentContentRect()

        // Find running app or launch it
        if let running = runningApp(for: provider) {
            let liveStageState = StageManagerDetector.currentState()
            if stageManagerState != liveStageState { stageManagerState = liveStageState }
            let useSafeMode = effectiveStageManagerSafeMode
            activateAndAlign(
                app: running,
                provider: provider,
                targetContentRect: targetContentRect,
                initialDelayMs: useSafeMode ? 220 : 40
            )
        } else if let appURL = provider.resolvedAppURL {
            setStatusHint(L10n.t("正在启动 \(provider.name)…", "Launching \(provider.name)…"), autoClear: false)
            let requestID = tabSwitchRequestID
            let openConfig = NSWorkspace.OpenConfiguration()
            openConfig.activates = false
            NSWorkspace.shared.openApplication(at: appURL, configuration: openConfig) { [weak self] app, error in
                Task { @MainActor in
                    // A newer tab switch owns isSwitchingTab, so leave it alone.
                    guard let self, self.tabSwitchRequestID == requestID else { return }
                    // The tab was removed, disabled or deselected during launch: end this switch,
                    // or tracking and auto-hide (all gated on !isSwitchingTab) stay off for good.
                    guard self.activeProviderId == provider.id,
                          self.enabledProviders.contains(provider) else {
                        self.isSwitchingTab = false
                        self.setStatusHint(nil)
                        self.syncVisibilityForCurrentSpace()
                        return
                    }
                    if let error {
                        self.setStatusHint(L10n.t(
                            "启动 \(provider.name) 失败: \(error.localizedDescription)",
                            "Failed to launch \(provider.name): \(error.localizedDescription)"
                        ))
                        self.isSwitchingTab = false
                        self.syncVisibilityForCurrentSpace()
                        return
                    }
                    self.refreshRunningApps()
                    if let app {
                        self.activateAndAlign(
                            app: app,
                            provider: provider,
                            targetContentRect: self.currentContentRect(),
                            initialDelayMs: 650
                        )
                    } else {
                        self.isSwitchingTab = false
                        self.syncVisibilityForCurrentSpace()
                    }
                }
            }
        } else {
            setStatusHint(L10n.t(
                "未找到 \(provider.name) 应用，请检查 providers.json",
                "\(provider.name) app not found. Check providers.json."
            ))
            isSwitchingTab = false
            syncVisibilityForCurrentSpace()
        }
    }

    private func activateAndAlign(
        app: NSRunningApplication,
        provider: AIProvider,
        targetContentRect: NSRect,
        initialDelayMs: UInt64
    ) {
        app.unhide()
        app.activate()

        // Re-read Stage Manager state right before deciding whether to hide other apps
        // (guards against Stage Manager toggling during a cold app launch).
        let freshStageState = StageManagerDetector.currentState()
        if stageManagerState != freshStageState { stageManagerState = freshStageState }
        if !effectiveStageManagerSafeMode {
            hideOtherManagedNativeApps(exceptPID: app.processIdentifier)
        }

        let targetPID = app.processIdentifier
        switchTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    self.isSwitchingTab = false
                }
            }

            try? await Task.sleep(nanoseconds: initialDelayMs * 1_000_000)
            guard !Task.isCancelled else { return }

            // Re-verify target provider is still enabled and user didn't switch away to Finder/another Space.
            guard self.enabledProviders.contains(provider),
                  self.activeProviderId == provider.id,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else {
                self.isSwitchingTab = false
                self.syncVisibilityForCurrentSpace()
                return
            }

            let freshTargetRect = self.currentContentRect()

            if self.isAccessibilityTrusted && self.config.settings.autoAlignWindows {
                // Retry briefly if the app just launched and is still creating its main window
                for attempt in 0..<10 {
                    guard !Task.isCancelled else { return }
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID,
                          self.enabledProviders.contains(provider) else {
                        self.isSwitchingTab = false
                        self.syncVisibilityForCurrentSpace()
                        return
                    }

                    let snapshot = self.snapshotOnScreenWindows()
                    let frames = self.onScreenFrames(forPID: targetPID, in: snapshot)
                    if let axWindow = AccessibilityHelper.matchingWindow(for: targetPID, onScreenFrames: frames)
                        ?? (attempt >= 4 ? AccessibilityHelper.primaryWindow(for: targetPID) : nil) {
                        if AccessibilityHelper.isFullScreen(axWindow) {
                            self.hideTabBar(manual: false)
                            break
                        }
                        let safeRect = self.clampedContentRect(freshTargetRect)
                        AccessibilityHelper.setFrame(safeRect, of: axWindow)
                        AccessibilityHelper.raise(axWindow)
                        if let actualFrame = AccessibilityHelper.getFrame(of: axWindow) {
                            let finalFrame = self.ensureNoTopOverlap(axWindow: axWindow, currentFrame: actualFrame, force: true)
                            self.dockOrHideForFrame(finalFrame, axWindow: axWindow)
                        } else {
                            self.positionTabBarAtWorkspaceTop()
                        }
                        // Verification pass: some Electron/SwiftUI apps restore their previous frame ~150ms after activate()
                        try? await Task.sleep(nanoseconds: 220_000_000)
                        if !Task.isCancelled,
                           NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID,
                           self.enabledProviders.contains(provider) {
                            let verifySnapshot = self.snapshotOnScreenWindows()
                            let verifyFrames = self.onScreenFrames(forPID: targetPID, in: verifySnapshot)
                            if let freshWin = AccessibilityHelper.matchingWindow(for: targetPID, onScreenFrames: verifyFrames),
                               let freshFrame = AccessibilityHelper.getFrame(of: freshWin) {
                                if AccessibilityHelper.isFullScreen(freshWin) {
                                    self.hideTabBar(manual: false)
                                    break
                                }
                                if abs(freshFrame.minY - safeRect.minY) > 12 || abs(freshFrame.height - safeRect.height) > 12 {
                                    AccessibilityHelper.setFrame(safeRect, of: freshWin)
                                }
                                let verifiedRaw = AccessibilityHelper.getFrame(of: freshWin) ?? safeRect
                                let verified = self.ensureNoTopOverlap(axWindow: freshWin, currentFrame: verifiedRaw, force: true)
                                self.dockOrHideForFrame(verified, axWindow: freshWin)
                            }
                        }
                        break
                    }
                    if attempt < 9 {
                        try? await Task.sleep(nanoseconds: 180_000_000)
                    }
                }
            } else if self.isAccessibilityTrusted {
                let snapshot = self.snapshotOnScreenWindows()
                let frames = self.onScreenFrames(forPID: targetPID, in: snapshot)
                if let axWindow = AccessibilityHelper.matchingWindow(for: targetPID, onScreenFrames: frames),
                   let actualFrame = AccessibilityHelper.getFrame(of: axWindow) {
                    if AccessibilityHelper.isFullScreen(axWindow) {
                        self.hideTabBar(manual: false)
                    } else {
                        let finalFrame = self.ensureNoTopOverlap(axWindow: axWindow, currentFrame: actualFrame, force: true)
                        self.dockOrHideForFrame(finalFrame, axWindow: axWindow)
                    }
                } else {
                    self.positionTabBarAtWorkspaceTop()
                }
            } else {
                self.positionTabBarAtWorkspaceTop()
            }

            guard !Task.isCancelled else { return }
            self.statusHint = nil
            self.isSwitchingTab = false
            self.syncVisibilityForCurrentSpace()
        }
    }

    private func switchToWebProvider(_ provider: AIProvider) {
        let freshStageState = StageManagerDetector.currentState()
        if stageManagerState != freshStageState { stageManagerState = freshStageState }
        if !effectiveStageManagerSafeMode {
            hideOtherManagedNativeApps(exceptPID: nil)
        }

        let contentRect = currentContentRect()
        ensureWebWindowController().show(provider: provider, frame: contentRect)
        dockTabBarAbove(contentRect: contentRect)
        isManagedContextFrontmost = true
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
        setStatusHint(L10n.t("已在后台唤醒全部原生 AI", "Launched all native AI apps in background"))
    }

    // MARK: - Dragging & Alignment

    func beginTabBarDrag() {
        guard let panel = tabBarPanel else { return }
        isDraggingTabBar = true
        dragStartTabBarOrigin = panel.frame.origin

        if let active = activeProvider {
            switch active.kind {
            case .nativeApp:
                let snapshot = snapshotOnScreenWindows()
                if isAccessibilityTrusted,
                   let app = runningApp(for: active),
                   let axWin = AccessibilityHelper.matchingWindow(
                       for: app.processIdentifier,
                       onScreenFrames: onScreenFrames(forPID: app.processIdentifier, in: snapshot)
                   ),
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

        // Choose target display from the candidate position BEFORE clamping Y so vertical multi-monitor drags work.
        let candidateOrigin = NSPoint(
            x: dragStartTabBarOrigin.x + deltaX,
            y: dragStartTabBarOrigin.y + deltaY
        )
        let candidateRect = NSRect(origin: candidateOrigin, size: panel.frame.size)
        let screen = screenFor(rect: candidateRect)
        let visible = screen.visibleFrame
        let maxBarY = visible.maxY - tabBarHeight - 2

        let clampedBarY = min(maxBarY, max(visible.minY + 120, candidateOrigin.y))
        let effectiveDeltaY = clampedBarY - dragStartTabBarOrigin.y

        let newBarOrigin = NSPoint(
            x: candidateOrigin.x,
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
            let snapshot = snapshotOnScreenWindows()
            if let app = runningApp(for: active),
               let axWin = AccessibilityHelper.matchingWindow(
                   for: app.processIdentifier,
                   onScreenFrames: onScreenFrames(forPID: app.processIdentifier, in: snapshot)
               ) ?? AccessibilityHelper.primaryWindow(for: app.processIdentifier) {
                app.activate()
                AccessibilityHelper.setFrame(contentRect, of: axWin)
                if let actual = AccessibilityHelper.getFrame(of: axWin) {
                    dockOrHideForFrame(actual, axWindow: axWin)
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
            hideTabBar(manual: true)
        } else {
            isManuallyHidden = false
            manuallyHiddenBundleId = nil
            manualSummonGraceUntil = Date().addingTimeInterval(15)
            showTabBar(force: true)
            if activeProviderId == nil, let first = enabledProviders.first {
                switchTo(provider: first)
            }
        }
    }

    func showTabBar(force: Bool = false) {
        guard let panel = tabBarPanel else { return }
        let wasVisible = isTabBarVisible
        if !wasVisible || force {
            if !wasVisible {
                clockTick = Date()
            }
            panel.orderFrontRegardless()
            if !isTabBarVisible {
                isTabBarVisible = true
            }
            notifyCommandHotkeyPolicy()
            syncTimersForCurrentState()
            if !wasVisible {
                Task {
                    async let codex: Void = refreshCodexQuotaIfVisible()
                    async let gemini: Void = refreshGeminiQuotaIfVisible()
                    async let claude: Void = refreshClaudeQuotaIfVisible()
                    _ = await (codex, gemini, claude)
                }
            }
        }
    }

    func hideTabBar(manual: Bool = false) {
        if manual {
            isManuallyHidden = true
            manuallyHiddenBundleId = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        }
        tabBarPanel?.orderOut(nil)
        if isTabBarVisible {
            isTabBarVisible = false
        }
        notifyCommandHotkeyPolicy()
        syncTimersForCurrentState()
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
        let reserveStrip = StageManagerDetector.shouldReserveLeftStrip(
            layoutMode: config.settings.layoutMode,
            state: stageManagerState
        )
        let leftSafeMargin: CGFloat = reserveStrip ? CGFloat(config.settings.stageManagerLeftMargin) : 6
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
                adjusted.size.height = round(adjusted.height - excess)
            } else {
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

    /// Docks the tab bar cleanly above `frame`, or hides the bar if the window is native fullscreen
    /// or refused AX clamping and would otherwise have its titlebar covered.
    private func dockOrHideForFrame(_ frame: NSRect, axWindow: AXUIElement) {
        if AccessibilityHelper.isFullScreen(axWindow) {
            hideTabBar(manual: false)
            return
        }
        let screen = screenFor(rect: frame)
        let maxTop = maxAllowedContentTop(on: screen)
        if !isPinnedVisible && frame.maxY > maxTop + 8 {
            hideTabBar(manual: false)
            return
        }
        dockTabBarAbove(contentRect: frame)
    }

    private func currentContentRect() -> NSRect {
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

    private func desiredTabBarRect(above contentRect: NSRect) -> NSRect {
        let screen = screenFor(rect: contentRect)
        let visible = screen.visibleFrame

        let barWidth = max(520, contentRect.width)
        var barX = contentRect.origin.x
        var barY = contentRect.maxY + gapBetweenBarAndWindow

        if barY + tabBarHeight > visible.maxY - 2 {
            barY = visible.maxY - tabBarHeight - 2
        }
        if barX < visible.minX + 6 {
            barX = visible.minX + 6
        }
        if barX + barWidth > visible.maxX - 6 {
            barX = max(visible.minX + 6, visible.maxX - barWidth - 6)
        }

        return NSRect(
            x: round(barX),
            y: round(barY),
            width: round(min(barWidth, visible.width - 12)),
            height: tabBarHeight
        )
    }

    private func dockTabBarAbove(contentRect: NSRect) {
        guard let panel = tabBarPanel else { return }
        let barRect = desiredTabBarRect(above: contentRect)
        if abs(panel.frame.origin.x - barRect.origin.x) > 1
            || abs(panel.frame.origin.y - barRect.origin.y) > 1
            || abs(panel.frame.width - barRect.width) > 1
            || abs(panel.frame.height - barRect.height) > 1 {
            panel.setFrame(barRect, display: true)
        }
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
            if let bid = provider.bundleId, runningBundleIds.contains(bid) {
                return true
            }
            return runningApp(for: provider) != nil
        case .web:
            return activeProviderId == provider.id && isWebWindowVisible
        }
    }

    /// Two-pass running app lookup so two installed variants of the same family (e.g. ChatGPT + Codex)
    /// never return each other's running process.
    private func runningApp(for provider: AIProvider) -> NSRunningApplication? {
        guard provider.kind == .nativeApp else { return nil }
        let running = NSWorkspace.shared.runningApplications

        // Pass 1: exact appPath or primary bundleId
        if let appPath = provider.appPath {
            let targetURL = URL(fileURLWithPath: appPath).standardizedFileURL
            if let match = running.first(where: { $0.bundleURL?.standardizedFileURL == targetURL }) {
                return match
            }
        }
        if let bid = provider.bundleId, !bid.isEmpty,
           let match = running.first(where: { $0.bundleIdentifier == bid }) {
            return match
        }

        // Pass 2: alternateBundleIds only if not owned as a primary bundleId by another enabled provider
        if let alternates = provider.alternateBundleIds, !alternates.isEmpty {
            let claimedPrimaries = Set(enabledProviders.filter { $0.id != provider.id }.compactMap(\.bundleId))
            for alt in alternates where !claimedPrimaries.contains(alt) {
                if let match = running.first(where: { $0.bundleIdentifier == alt }) {
                    return match
                }
            }
        }
        return nil
    }

    private func hideOtherManagedNativeApps(exceptPID: pid_t?) {
        for provider in enabledProviders where provider.kind == .nativeApp {
            guard let app = runningApp(for: provider) else { continue }
            if let exceptPID, app.processIdentifier == exceptPID {
                continue
            }
            app.hide()
        }
    }

    func refreshEnvironmentState() {
        let trusted = AccessibilityHelper.isTrusted(prompt: false)
        if isAccessibilityTrusted != trusted {
            isAccessibilityTrusted = trusted
        }
        let smState = StageManagerDetector.currentState()
        if stageManagerState != smState {
            stageManagerState = smState
        }
        refreshRunningApps()
    }

    private func refreshRunningApps() {
        let ids = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
        if runningBundleIds != ids {
            runningBundleIds = ids
        }
    }

    private func setupWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter

        workspaceObserverTokens.append(
            nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                Task { @MainActor in
                    self?.handleFrontmostAppChanged(app)
                }
            }
        )

        workspaceObserverTokens.append(
            nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshRunningApps()
                    self?.rebuildProviderMetadataCache()
                }
            }
        )

        workspaceObserverTokens.append(
            nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshRunningApps()
                }
            }
        )

        workspaceObserverTokens.append(
            nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    // Switching desktops clears prior context's manual hide and re-evaluates visibility.
                    self?.isManuallyHidden = false
                    self?.manuallyHiddenBundleId = nil
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    self?.syncVisibilityForCurrentSpace()
                }
            }
        )
    }

    private func matchedNativeProvider(for app: NSRunningApplication) -> AIProvider? {
        Self.bestMatchingProvider(
            in: enabledProviders,
            bundleId: app.bundleIdentifier,
            bundlePath: app.bundleURL?.path
        )
    }

    private func updateManagedFrontmostState(app: NSRunningApplication?) {
        let managed: Bool
        if let app {
            if app.bundleIdentifier == Bundle.main.bundleIdentifier {
                managed = isWebWindowVisible
            } else {
                managed = matchedNativeProvider(for: app) != nil
            }
        } else {
            managed = false
        }
        if isManagedContextFrontmost != managed {
            isManagedContextFrontmost = managed
            notifyCommandHotkeyPolicy()
            syncTimersForCurrentState()
        }
    }

    /// Takes a single WindowServer snapshot of on-screen layer-0 standard windows on the current Space.
    private func snapshotOnScreenWindows() -> [OnScreenWindowInfo] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        var results: [OnScreenWindowInfo] = []
        results.reserveCapacity(list.count)
        for info in list {
            guard let ownerNum = info["kCGWindowOwnerPID"] as? NSNumber,
                  let winNum = info["kCGWindowNumber"] as? NSNumber else { continue }
            let layer = (info["kCGWindowLayer"] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }
            if let alpha = (info["kCGWindowAlpha"] as? NSNumber)?.doubleValue, alpha <= 0.01 { continue }
            guard let boundsDict = info["kCGWindowBounds"] as? [String: Any],
                  let x = (boundsDict["X"] as? NSNumber)?.doubleValue,
                  let y = (boundsDict["Y"] as? NSNumber)?.doubleValue,
                  let w = (boundsDict["Width"] as? NSNumber)?.doubleValue,
                  let h = (boundsDict["Height"] as? NSNumber)?.doubleValue,
                  w >= 200, h >= 140 else { continue }
            let appKitFrame = CoordinateConverter.axToAppKit(CGRect(x: x, y: y, width: w, height: h))
            results.append(OnScreenWindowInfo(pid: ownerNum.int32Value, windowNumber: winNum.intValue, frame: appKitFrame))
        }
        return results
    }

    private func onScreenFrames(forPID pid: pid_t, in snapshot: [OnScreenWindowInfo]) -> [NSRect] {
        snapshot.compactMap { $0.pid == pid ? $0.frame : nil }
    }

    private func hasOnScreenWindow(forPID pid: pid_t, in snapshot: [OnScreenWindowInfo]) -> Bool {
        snapshot.contains { $0.pid == pid }
    }

    private func isWebWindowOnScreen(in snapshot: [OnScreenWindowInfo]) -> Bool {
        guard let controller = _webWindowController, controller.isVisible else { return false }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let targetNum = controller.windowNumber
        return snapshot.contains { $0.pid == myPID && $0.windowNumber == targetNum }
    }

    private func syncVisibilityForCurrentSpace() {
        guard !isSwitchingTab, !isDraggingTabBar else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication
        updateManagedFrontmostState(app: frontmost)

        if isPinnedVisible || !config.settings.autoHideWhenUnrelatedAppActive {
            return
        }

        if isManuallyHidden {
            return
        }

        let snapshot = snapshotOnScreenWindows()

        // Check if our own WebView window (specifically by windowNumber) is visible on this Space
        if isWebWindowOnScreen(in: snapshot) {
            showTabBar(force: false)
            return
        }

        // Check if the frontmost app is one of our managed AI apps AND actually lives on THIS Space
        if let frontmost,
           let matched = matchedNativeProvider(for: frontmost) {
            let frames = onScreenFrames(forPID: frontmost.processIdentifier, in: snapshot)
            if !frames.isEmpty {
                activeProviderId = matched.id
                if isAccessibilityTrusted,
                   let axWin = AccessibilityHelper.matchingWindow(for: frontmost.processIdentifier, onScreenFrames: frames),
                   let frame = AccessibilityHelper.getFrame(of: axWin) {
                    if AccessibilityHelper.isFullScreen(axWin) {
                        hideTabBar(manual: false)
                        return
                    }
                    let safeFrame = ensureNoTopOverlap(axWindow: axWin, currentFrame: frame, force: true)
                    dockOrHideForFrame(safeFrame, axWindow: axWin)
                    if !isTabBarVisible && safeFrame.maxY <= maxAllowedContentTop(on: screenFor(rect: safeFrame)) + 8 {
                        showTabBar(force: false)
                    }
                    return
                }
                showTabBar(force: false)
                return
            }
        }

        hideTabBar(manual: false)
    }

    private func handleFrontmostAppChanged(_ app: NSRunningApplication?) {
        guard !isSwitchingTab else { return }
        refreshEnvironmentState()

        guard let app else { return }

        // Switching to a different app releases prior context's manual hide flag.
        if isManuallyHidden && app.bundleIdentifier != manuallyHiddenBundleId {
            isManuallyHidden = false
            manuallyHiddenBundleId = nil
        }

        updateManagedFrontmostState(app: app)

        // If our own app activated (e.g. WebView tab or modal sheet), keep tab bar visible only for WebView
        if app.bundleIdentifier == Bundle.main.bundleIdentifier {
            if isWebWindowVisible && !isManuallyHidden {
                showTabBar(force: false)
            }
            return
        }

        if let matched = matchedNativeProvider(for: app) {
            activeProviderId = matched.id
            _webWindowController?.hide()
            if isManuallyHidden {
                return
            }
            let snapshot = snapshotOnScreenWindows()
            let frames = onScreenFrames(forPID: app.processIdentifier, in: snapshot)
            if !frames.isEmpty {
                if isAccessibilityTrusted,
                   let axWin = AccessibilityHelper.matchingWindow(for: app.processIdentifier, onScreenFrames: frames),
                   let frame = AccessibilityHelper.getFrame(of: axWin) {
                    if AccessibilityHelper.isFullScreen(axWin) {
                        hideTabBar(manual: false)
                        return
                    }
                    let safeFrame = ensureNoTopOverlap(axWindow: axWin, currentFrame: frame, force: true)
                    dockOrHideForFrame(safeFrame, axWindow: axWin)
                    if safeFrame.maxY <= maxAllowedContentTop(on: screenFor(rect: safeFrame)) + 8 {
                        showTabBar(force: true)
                    }
                    return
                }
                showTabBar(force: true)
            } else {
                // App may still be launching, unminimizing, or animating into the current Space.
                let targetPID = app.processIdentifier
                let matchedId = matched.id
                Task { @MainActor [weak self] in
                    for delayMs in [150 as UInt64, 300, 500, 700] {
                        try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
                        guard let self, !self.isSwitchingTab, !self.isManuallyHidden else { return }
                        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else { return }
                        let retrySnapshot = self.snapshotOnScreenWindows()
                        let retryFrames = self.onScreenFrames(forPID: targetPID, in: retrySnapshot)
                        if !retryFrames.isEmpty {
                            self.activeProviderId = matchedId
                            if self.isAccessibilityTrusted,
                               let axWin = AccessibilityHelper.matchingWindow(for: targetPID, onScreenFrames: retryFrames),
                               let frame = AccessibilityHelper.getFrame(of: axWin) {
                                if AccessibilityHelper.isFullScreen(axWin) {
                                    self.hideTabBar(manual: false)
                                    return
                                }
                                let safeFrame = self.ensureNoTopOverlap(axWindow: axWin, currentFrame: frame, force: true)
                                self.dockOrHideForFrame(safeFrame, axWindow: axWin)
                                if safeFrame.maxY <= self.maxAllowedContentTop(on: self.screenFor(rect: safeFrame)) + 8 {
                                    self.showTabBar(force: true)
                                }
                                return
                            }
                            self.showTabBar(force: true)
                            return
                        }
                    }
                    if let self, self.config.settings.autoHideWhenUnrelatedAppActive && !self.isPinnedVisible,
                       NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID,
                       !self.hasOnScreenWindow(forPID: targetPID, in: self.snapshotOnScreenWindows()) {
                        self.hideTabBar(manual: false)
                    }
                }
            }
        } else {
            if config.settings.autoHideWhenUnrelatedAppActive && !isPinnedVisible {
                hideTabBar(manual: false)
            }
        }
    }

    // MARK: - On-Demand Low-Wakeup Timers

    /// Starts or stops timers according to visibility & active context so hidden/background periods
    /// trigger near-zero idle wakeups (`IDLEW`).
    private func syncTimersForCurrentState() {
        // 1. Window dock tracker (0.6s): ONLY needed while tab bar is visible.
        if isTabBarVisible {
            if trackingTimer == nil {
                let t = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        self?.syncTabBarWithActiveNativeWindow()
                    }
                }
                t.tolerance = 0.25
                trackingTimer = t
            }
        } else {
            trackingTimer?.invalidate()
            trackingTimer = nil
            trackingIdleTickCount = 0
        }

        // 2. Clock tick & background CLI quota refresh (30s): ONLY needed while tab bar is visible.
        if isTabBarVisible {
            if quotaPollTimer == nil {
                let t = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.isTabBarVisible else { return }
                        self.clockTick = Date()
                        async let codex: Void = self.refreshCodexQuotaIfVisible()
                        async let gemini: Void = self.refreshGeminiQuotaIfVisible()
                        async let claude: Void = self.refreshClaudeQuotaIfVisible()
                        _ = await (codex, gemini, claude)
                    }
                }
                t.tolerance = 4.0
                quotaPollTimer = t
            }
        } else {
            quotaPollTimer?.invalidate()
            quotaPollTimer = nil
        }

        // 3. Claude UI quota scanner (2.0s): ONLY needed when tab bar is visible AND Claude is frontmost.
        let needClaudeScanner = isTabBarVisible && isManagedContextFrontmost
            && activeProviderId.flatMap { usageSurfaces[$0] } == .claudeUsagePage
        if needClaudeScanner {
            if uiQuotaScanTimer == nil {
                let t = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        self?.pollActiveUIQuotaIfVisible()
                    }
                }
                t.tolerance = 0.5
                uiQuotaScanTimer = t
            }
        } else {
            uiQuotaScanTimer?.invalidate()
            uiQuotaScanTimer = nil
        }

        // 4. Accessibility & external JSON config poll: 4s when visible, 12s when hidden.
        let desiredTrustInterval: TimeInterval = isTabBarVisible ? 4.0 : 12.0
        if trustPollTimer == nil || trustPollInterval != desiredTrustInterval {
            trustPollTimer?.invalidate()
            trustPollInterval = desiredTrustInterval
            let t = Timer.scheduledTimer(withTimeInterval: desiredTrustInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.pollTrustAndExternalConfig()
                }
            }
            t.tolerance = isTabBarVisible ? 1.0 : 3.0
            trustPollTimer = t
        }
    }

    private func pollTrustAndExternalConfig() {
        let wasTrusted = isAccessibilityTrusted
        let nowTrusted = AccessibilityHelper.isTrusted(prompt: false)
        if isAccessibilityTrusted != nowTrusted {
            isAccessibilityTrusted = nowTrusted
        }

        if isTabBarVisible {
            let smState = StageManagerDetector.currentState()
            if stageManagerState != smState {
                stageManagerState = smState
            }
        }

        if let diskMod = Self.fileModDate(at: configStore.configURL),
           diskMod != lastLoadedConfigModDate {
            reloadConfig(showHint: false)
        }

        let usageMod = usageStore.modDate()
        if usageMod != lastLoadedUsageModDate, let usage = try? usageStore.load() {
            if usageConfig != usage {
                usageConfig = usage
                clockTick = Date()
            }
            lastLoadedUsageModDate = usageMod
        }

        if !wasTrusted && isAccessibilityTrusted {
            setStatusHint(L10n.t("辅助功能权限已生效", "Accessibility permission granted"))
            alignActiveWindowToWorkspace()
        }
    }

    private func syncTabBarWithActiveNativeWindow() {
        guard !isDraggingTabBar, !isSwitchingTab else { return }

        // If hidden, never override a manual ⌃⌥Space hide in the same context.
        if !isTabBarVisible {
            let frontmost = NSWorkspace.shared.frontmostApplication
            guard Self.shouldAutoRecoverVisibility(
                isTabBarVisible: isTabBarVisible,
                isManuallyHidden: isManuallyHidden,
                frontmostBundleId: frontmost?.bundleIdentifier,
                manuallyHiddenBundleId: manuallyHiddenBundleId
            ),
            let frontmost,
            let matched = matchedNativeProvider(for: frontmost) else {
                return
            }
            let snapshot = snapshotOnScreenWindows()
            let frames = onScreenFrames(forPID: frontmost.processIdentifier, in: snapshot)
            if !frames.isEmpty {
                activeProviderId = matched.id
                if isAccessibilityTrusted,
                   let axWin = AccessibilityHelper.matchingWindow(for: frontmost.processIdentifier, onScreenFrames: frames),
                   let frame = AccessibilityHelper.getFrame(of: axWin) {
                    if AccessibilityHelper.isFullScreen(axWin) {
                        return
                    }
                    let safeFrame = ensureNoTopOverlap(axWindow: axWin, currentFrame: frame, force: true)
                    dockOrHideForFrame(safeFrame, axWindow: axWin)
                    if safeFrame.maxY <= maxAllowedContentTop(on: screenFor(rect: safeFrame)) + 8 {
                        showTabBar(force: true)
                    }
                    return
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

        // Take ONE WindowServer snapshot per tick and reuse it for both visibility & window matching.
        let snapshot = snapshotOnScreenWindows()
        let frontmost = NSWorkspace.shared.frontmostApplication

        if !isPinnedVisible && config.settings.autoHideWhenUnrelatedAppActive && Date() > manualSummonGraceUntil {
            let webOnScreen = isWebWindowOnScreen(in: snapshot)
            let nativeAIOnScreen: Bool = {
                guard let frontmost, matchedNativeProvider(for: frontmost) != nil else { return false }
                return hasOnScreenWindow(forPID: frontmost.processIdentifier, in: snapshot)
            }()
            if !webOnScreen && !nativeAIOnScreen {
                hideTabBar(manual: false)
                return
            }
        }

        // Only poll AX window move/resize when user actually interacted recently.
        guard activeInput, isAccessibilityTrusted else { return }
        guard let active = activeProvider, active.kind == .nativeApp else { return }
        guard let frontmost,
              matchedNativeProvider(for: frontmost)?.id == active.id else { return }
        let frames = onScreenFrames(forPID: frontmost.processIdentifier, in: snapshot)
        guard !frames.isEmpty,
              let axWin = AccessibilityHelper.matchingWindow(for: frontmost.processIdentifier, onScreenFrames: frames),
              let rawFrame = AccessibilityHelper.getFrame(of: axWin) else {
            return
        }

        if AccessibilityHelper.isFullScreen(axWin) {
            hideTabBar(manual: false)
            return
        }

        let frame = ensureNoTopOverlap(axWindow: axWin, currentFrame: rawFrame, force: false)
        let screen = screenFor(rect: frame)
        if !isPinnedVisible && frame.maxY > maxAllowedContentTop(on: screen) + 8 {
            hideTabBar(manual: false)
            return
        }

        // Compare against the ALREADY-CLAMPED target rect so we never spam `setFrame` on unreachable edges.
        guard let panel = tabBarPanel else { return }
        let targetBarRect = desiredTabBarRect(above: frame)
        let deltaX = abs(panel.frame.origin.x - targetBarRect.origin.x)
        let deltaY = abs(panel.frame.origin.y - targetBarRect.origin.y)
        let deltaW = abs(panel.frame.width - targetBarRect.width)

        if deltaX > 3 || deltaW > 3 || deltaY > 3 {
            panel.setFrame(targetBarRect, display: true)
        }
    }

    private func setStatusHint(_ message: String?, autoClear: Bool = true) {
        clearHintTask?.cancel()
        clearHintTask = nil
        statusHint = message
        guard autoClear, message != nil else { return }
        clearHintTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            self?.statusHint = nil
            self?.clearHintTask = nil
        }
    }
}
