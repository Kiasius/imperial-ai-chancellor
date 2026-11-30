import AppKit
import SwiftUI

enum AddProviderValidation {
    static func isValidWebURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    static func uniqueProviderId(for name: String, existingIds: Set<String>) -> String {
        let slug = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let base = slug.isEmpty ? "ai" : slug
        if !existingIds.contains(base) {
            return base
        }
        var suffix = 2
        while existingIds.contains("\(base)-\(suffix)") {
            suffix += 1
        }
        return "\(base)-\(suffix)"
    }
}

struct AddProviderSheetView: View {
    @State private var kind: ProviderKind = .nativeApp
    @State private var name: String = ""
    @State private var bundleId: String = ""
    @State private var appPath: String = ""
    @State private var url: String = "https://"
    @State private var accentHex: String = "#7C5CFF"
    @State private var errorMessage: String?

    let existingIds: Set<String>
    let onAdd: (AIProvider) -> Void
    let onCancel: () -> Void

    private let palette = ["#10A37F", "#D97757", "#4285F4", "#4D6BFE", "#7C5CFF", "#E11D48", "#F59E0B", "#0EA5E9"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t("添加新的 AI 成员", "Add AI Provider"))
                .font(.headline)

            Picker(L10n.t("接入方式", "Type"), selection: $kind) {
                Text(L10n.t("本地原生 Mac App", "Native Mac App")).tag(ProviderKind.nativeApp)
                Text(L10n.t("内置网页槽位 (WebView)", "Web Slot (WebView)")).tag(ProviderKind.web)
            }
            .pickerStyle(.segmented)

            if kind == .nativeApp {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(appPath.isEmpty ? L10n.t("尚未选择 .app 应用", "No .app selected yet") : appPath)
                            .font(.caption)
                            .foregroundStyle(appPath.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !bundleId.isEmpty {
                            Text("Bundle ID: \(bundleId)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button(L10n.t("选择应用…", "Choose App…")) {
                        pickApplication()
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("网址 (URL)", "URL"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("https://chat.deepseek.com", text: $url)
                        .textFieldStyle(.roundedBorder)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("标签页显示名称", "Tab Display Name"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(L10n.t("例如：Grok / Kimi / Cursor", "e.g. Grok / Perplexity / Cursor"), text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("主题标记色", "Accent Color"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(palette, id: \.self) { hex in
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 20, height: 20)
                            .overlay(
                                Circle()
                                    .stroke(Color.primary, lineWidth: accentHex == hex ? 2 : 0)
                                    .padding(-2)
                            )
                            .onTapGesture {
                                accentHex = hex
                            }
                    }
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("添加标签页", "Add Tab")) {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.top, 4)
        }
        .padding(18)
        .frame(width: 390)
    }

    private func pickApplication() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择要接入的 AI 桌面应用", "Choose a macOS AI Application")
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        if panel.runModal() == .OK, let selectedURL = panel.url {
            appPath = selectedURL.path
            if let bundle = Bundle(url: selectedURL) {
                bundleId = bundle.bundleIdentifier ?? ""
                let display = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? selectedURL.deletingPathExtension().lastPathComponent
                if name.isEmpty {
                    name = display
                }
            } else if name.isEmpty {
                name = selectedURL.deletingPathExtension().lastPathComponent
            }
            errorMessage = nil
        }
    }

    private func submit() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = L10n.t("请填写标签页显示名称。", "Please enter a tab display name.")
            return
        }

        let uniqueId = AddProviderValidation.uniqueProviderId(for: trimmedName, existingIds: existingIds)

        switch kind {
        case .nativeApp:
            guard !appPath.isEmpty || !bundleId.isEmpty else {
                errorMessage = L10n.t("请先选择一个本机 .app 应用。", "Please choose a local .app bundle first.")
                return
            }
            onAdd(AIProvider(
                id: uniqueId,
                name: trimmedName,
                kind: .nativeApp,
                bundleId: bundleId.isEmpty ? nil : bundleId,
                alternateBundleIds: nil,
                appPath: appPath.isEmpty ? nil : appPath,
                url: nil,
                accentHex: accentHex,
                enabled: true
            ))
        case .web:
            let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard AddProviderValidation.isValidWebURL(trimmedURL) else {
                errorMessage = L10n.t("请输入包含有效域名的 http/https 网址。", "Please enter a valid http/https URL with a host.")
                return
            }
            onAdd(AIProvider(
                id: uniqueId,
                name: trimmedName,
                kind: .web,
                bundleId: nil,
                alternateBundleIds: nil,
                appPath: nil,
                url: trimmedURL,
                accentHex: accentHex,
                enabled: true
            ))
        }
    }
}

@MainActor
final class AddProviderWindowPresenter {
    private var window: NSWindow?

    func present(existingIds: Set<String>, onAdd: @escaping (AIProvider) -> Void) {
        if let existing = window {
            existing.title = L10n.t("Imperial AI Chancellor — 添加 AI", "Imperial AI Chancellor — Add Provider")
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = L10n.t("Imperial AI Chancellor — 添加 AI", "Imperial AI Chancellor — Add Provider")
        win.isReleasedWhenClosed = false
        win.center()

        let rootView = AddProviderSheetView(
            existingIds: existingIds,
            onAdd: { [weak self] provider in
                onAdd(provider)
                self?.close()
            },
            onCancel: { [weak self] in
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
