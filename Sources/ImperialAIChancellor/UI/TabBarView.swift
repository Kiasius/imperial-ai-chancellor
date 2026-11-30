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

private struct LegacyTranslucentBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        view.alphaValue = 0.62
        view.wantsLayer = true
        view.layer?.cornerRadius = 14
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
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
                    .strokeBorder(
                        remainingPercent == 0 ? color.opacity(0.55) : Color.primary.opacity(0.16),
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
                    .foregroundStyle(remainingPercent == nil ? Color.secondary : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
                    .padding(.horizontal, 2.5)
            }
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 0) {
                Text(label)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.86))

                if let countdown {
                    Text(countdown)
                        .font(.system(size: 9, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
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
        GeminiQuotaReader.supports(provider) || provider.id == "claude" || CodexQuotaReader.supports(provider)
    }

    private var quotaTooltip: String {
        var parts: [String] = []
        if let pct = quota.effectiveRemainingPercent(now: now) {
            let label = quota.primaryLabel.isEmpty ? "" : "\(quota.primaryLabel) "
            var s = "\(label)剩余：\(pct)%"
            if let clock = quota.formattedResetClock(now: now),
               let cd = quota.formattedCountdown(now: now) {
                s += "（\(clock) 恢复，\(cd)）"
            }
            parts.append(s)
        } else if let primary = quota.primarySegmentText(now: now) {
            parts.append(primary)
        }
        if let wpct = quota.effectiveWeeklyRemainingPercent(now: now) {
            var s = "\(quota.longWindowLabel)剩余：\(wpct)%"
            if let clock = quota.formattedWeeklyResetClock(now: now),
               let cd = quota.formattedWeeklyCountdown(now: now) {
                s += "（\(clock) 恢复，\(cd)）"
            }
            parts.append(s)
        } else if let weekly = quota.weeklySegmentText(now: now) {
            parts.append(weekly)
        }
        if parts.isEmpty, !CodexQuotaReader.supports(provider), !GeminiQuotaReader.supports(provider) {
            return "打开 Claude 的 Settings → Usage 页面 1 秒自动同步，或点击手动校准"
        }
        if quota.source == CodexQuotaReader.source, let updatedAt = quota.updatedAt {
            parts.append("Codex 同步时间：\(updatedAt.formatted(date: .abbreviated, time: .shortened))")
        } else if quota.source == GeminiQuotaReader.source, let updatedAt = quota.updatedAt {
            parts.append("Antigravity CLI 同步时间：\(updatedAt.formatted(date: .abbreviated, time: .shortened))")
        }
        if CodexQuotaReader.supports(provider) {
            parts.append("点击可从 Codex 同步额度")
        } else if GeminiQuotaReader.supports(provider) {
            parts.append("点击可从 Antigravity CLI 同步额度")
        } else {
            parts.append("点击可校准")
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
                        .foregroundStyle(isActive ? Color.primary : Color.primary.opacity(0.82))
                        .lineLimit(1)

                    if provider.kind == .web {
                        Image(systemName: "globe")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }

                    Circle()
                        .fill(isRunning ? Color.green : Color.secondary.opacity(0.35))
                        .frame(width: 6, height: 6)

                    if index < 9 {
                        Text("⌘\(index + 1)")
                            .font(.system(size: 9.5, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary.opacity(0.75))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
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
                                label: quota.primaryLabel.isEmpty ? "剩余" : quota.primaryLabel,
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
                            QuotaRingView(label: "用量", remainingPercent: nil, countdown: nil, color: .secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(quotaTooltip)
                .accessibilityLabel(Text("\(provider.name) 用量"))
                .accessibilityValue(Text(quotaSummary ?? "暂无数据"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(
                    isActive
                        ? provider.accentColor.opacity(0.22)
                        : (isHovered ? Color.white.opacity(0.14) : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(
                    isActive ? provider.accentColor.opacity(0.58) : Color.clear,
                    lineWidth: 1
                )
        )
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            Button("切换到 \(provider.name)", action: onSelect)
            Button("设置 / 读取用量与恢复时间…", action: onEditQuota)
            Divider()
            Button("移除此标签页", role: .destructive, action: onRemove)
        }
    }

    @ViewBuilder
    private var providerIcon: some View {
        if provider.kind == .nativeApp, let appURL = provider.resolvedAppURL {
            Image(nsImage: BrandAssets.appIcon(forPath: appURL.path))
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
            .help("按住拖动整个 AI 工作区")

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
                    .foregroundStyle(.secondary)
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
                            Text("重新授权防遮挡")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("点击自动清除旧版本失效签名记录并打开辅助功能设置，勾选一次即可永久防遮挡")
                }

                if orchestrator.effectiveStageManagerSafeMode {
                    Image(systemName: "square.stack.3d.forward.dottedline")
                        .font(.system(size: 12))
                        .foregroundStyle(.blue)
                        .padding(5)
                        .help("已开启 Stage Manager 台前调度安全兼容模式")
                }

                Button {
                    orchestrator.alignActiveWindowToWorkspace()
                } label: {
                    Image(systemName: "rectangle.center.inset.filled")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(5)
                }
                .buttonStyle(.plain)
                .help("重新对齐当前 AI 窗口到统一画布")

                Button {
                    orchestrator.togglePinVisible()
                } label: {
                    Image(systemName: orchestrator.isPinnedVisible ? "pin.fill" : "pin")
                        .font(.system(size: 12))
                        .foregroundStyle(orchestrator.isPinnedVisible ? Color.accentColor : Color.secondary)
                        .padding(5)
                }
                .buttonStyle(.plain)
                .help(orchestrator.isPinnedVisible ? "已常驻显示顶部标签栏（点击取消）" : "常驻显示顶部标签栏")

                Button {
                    orchestrator.presentAddProvider()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.8))
                        .padding(5)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .help("添加新的 AI 应用或网页槽位")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: orchestrator.tabBarHeight)
        .background {
            if #unavailable(macOS 26.0) {
                LegacyTranslucentBackdrop()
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
