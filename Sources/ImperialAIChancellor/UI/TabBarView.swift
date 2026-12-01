import AppKit
import SwiftUI

/// Screen-space mouse drag grip so moving the floating tab bar + docked AI window is 100% jitter-free.
struct PanelDragGrip: NSViewRepresentable {
    let onDragStart: () -> Void
    let onDragChanged: (CGFloat, CGFloat) -> Void
    let onDragEnd: () -> Void

    func makeNSView(context: Context) -> DragGripNSView {
        let view = DragGripNSView()
        view.onDragStart = onDragStart
        view.onDragChanged = onDragChanged
        view.onDragEnd = onDragEnd
        return view
    }

    func updateNSView(_ nsView: DragGripNSView, context: Context) {
        nsView.onDragStart = onDragStart
        nsView.onDragChanged = onDragChanged
        nsView.onDragEnd = onDragEnd
    }

    final class DragGripNSView: NSView {
        var onDragStart: (() -> Void)?
        var onDragChanged: ((CGFloat, CGFloat) -> Void)?
        var onDragEnd: (() -> Void)?

        private var initialMouseLocation: NSPoint = .zero

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            initialMouseLocation = NSEvent.mouseLocation
            NSCursor.closedHand.push()
            onDragStart?()
        }

        override func mouseDragged(with event: NSEvent) {
            let current = NSEvent.mouseLocation
            let dx = current.x - initialMouseLocation.x
            let dy = current.y - initialMouseLocation.y
            onDragChanged?(dx, dy)
        }

        override func mouseUp(with event: NSEvent) {
            NSCursor.pop()
            onDragEnd?()
        }
    }
}

enum TabBarStyleSupport {
    static var usesNativeGlassEffect: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            return true
        }
        #endif
        return false
    }
}

private struct LegacyTranslucentBackdrop: NSViewRepresentable {
    let glassStyle: GlassStyle

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 14
        view.layer?.masksToBounds = true
        applyStyle(to: view)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        applyStyle(to: nsView)
    }

    private func applyStyle(to view: NSVisualEffectView) {
        switch glassStyle {
        case .clear:
            view.material = .underWindowBackground
            view.alphaValue = 0.64
        case .regular:
            view.material = .popover
            view.alphaValue = 0.90
        }
    }
}

private struct QuotaRingView: View {
    let label: String
    let remainingPercent: Int?
    let countdown: String?
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            ZStack {
                Circle()
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.16))

                Circle()
                    .strokeBorder(
                        remainingPercent == 0 ? color.opacity(0.62) : Color.primary.opacity(0.22),
                        lineWidth: 2.25
                    )

                if let remainingPercent, remainingPercent > 0 {
                    Circle()
                        .trim(from: 0, to: CGFloat(remainingPercent) / 100)
                        .stroke(color, style: StrokeStyle(lineWidth: 2.25, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(1.125)
                        .animation(.easeOut(duration: 0.3), value: remainingPercent)
                }

                Text(remainingPercent.map { "\($0)%" } ?? "–")
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(remainingPercent == nil ? Color.primary.opacity(0.65) : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
                    .padding(.horizontal, 2.5)
            }
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 0) {
                Text(label)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.92))

                if let countdown {
                    Text(countdown)
                        .font(.system(size: 9, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.primary.opacity(0.80))
                }
            }
            .lineLimit(1)
            .fixedSize()
        }
    }
}

struct ProviderTabItemView: View {
    let provider: AIProvider
    let index: Int
    let isActive: Bool
    let isRunning: Bool
    let supportsCodex: Bool
    let supportsGemini: Bool
    let supportsClaude: Bool
    let resolvedAppPath: String?
    let quota: ProviderQuota
    let now: Date
    let onSelect: () -> Void
    let onEditQuota: () -> Void
    let onRemove: () -> Void

    @State private var isHovered = false

    private var quotaSummary: String? {
        quota.compactPillText(now: now)
    }

    private var canReadQuota: Bool {
        supportsGemini || supportsClaude || provider.id == "claude" || supportsCodex
    }

    private var quotaTooltip: String {
        var parts: [String] = []
        if let pct = quota.effectiveRemainingPercent(now: now) {
            let label = quota.primaryLabel.isEmpty ? "" : "\(quota.primaryLabel) "
            var s = L10n.t("\(label)剩余：\(pct)%", "\(label)Left: \(pct)%")
            if let clock = quota.formattedResetClock(now: now),
               let cd = quota.formattedCountdown(now: now) {
                s += L10n.t("（\(clock) 恢复，\(cd)）", " (resets \(clock), \(cd))")
            }
            parts.append(s)
        } else if let primary = quota.primarySegmentText(now: now) {
            parts.append(primary)
        }
        if let wpct = quota.effectiveWeeklyRemainingPercent(now: now) {
            var s = L10n.t("\(quota.longWindowLabel)剩余：\(wpct)%", "\(quota.longWindowLabel) Left: \(wpct)%")
            if let clock = quota.formattedWeeklyResetClock(now: now),
               let cd = quota.formattedWeeklyCountdown(now: now) {
                s += L10n.t("（\(clock) 恢复，\(cd)）", " (resets \(clock), \(cd))")
            }
            parts.append(s)
        } else if let weekly = quota.weeklySegmentText(now: now) {
            parts.append(weekly)
        }
        if parts.isEmpty, supportsClaude {
            return L10n.t(
                "安装 Claude Code 并运行 claude auth login 后自动同步；也可打开 Claude 的 Settings → Usage，或点击手动校准",
                "Syncs automatically once Claude Code is installed and signed in (claude auth login); or open Claude Settings → Usage, or click to calibrate"
            )
        }
        if parts.isEmpty, !supportsCodex, !supportsGemini {
            return L10n.t("点击打开额度校准面板", "Click to open quota calibration panel")
        }
        if quota.source == CodexQuotaReader.source, let updatedAt = quota.updatedAt {
            let formatted = updatedAt.formatted(date: .abbreviated, time: .shortened)
            parts.append(L10n.t("Codex 同步时间：\(formatted)", "Synced via Codex: \(formatted)"))
        } else if quota.source == GeminiQuotaReader.source, let updatedAt = quota.updatedAt {
            let formatted = updatedAt.formatted(date: .abbreviated, time: .shortened)
            parts.append(L10n.t("Antigravity CLI 同步时间：\(formatted)", "Synced via Antigravity CLI: \(formatted)"))
        } else if quota.source == ClaudeQuotaReader.source, let updatedAt = quota.updatedAt {
            let formatted = updatedAt.formatted(date: .abbreviated, time: .shortened)
            parts.append(L10n.t("Claude Code 同步时间：\(formatted)", "Synced via Claude Code: \(formatted)"))
        }
        if supportsCodex {
            parts.append(L10n.t("点击打开额度面板，可从 Codex 手动同步", "Click to open quota panel and sync from Codex"))
        } else if supportsGemini {
            parts.append(L10n.t("点击打开额度面板，可从 Antigravity CLI 手动同步", "Click to open quota panel and sync from Antigravity CLI"))
        } else if supportsClaude {
            parts.append(L10n.t("点击打开额度面板，可从 Claude Code 手动同步", "Click to open quota panel and sync from Claude Code"))
        } else {
            parts.append(L10n.t("点击打开额度校准面板", "Click to open quota calibration panel"))
        }
        return parts.joined(separator: "\n")
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onSelect) {
                HStack(spacing: 6) {
                    providerIcon
                        .frame(width: 18, height: 18)

                    Text(provider.name)
                        .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? Color.primary : Color.primary.opacity(0.94))
                        .lineLimit(1)

                    if provider.kind == .web {
                        Image(systemName: "globe")
                            .font(.system(size: 9))
                            .foregroundStyle(Color.primary.opacity(0.70))
                    }

                    Circle()
                        .fill(isRunning ? Color.green : Color.secondary.opacity(0.42))
                        .frame(width: 6, height: 6)

                    if index < 9 {
                        Text("⌘\(index + 1)")
                            .font(.system(size: 9.5, weight: .medium, design: .rounded))
                            .foregroundStyle(Color.primary.opacity(0.76))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if quotaSummary != nil || canReadQuota {
                Button(action: onEditQuota) {
                    HStack(spacing: 8) {
                        let primaryPercent = quota.effectiveRemainingPercent(now: now)
                        let primaryCountdown = quota.formattedCountdown(now: now)
                        let weeklyPercent = quota.effectiveWeeklyRemainingPercent(now: now)
                        let weeklyCountdown = quota.formattedWeeklyCountdown(now: now)

                        if primaryPercent != nil || primaryCountdown != nil {
                            QuotaRingView(
                                label: quota.primaryLabel.isEmpty ? L10n.t("剩余", "Left") : quota.primaryLabel,
                                remainingPercent: primaryPercent,
                                countdown: primaryCountdown,
                                color: quota.statusColor(now: now)
                            )
                        }

                        if weeklyPercent != nil || weeklyCountdown != nil {
                            QuotaRingView(
                                label: quota.longWindowLabel,
                                remainingPercent: weeklyPercent,
                                countdown: weeklyCountdown,
                                color: quota.weeklyStatusColor(now: now)
                            )
                        }

                        if quotaSummary == nil {
                            QuotaRingView(
                                label: L10n.t("用量", "Usage"),
                                remainingPercent: nil,
                                countdown: nil,
                                color: .secondary
                            )
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(quotaTooltip)
                .accessibilityLabel(Text(L10n.t("\(provider.name) 用量", "\(provider.name) Quota")))
                .accessibilityValue(Text(quotaSummary ?? L10n.t("暂无数据", "No data")))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(
                    isActive
                        ? provider.accentColor.opacity(0.24)
                        : Color(nsColor: .windowBackgroundColor).opacity(isHovered ? 0.26 : 0.10)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(
                    isActive ? provider.accentColor.opacity(0.60) : Color.primary.opacity(0.08),
                    lineWidth: isActive ? 1 : 0.6
                )
        )
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            Button(L10n.t("切换到 \(provider.name)", "Switch to \(provider.name)"), action: onSelect)
            Button(L10n.t("设置 / 读取用量与恢复时间…", "View / Calibrate Quota…"), action: onEditQuota)
            Divider()
            Button(L10n.t("移除此标签页", "Remove Tab"), role: .destructive, action: onRemove)
        }
    }

    @ViewBuilder
    private var providerIcon: some View {
        if provider.kind == .nativeApp, let appPath = resolvedAppPath {
            Image(nsImage: BrandAssets.appIcon(forPath: appPath))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 5)
                    .fill(provider.accentColor.opacity(0.22))
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(provider.accentColor)
            }
        }
    }
}

struct TabBarView: View {
    @ObservedObject var orchestrator: WindowOrchestrator

    var body: some View {
        HStack(spacing: 8) {
            // Drag Grip + Imperial Brand Emblem
            ZStack {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)

                    if let brandImg = BrandAssets.tabBarLogo() {
                        Image(nsImage: brandImg)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 22, height: 22)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    } else {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange.opacity(0.85))
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)

                PanelDragGrip(
                    onDragStart: { orchestrator.beginTabBarDrag() },
                    onDragChanged: { dx, dy in orchestrator.updateTabBarDrag(deltaX: dx, deltaY: dy) },
                    onDragEnd: { orchestrator.endTabBarDrag() }
                )
            }
            .frame(width: 48, height: 32)
            .help(L10n.t("按住拖动整个 AI 工作区", "Drag to move the entire AI workspace"))

            Divider()
                .frame(height: 18)

            // Provider Tabs
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(orchestrator.enabledProviders.enumerated()), id: \.element.id) { idx, provider in
                        ProviderTabItemView(
                            provider: provider,
                            index: idx,
                            isActive: orchestrator.activeProviderId == provider.id,
                            isRunning: orchestrator.isProviderRunning(provider),
                            supportsCodex: orchestrator.supportsCodexQuota(for: provider.id),
                            supportsGemini: orchestrator.supportsGeminiQuota(for: provider.id),
                            supportsClaude: orchestrator.supportsClaudeQuota(for: provider.id),
                            resolvedAppPath: orchestrator.cachedAppPath(for: provider.id),
                            quota: orchestrator.quota(for: provider.id),
                            now: orchestrator.clockTick,
                            onSelect: { orchestrator.switchTo(provider: provider) },
                            onEditQuota: { orchestrator.presentQuotaEditor(for: provider) },
                            onRemove: { orchestrator.removeProvider(id: provider.id) }
                        )
                    }
                }
                .padding(.vertical, 2)
            }

            Spacer(minLength: 4)

            // Status hint pill (transient)
            if let hint = orchestrator.statusHint {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.primary.opacity(0.78))
                    .lineLimit(1)
                    .transition(.opacity)
            }

            // Right-side controls
            HStack(spacing: 5) {
                if !orchestrator.isAccessibilityTrusted {
                    Button {
                        AccessibilityHelper.resetStalePermissionAndOpenSettings()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .font(.system(size: 11))
                            Text(L10n.t("重新授权防遮挡", "Grant Accessibility"))
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t(
                        "点击清除旧签名记录并打开辅助功能设置，勾选一次即可启用防遮挡与自动对齐",
                        "Reset stale Accessibility entry and open System Settings so windows align cleanly below the bar"
                    ))
                }

                if orchestrator.effectiveStageManagerSafeMode {
                    Image(systemName: "square.stack.3d.forward.dottedline")
                        .font(.system(size: 12))
                        .foregroundStyle(.blue)
                        .padding(5)
                        .help(L10n.t("已开启 Stage Manager 台前调度安全兼容模式", "Stage Manager Safe Mode active"))
                }

                Button {
                    orchestrator.alignActiveWindowToWorkspace()
                } label: {
                    Image(systemName: "rectangle.center.inset.filled")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.primary.opacity(0.72))
                        .padding(5)
                }
                .buttonStyle(.plain)
                .help(L10n.t("重新对齐当前 AI 窗口到统一画布", "Re-align current AI window to the unified canvas"))

                Button {
                    orchestrator.togglePinVisible()
                } label: {
                    Image(systemName: orchestrator.isPinnedVisible ? "pin.fill" : "pin")
                        .font(.system(size: 12))
                        .foregroundStyle(orchestrator.isPinnedVisible ? Color.accentColor : Color.primary.opacity(0.72))
                        .padding(5)
                }
                .buttonStyle(.plain)
                .help(orchestrator.isPinnedVisible
                    ? L10n.t("已常驻显示顶部标签栏（点击取消）", "Tab bar pinned visible (click to unpin)")
                    : L10n.t("常驻显示顶部标签栏", "Pin tab bar visible"))

                Button {
                    orchestrator.presentAddProvider()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.86))
                        .padding(5)
                        .background(Color.primary.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("添加新的 AI 应用或网页槽位", "Add AI app or web slot"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: orchestrator.tabBarHeight)
        .background {
            if !TabBarStyleSupport.usesNativeGlassEffect {
                LegacyTranslucentBackdrop(glassStyle: orchestrator.config.settings.glassStyle)
                    .overlay {
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(
                                LinearGradient(
                                    colors: [.white.opacity(0.42), .white.opacity(0.10)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.8
                            )
                    }
            }
        }
    }
}
