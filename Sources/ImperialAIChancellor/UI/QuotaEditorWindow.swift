import AppKit
import SwiftUI

struct QuotaEditorView: View {
    let provider: AIProvider
    let initialQuota: ProviderQuota
    let onScanLive: () async -> (ProviderQuota?, String)
    let onSave: (ManualQuotaEdit) -> Bool
    let onClear: () -> Bool
    let onClose: () -> Void

    @State private var remainingPercent: Double
    @State private var hasResetTime: Bool
    @State private var resetMode: ResetInputMode = .relative
    @State private var hours: Int = 5
    @State private var minutes: Int = 0
    @State private var exactDate: Date = Date().addingTimeInterval(5 * 3600)
    @State private var hasWeekly: Bool
    @State private var weeklyRemainingPercent: Double
    @State private var hasWeeklyReset: Bool
    @State private var weeklyResetDate: Date
    /// Set only by the user's own changes to each window's controls, never by a sync filling them in,
    /// so Save never turns an untouched live value into a manual one.
    @State private var shortEdited = false
    @State private var weeklyEdited = false
    @State private var scanMessage: String?
    @State private var isReading = false

    enum ResetInputMode: CaseIterable {
        case relative
        case clock

        var displayName: String {
            switch self {
            case .relative: return L10n.t("倒计时", "Countdown")
            case .clock: return L10n.t("具体时刻", "Exact Time")
            }
        }
    }

    init(
        provider: AIProvider,
        initialQuota: ProviderQuota,
        onScanLive: @escaping () async -> (ProviderQuota?, String),
        onSave: @escaping (ManualQuotaEdit) -> Bool,
        onClear: @escaping () -> Bool,
        onClose: @escaping () -> Void
    ) {
        self.provider = provider
        self.initialQuota = initialQuota
        self.onScanLive = onScanLive
        self.onSave = onSave
        self.onClear = onClear
        self.onClose = onClose

        let now = Date()
        let short = Self.shortFields(from: initialQuota, now: now)
        _remainingPercent = State(initialValue: short.percent)
        _hasResetTime = State(initialValue: short.hasReset)
        _resetMode = State(initialValue: short.hasReset ? .clock : .relative)
        _exactDate = State(initialValue: short.resetDate)
        _hours = State(initialValue: short.hours)
        _minutes = State(initialValue: short.minutes)

        let weekly = Self.weeklyFields(from: initialQuota, now: now)
        _hasWeekly = State(initialValue: weekly.hasWeekly)
        _weeklyRemainingPercent = State(initialValue: weekly.percent)
        _hasWeeklyReset = State(initialValue: weekly.hasReset)
        _weeklyResetDate = State(initialValue: weekly.resetDate)
    }

    static func shortFields(from quota: ProviderQuota, now: Date)
        -> (percent: Double, hasReset: Bool, resetDate: Date, hours: Int, minutes: Int) {
        let percent = Double(quota.effectiveRemainingPercent(now: now) ?? 100)
        let reset = quota.resetAt.flatMap { $0 > now ? $0 : nil }
        let resetDate = reset ?? now.addingTimeInterval(5 * 3600)
        let seconds = Int(min(resetDate.timeIntervalSince(now), 168 * 3600 + 59 * 60))
        return (percent, reset != nil, resetDate, seconds / 3600, (seconds % 3600) / 60)
    }

    private static func weeklyFields(from quota: ProviderQuota, now: Date = Date())
        -> (hasWeekly: Bool, percent: Double, hasReset: Bool, resetDate: Date) {
        let hasWeekly = quota.weeklyRemainingPercent != nil || quota.weeklyResetAt != nil
        let value = quota.effectiveWeeklyRemainingPercent(now: now) ?? quota.weeklyRemainingPercent ?? 100
        let percent = Double(max(0, min(100, value)))
        if let reset = quota.weeklyResetAt, reset > now {
            return (hasWeekly, percent, true, reset)
        }
        return (hasWeekly, percent, false, now.addingTimeInterval(7 * 86400))
    }

    /// Wraps a 5-hour control's binding so only user changes mark the short window as edited.
    private func shortBinding<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        Binding(
            get: { binding.wrappedValue },
            set: { newValue in
                binding.wrappedValue = newValue
                shortEdited = true
            }
        )
    }

    /// Wraps a weekly control's binding so only user changes mark the weekly window as edited.
    private func weeklyBinding<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        Binding(
            get: { binding.wrappedValue },
            set: { newValue in
                binding.wrappedValue = newValue
                weeklyEdited = true
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Circle()
                    .fill(provider.accentColor)
                    .frame(width: 10, height: 10)
                Text(L10n.t("\(provider.name) 剩余用量与恢复时间", "\(provider.name) Quota & Reset Time"))
                    .font(.headline)
                Spacer()
                if let urlStr = initialQuota.usageURL, let url = URL(string: urlStr) {
                    Button(L10n.t("官方用量页", "Usage Page")) {
                        NSWorkspace.shared.open(url)
                    }
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Button {
                    isReading = true
                    scanMessage = nil
                    Task { @MainActor in
                        let (detected, msg) = await onScanLive()
                        scanMessage = msg
                        isReading = false
                        if let detected {
                            // The sync already saved these values, so they are not a manual edit.
                            let now = Date()
                            let short = Self.shortFields(from: detected, now: now)
                            remainingPercent = short.percent
                            hasResetTime = short.hasReset
                            resetMode = short.hasReset ? .clock : .relative
                            exactDate = short.resetDate
                            hours = short.hours
                            minutes = short.minutes

                            let weekly = Self.weeklyFields(from: detected, now: now)
                            hasWeekly = weekly.hasWeekly
                            weeklyRemainingPercent = weekly.percent
                            hasWeeklyReset = weekly.hasReset
                            weeklyResetDate = weekly.resetDate
                            weeklyEdited = false
                            shortEdited = false
                        }
                    }
                } label: {
                    let syncTitle: String = {
                        if CodexQuotaReader.supports(provider) {
                            return L10n.t("从 Codex 同步额度", "Sync from Codex")
                        }
                        if GeminiQuotaReader.supports(provider) {
                            return L10n.t("从 Antigravity CLI 同步额度", "Sync from Antigravity CLI")
                        }
                        if ClaudeQuotaReader.supports(provider) {
                            return L10n.t("从 Claude Code 同步额度", "Sync from Claude Code")
                        }
                        return L10n.t("扫描当前 \(provider.name) 界面读取", "Scan Current \(provider.name) Window")
                    }()
                    Label(
                        isReading ? L10n.t("正在读取…", "Reading…") : syncTitle,
                        systemImage: "arrow.clockwise"
                    )
                }
                .disabled(isReading)
                .controlSize(.small)

                Spacer()
            }

            if let scanMessage {
                Text(scanMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            // Remaining Percentage
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.t("剩余额度", "Remaining Quota"))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int(remainingPercent.rounded()))%")
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .foregroundStyle(colorForPercent(Int(remainingPercent.rounded())))
                }
                Slider(value: shortBinding($remainingPercent), in: 0...100, step: 1)
                HStack(spacing: 6) {
                    ForEach([100, 80, 60, 40, 20, 0], id: \.self) { preset in
                        Button("\(preset)%") {
                            remainingPercent = Double(preset)
                            shortEdited = true
                        }
                        .controlSize(.mini)
                    }
                }
            }
            .disabled(isReading)

            // Reset / Recovery Time
            VStack(alignment: .leading, spacing: 8) {
                Toggle(L10n.t("设置恢复倒计时", "Set Reset Timer"), isOn: shortBinding($hasResetTime))
                    .font(.subheadline.weight(.medium))

                if hasResetTime {
                    Picker(L10n.t("输入方式", "Input Mode"), selection: shortBinding($resetMode)) {
                        ForEach(ResetInputMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if resetMode == .relative {
                        HStack(spacing: 10) {
                            Stepper(L10n.t("\(hours) 小时", "\(hours) hr"), value: shortBinding($hours), in: 0...168)
                            Stepper(L10n.t("\(minutes) 分钟", "\(minutes) min"), value: shortBinding($minutes), in: 0...59)
                        }
                        HStack(spacing: 6) {
                            quickDurationButton("1h", h: 1, m: 0)
                            quickDurationButton("2h", h: 2, m: 0)
                            quickDurationButton("4h", h: 4, m: 0)
                            quickDurationButton("5h", h: 5, m: 0)
                            quickDurationButton("24h", h: 24, m: 0)
                        }
                    } else {
                        DatePicker(
                            L10n.t("恢复时刻", "Reset Time"),
                            selection: shortBinding($exactDate),
                            in: Date()...,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                    }
                }
            }
            .disabled(isReading)

            Divider()

            // Weekly Limit
            VStack(alignment: .leading, spacing: 8) {
                Toggle(L10n.t("周限额", "Weekly Limit"), isOn: weeklyBinding($hasWeekly))
                    .font(.subheadline.weight(.medium))

                if hasWeekly {
                    HStack {
                        Text(L10n.t("周剩余额度", "Weekly Remaining"))
                            .font(.subheadline)
                        Spacer()
                        Text("\(Int(weeklyRemainingPercent.rounded()))%")
                            .font(.system(.body, design: .rounded).weight(.bold))
                            .foregroundStyle(colorForPercent(Int(weeklyRemainingPercent.rounded())))
                    }
                    Slider(value: weeklyBinding($weeklyRemainingPercent), in: 0...100, step: 1)

                    Toggle(L10n.t("设置周恢复时刻", "Set Weekly Reset"), isOn: weeklyBinding($hasWeeklyReset))
                    if hasWeeklyReset {
                        DatePicker(
                            L10n.t("周恢复时刻", "Weekly Reset"),
                            selection: weeklyBinding($weeklyResetDate),
                            in: Date()...,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                    }
                }
            }
            .disabled(isReading)

            HStack {
                Button(L10n.t("清空显示", "Clear"), role: .destructive) {
                    if !onClear() {
                        scanMessage = L10n.t("无法更新用量配置文件。", "Failed to update usage configuration file.")
                    }
                }
                .disabled(isReading)
                Spacer()
                Button(L10n.t("取消", "Cancel"), action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("保存手动值", "Save")) {
                    save()
                }
                .disabled(isReading)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.top, 4)
        }
        .padding(18)
        .frame(width: 410)
    }

    private func quickDurationButton(_ title: String, h: Int, m: Int) -> some View {
        Button(title) {
            hours = h
            minutes = m
            shortEdited = true
        }
        .controlSize(.mini)
    }

    private func colorForPercent(_ pct: Int) -> Color {
        if pct > 50 { return .green }
        if pct > 20 { return .orange }
        return .red
    }

    private func save() {
        let resetAt: Date?
        if hasResetTime {
            if resetMode == .relative {
                let totalSeconds = max(60, hours * 3600 + minutes * 60)
                resetAt = Date().addingTimeInterval(TimeInterval(totalSeconds))
            } else {
                resetAt = exactDate
            }
        } else {
            resetAt = nil
        }
        var weekly: ManualQuotaEdit.WeeklyChange?
        if weeklyEdited {
            weekly = hasWeekly
                ? .set(remainingPercent: Int(weeklyRemainingPercent.rounded()), resetAt: hasWeeklyReset ? weeklyResetDate : nil)
                : .clear
        }
        let short = shortEdited
            ? ManualQuotaEdit.ShortChange(remainingPercent: Int(remainingPercent.rounded()), resetAt: resetAt)
            : nil
        let edit = ManualQuotaEdit(short: short, weekly: weekly)
        if !onSave(edit) {
            scanMessage = L10n.t("无法更新用量配置文件。", "Failed to update usage configuration file.")
        }
    }
}

@MainActor
final class QuotaEditorWindowPresenter {
    private var window: NSWindow?

    func present(
        provider: AIProvider,
        quota: ProviderQuota,
        onScanLive: @escaping () async -> (ProviderQuota?, String),
        onSave: @escaping (ManualQuotaEdit) -> Bool,
        onClear: @escaping () -> Bool
    ) {
        close()

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 410, height: 520),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = L10n.t("\(provider.name) — 用量与恢复时间", "\(provider.name) — Quota & Reset Time")
        win.isReleasedWhenClosed = false
        win.center()

        let rootView = QuotaEditorView(
            provider: provider,
            initialQuota: quota,
            onScanLive: onScanLive,
            onSave: { [weak self] edit in
                guard onSave(edit) else { return false }
                self?.close()
                return true
            },
            onClear: { [weak self] in
                guard onClear() else { return false }
                self?.close()
                return true
            },
            onClose: { [weak self] in
                self?.close()
            }
        )
        win.contentView = NSHostingView(rootView: rootView)
        window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
        window = nil
    }
}
