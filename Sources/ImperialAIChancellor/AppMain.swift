import AppKit
import SwiftUI

@main
@MainActor
final class ImperialAIChancellorApp: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var orchestrator: WindowOrchestrator?
    private var tabBarPanel: TabBarPanel?
    private var glassEffectContainer: NSView?
    private var hotkeyManager: HotkeyManager?

    static func main() {
        let app = NSApplication.shared
        // Critical for Stage Manager safety: accessory apps never become a competing Stage Manager group.
        app.setActivationPolicy(.accessory)
        let delegate = ImperialAIChancellorApp()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure any older running instance is cleanly terminated when launching a rebuilt bundle.
        if let bid = Bundle.main.bundleIdentifier {
            let currentPID = ProcessInfo.processInfo.processIdentifier
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid)
                where app.processIdentifier != currentPID {
                app.terminate()
            }
        }

        if let appIcon = BrandAssets.brandImage() {
            NSApp.applicationIconImage = appIcon
        }

        let orchestrator = WindowOrchestrator()
        self.orchestrator = orchestrator

        setupHotkeys()
        orchestrator.onCommandHotkeysShouldUpdate = { [weak self] enabled in
            self?.hotkeyManager?.setCommandNumberHotkeysEnabled(enabled)
        }
        orchestrator.onGlassStyleChanged = { [weak self] style in
            self?.applyGlassStyle(style)
        }

        let initialRect = NSRect(x: 180, y: 800, width: 980, height: orchestrator.tabBarHeight)
        let panel = TabBarPanel(contentRect: initialRect)
        let hostingView = NSHostingView(rootView: TabBarView(orchestrator: orchestrator))
        hostingView.autoresizingMask = [.width, .height]

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glassView = NSGlassEffectView(frame: NSRect(origin: .zero, size: initialRect.size))
            glassView.style = (orchestrator.config.settings.glassStyle == .clear) ? .clear : .regular
            glassView.cornerRadius = 14
            glassView.tintColor = nil
            glassView.autoresizingMask = [.width, .height]
            glassView.contentView = hostingView
            panel.contentView = glassView
            self.glassEffectContainer = glassView
        } else {
            panel.contentView = hostingView
        }
        #else
        panel.contentView = hostingView
        #endif
        self.tabBarPanel = panel

        orchestrator.attach(tabBarPanel: panel)
        hotkeyManager?.setCommandNumberHotkeysEnabled(orchestrator.shouldEnableCommandNumberHotkeys)

        setupStatusItem()

        // Prompt once gently if Accessibility permission isn't granted yet so window alignment works right away.
        if !AccessibilityHelper.isTrusted(prompt: false) {
            _ = AccessibilityHelper.isTrusted(prompt: true)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        orchestrator?.shutdown()
        hotkeyManager?.unregisterAll()
    }

    private func applyGlassStyle(_ style: GlassStyle) {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glassView = glassEffectContainer as? NSGlassEffectView {
            glassView.style = (style == .clear) ? .clear : .regular
        }
        #endif
    }

    // MARK: - Menu Bar Status Item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let brandIcon = BrandAssets.menuBarIcon() {
                button.image = brandIcon
            } else {
                button.image = NSImage(systemSymbolName: "crown.fill", accessibilityDescription: "Imperial AI Chancellor")
            }
            button.imagePosition = .imageOnly
            button.toolTip = L10n.t("Imperial AI Chancellor — 多 AI 统一标签中枢", "Imperial AI Chancellor — Unified AI Tab Bar")
        }
        statusItem = item
        rebuildMenu()
    }

    @objc private func rebuildMenu() {
        guard let orchestrator else { return }
        statusItem?.button?.toolTip = L10n.t("Imperial AI Chancellor — 多 AI 统一标签中枢", "Imperial AI Chancellor — Unified AI Tab Bar")
        let menu = NSMenu()
        menu.delegate = self

        let titleItem = NSMenuItem(title: "Imperial AI Chancellor", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        let modeLabel = orchestrator.effectiveStageManagerSafeMode
            ? L10n.t("当前模式：台前调度安全模式 (Stage Manager)", "Mode: Stage Manager Safe Mode")
            : L10n.t("当前模式：经典贴合模式", "Mode: Classic Docking Mode")
        let modeStatus = NSMenuItem(title: modeLabel, action: nil, keyEquivalent: "")
        modeStatus.isEnabled = false
        menu.addItem(modeStatus)
        menu.addItem(.separator())

        let toggleBar = NSMenuItem(
            title: orchestrator.isTabBarVisible
                ? L10n.t("隐藏顶部标签栏 (⌃⌥Space)", "Hide Floating Tab Bar (⌃⌥Space)")
                : L10n.t("显示顶部标签栏 (⌃⌥Space)", "Show Floating Tab Bar (⌃⌥Space)"),
            action: #selector(toggleTabBar),
            keyEquivalent: ""
        )
        toggleBar.target = self
        menu.addItem(toggleBar)

        let alignItem = NSMenuItem(
            title: L10n.t("重新对齐当前 AI 窗口", "Re-align Current AI Window"),
            action: #selector(alignActiveWindow),
            keyEquivalent: ""
        )
        alignItem.target = self
        menu.addItem(alignItem)

        let launchAllItem = NSMenuItem(
            title: L10n.t("后台一键启动全部原生 AI", "Launch All Native AI Apps"),
            action: #selector(launchAllNative),
            keyEquivalent: ""
        )
        launchAllItem.target = self
        menu.addItem(launchAllItem)

        menu.addItem(.separator())

        // Provider quick-switch list
        for (idx, provider) in orchestrator.enabledProviders.enumerated() {
            let shortcutHint = idx < 9 ? " (⌘\(idx + 1))" : ""
            let runningDot = orchestrator.isProviderRunning(provider) ? " ●" : ""
            let quotaText = orchestrator.quota(for: provider.id).compactPillText().map { " [\($0)]" } ?? ""
            let item = NSMenuItem(
                title: "\(provider.name)\(runningDot)\(quotaText)\(shortcutHint)",
                action: #selector(selectProviderFromMenu(_:)),
                keyEquivalent: ""
            )
            item.tag = idx
            item.target = self
            item.state = (orchestrator.activeProviderId == provider.id) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let addItem = NSMenuItem(title: L10n.t("添加新的 AI 成员…", "Add AI Provider…"), action: #selector(openAddProvider), keyEquivalent: "")
        addItem.target = self
        menu.addItem(addItem)

        let rescanItem = NSMenuItem(title: L10n.t("扫描本机已安装的 AI 应用", "Scan Installed AI Apps"), action: #selector(rescanProviders), keyEquivalent: "")
        rescanItem.target = self
        menu.addItem(rescanItem)

        // Layout Mode submenu
        let layoutSubmenu = NSMenu()
        for mode in LayoutMode.allCases {
            let mItem = NSMenuItem(
                title: mode.displayName,
                action: #selector(selectLayoutMode(_:)),
                keyEquivalent: ""
            )
            mItem.representedObject = mode.rawValue
            mItem.target = self
            mItem.state = (orchestrator.config.settings.layoutMode == mode) ? .on : .off
            layoutSubmenu.addItem(mItem)
        }
        let layoutRoot = NSMenuItem(title: L10n.t("Stage Manager 适配策略", "Stage Manager Strategy"), action: nil, keyEquivalent: "")
        layoutRoot.submenu = layoutSubmenu
        menu.addItem(layoutRoot)

        // Glass Style submenu
        let glassSubmenu = NSMenu()
        for style in GlassStyle.allCases {
            let gItem = NSMenuItem(
                title: style.displayName,
                action: #selector(selectGlassStyle(_:)),
                keyEquivalent: ""
            )
            gItem.representedObject = style.rawValue
            gItem.target = self
            gItem.state = (orchestrator.config.settings.glassStyle == style) ? .on : .off
            glassSubmenu.addItem(gItem)
        }
        let glassRoot = NSMenuItem(title: L10n.t("标签栏玻璃材质", "Tab Bar Glass Style"), action: nil, keyEquivalent: "")
        glassRoot.submenu = glassSubmenu
        menu.addItem(glassRoot)

        let autoAlignItem = NSMenuItem(
            title: L10n.t("切换标签时自动对齐窗口尺寸", "Auto-Align Window Size on Tab Switch"),
            action: #selector(toggleAutoAlign),
            keyEquivalent: ""
        )
        autoAlignItem.target = self
        autoAlignItem.state = orchestrator.config.settings.autoAlignWindows ? .on : .off
        menu.addItem(autoAlignItem)

        let autoHideItem = NSMenuItem(
            title: L10n.t("切换到其他软件时自动隐藏标签栏", "Auto-Hide When Switching to Other Apps"),
            action: #selector(toggleAutoHide),
            keyEquivalent: ""
        )
        autoHideItem.target = self
        autoHideItem.state = orchestrator.config.settings.autoHideWhenUnrelatedAppActive ? .on : .off
        menu.addItem(autoHideItem)

        let globalCmdItem = NSMenuItem(
            title: L10n.t("在所有软件中全局启用 ⌘1~9 切换", "Enable Global ⌘1–9 Shortcuts Everywhere"),
            action: #selector(toggleGlobalCommandShortcuts),
            keyEquivalent: ""
        )
        globalCmdItem.target = self
        globalCmdItem.state = orchestrator.config.settings.globalCommandShortcuts ? .on : .off
        menu.addItem(globalCmdItem)

        let loginStatus = LoginItemManager.status
        let loginTitle: String = {
            if loginStatus == .requiresApproval {
                return L10n.t("登录时自动启动（需在系统设置批准…）", "Launch at Login (Approve in Settings…)")
            }
            return L10n.t("登录时自动启动", "Launch at Login")
        }()
        let loginItem = NSMenuItem(
            title: loginTitle,
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        switch loginStatus {
        case .enabled:
            loginItem.state = .on
        case .requiresApproval:
            loginItem.state = .mixed
        default:
            loginItem.state = .off
        }
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let openConfigItem = NSMenuItem(title: L10n.t("在 Finder 中打开 providers.json", "Reveal providers.json in Finder"), action: #selector(openConfig), keyEquivalent: "")
        openConfigItem.target = self
        menu.addItem(openConfigItem)

        let openUsageItem = NSMenuItem(title: L10n.t("在 Finder 中打开 usage.json（用量协议）", "Reveal usage.json in Finder"), action: #selector(openUsageConfig), keyEquivalent: "")
        openUsageItem.target = self
        menu.addItem(openUsageItem)

        let reloadConfigItem = NSMenuItem(title: L10n.t("重新加载配置文件", "Reload Configuration"), action: #selector(reloadConfig), keyEquivalent: "")
        reloadConfigItem.target = self
        menu.addItem(reloadConfigItem)

        if !orchestrator.isAccessibilityTrusted {
            let axItem = NSMenuItem(
                title: L10n.t("⚠️ 清除旧授权并重新授予辅助功能…", "Reset & Grant Accessibility Permission…"),
                action: #selector(openAccessibility),
                keyEquivalent: ""
            )
            axItem.target = self
            menu.addItem(axItem)
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L10n.t("退出 Imperial AI Chancellor", "Quit Imperial AI Chancellor"), action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
    }

    private func setupHotkeys() {
        let manager = HotkeyManager()
        manager.onToggleTabBar = { [weak self] in
            self?.orchestrator?.toggleTabBarVisibility()
        }
        manager.onSelectTabIndex = { [weak self] index in
            self?.orchestrator?.switchToTab(index: index)
        }
        manager.registerDefaults()
        hotkeyManager = manager
    }

    // MARK: - Menu Actions

    @objc private func toggleTabBar() {
        orchestrator?.toggleTabBarVisibility()
    }

    @objc private func alignActiveWindow() {
        orchestrator?.alignActiveWindowToWorkspace()
    }

    @objc private func launchAllNative() {
        orchestrator?.launchAllNativeProviders()
    }

    @objc private func selectProviderFromMenu(_ sender: NSMenuItem) {
        orchestrator?.switchToTab(index: sender.tag)
    }

    @objc private func openAddProvider() {
        orchestrator?.presentAddProvider()
    }

    @objc private func rescanProviders() {
        orchestrator?.rescanInstalledProviders()
    }

    @objc private func selectLayoutMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = LayoutMode(rawValue: raw) else { return }
        orchestrator?.updateLayoutMode(mode)
    }

    @objc private func selectGlassStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let style = GlassStyle(rawValue: raw) else { return }
        orchestrator?.updateGlassStyle(style)
    }

    @objc private func toggleLaunchAtLogin() {
        orchestrator?.toggleLaunchAtLogin()
    }

    @objc private func toggleAutoAlign() {
        orchestrator?.toggleAutoAlign()
    }

    @objc private func toggleAutoHide() {
        orchestrator?.toggleAutoHide()
    }

    @objc private func toggleGlobalCommandShortcuts() {
        orchestrator?.toggleGlobalCommandShortcuts()
    }

    @objc private func openConfig() {
        orchestrator?.openConfigInFinder()
    }

    @objc private func openUsageConfig() {
        orchestrator?.openUsageConfigInFinder()
    }

    @objc private func reloadConfig() {
        orchestrator?.reloadConfig()
    }

    @objc private func openAccessibility() {
        AccessibilityHelper.resetStalePermissionAndOpenSettings()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

extension ImperialAIChancellorApp: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        orchestrator?.refreshEnvironmentState()
        rebuildMenu()
    }
}
