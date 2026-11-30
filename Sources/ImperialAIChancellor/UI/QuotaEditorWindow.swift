import AppKit
import SwiftUI

struct QuotaEditorView: View {
    let provider: AIProvider
    let initialQuota: ProviderQuota
    let onScanLive: () async -> (ProviderQuota?, String)
    let onSave: (Int, Date?) -> Bool
    let onClear: () -> Bool
    let onClose: () -> Void

    @State private var remainingPercent: Double
    @State private var hasResetTime: Bool
    @State private var resetMode: ResetInputMode = .relative
    @State private var hours: Int = 5
    @State private var minutes: Int = 0
    @State private var exactDate: Date = Date().addingTimeInterval(5 * 3600)
    @State private var scanMessage: String?
    @State private var isReading = false

    enum ResetInputMode: String, CaseIterable {
        case relative = "倒计时"
        case clock = "具体时刻"
    }

    init(
        provider: AIProvider,
        initialQuota: ProviderQuota,
        onScanLive: @escaping () async -> (ProviderQuota?, String),
        onSave: @escaping (Int, Date?) -> Bool,
        onClear: @escaping () -> Bool,
        onClose: @escaping () -> Void
    ) {
        self.provider = provider
        self.initialQuota = initialQuota
        self.onScanLive = onScanLive
        self.onSave = onSave
        self.onClear = onClear
        self.onClose = onClose

        let pct = Double(initialQuota.effectiveRemainingPercent() ?? 100)
        _remainingPercent = State(initialValue: pct)

        if let resetAt = initialQuota.resetAt, resetAt > Date() {
            _hasResetTime = State(initialValue: true)
            _resetMode = State(initialValue: .clock)
            _exactDate = State(initialValue: resetAt)
            let secs = Int(resetAt.timeIntervalSinceNow)
            _hours = State(initialValue: max(0, secs / 3600))
            _minutes = State(initialValue: max(0, (secs % 3600) / 60))
        } else {
            _hasResetTime = State(initialValue: false)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Circle()
                    .fill(provider.accentColor)
                    .frame(width: 10, height: 10)
                Text("\(provider.name) 剩余用量与恢复时间")
                    .font(.headline)
                Spacer()
                if let urlStr = initialQuota.usageURL, let url = URL(string: urlStr) {
                    Button("官方用量页") {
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
                        if let detected, let percent = detected.effectiveRemainingPercent() {
                            remainingPercent = Double(percent)
                            hasResetTime = detected.resetAt.map { $0 > Date() } ?? false
                            if let resetAt = detected.resetAt, hasResetTime {
                                resetMode = .clock
                                exactDate = resetAt
                                let seconds = Int(resetAt.timeIntervalSinceNow)
                                hours = max(0, seconds / 3600)
                                minutes = max(0, (seconds % 3600) / 60)
                            }
                        }
                    }
                } label: {
                    let syncTitle: String = {
                        if CodexQuotaReader.supports(provider) { return "从 Codex 同步额度" }
                        if GeminiQuotaReader.supports(provider) { return "从 Antigravity CLI 同步额度" }
                        return "扫描当前 \(provider.name) 界面读取"
                    }()
                    Label(
                        isReading ? "正在读取…" : syncTitle,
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
                    Text("剩余额度")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int(remainingPercent.rounded()))%")
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .foregroundStyle(colorForPercent(Int(remainingPercent.rounded())))
                }
                Slider(value: $remainingPercent, in: 0...100, step: 1)
                HStack(spacing: 6) {
                    ForEach([100, 80, 60, 40, 20, 0], id: \.self) { preset in
                        Button("\(preset)%") {
                            remainingPercent = Double(preset)
                        }
                        .controlSize(.mini)
                    }
                }
            }

            // Reset / Recovery Time
            VStack(alignment: .leading, spacing: 8) {
                Toggle("设置恢复倒计时", isOn: $hasResetTime)
                    .font(.subheadline.weight(.medium))

                if hasResetTime {
                    Picker("输入方式", selection: $resetMode) {
                        ForEach(ResetInputMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if resetMode == .relative {
                        HStack(spacing: 10) {
                            Stepper("\(hours) 小时", value: $hours, in: 0...168)
                            Stepper("\(minutes) 分钟", value: $minutes, in: 0...59)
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
                            "恢复时刻",
                            selection: $exactDate,
                            in: Date()...,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                    }
                }
            }

            HStack {
                Button("清空显示", role: .destructive) {
                    if !onClear() { scanMessage = "无法更新用量配置文件。" }
                }
                .disabled(isReading)
                Spacer()
                Button("取消", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("保存手动值") {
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
        if !onSave(Int(remainingPercent.rounded()), resetAt) {
            scanMessage = "无法更新用量配置文件。"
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
        onSave: @escaping (Int, Date?) -> Bool,
        onClear: @escaping () -> Bool
    ) {
        close()

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 410, height: 390),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "\(provider.name) — 用量与恢复时间"
        win.isReleasedWhenClosed = false
        win.center()

        let rootView = QuotaEditorView(
            provider: provider,
            initialQuota: quota,
            onScanLive: onScanLive,
            onSave: { [weak self] percent, resetAt in
                guard onSave(percent, resetAt) else { return false }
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
