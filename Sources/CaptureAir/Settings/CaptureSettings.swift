import AppKit
import CaptureAirCore
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case capture
    case shortcuts
    case export
    case library

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return L10n.t("通用", "General")
        case .capture: return L10n.t("捕捉与录屏", "Capture & Record")
        case .shortcuts: return L10n.t("快捷键", "Shortcuts")
        case .export: return L10n.t("导出与命名", "Export & Naming")
        case .library: return L10n.t("资料库与隐私", "Library & Privacy")
        }
    }

    var subtitle: String {
        switch self {
        case .general: return L10n.t("外观、语言、开机启动、角落拖拽浮窗与取色偏好", "Appearance, language, login startup, quick overlay, and color picker")
        case .capture: return L10n.t("模式切换条布局、多屏截取与录屏默认音轨设置", "Mode bar layout, multi-display capture, and recording defaults")
        case .shortcuts: return L10n.t("自定义全局呼出热键与常用画布编辑快捷键", "Customize global hotkeys and canvas editing shortcuts")
        case .export: return L10n.t("Retina 分辨率缩放、自动保存位置与文件命名模板", "Retina export scale, quick-save folder, and filename template")
        case .library: return L10n.t("本地历史存储策略、剪贴板隐私保护与系统权限", "Local history storage, clipboard privacy, and system permissions")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .capture: return "viewfinder"
        case .shortcuts: return "command"
        case .export: return "square.and.arrow.up.fill"
        case .library: return "lock.shield.fill"
        }
    }

    static var availableCases: [SettingsSection] {
        AppEdition.isLite ? [.general, .capture, .shortcuts, .export] : allCases
    }
}

struct CaptureSettings: View {
    @Bindable var preferences: AppPreferences
    let shortcuts: Shortcuts
    let openPermissions: () -> Void
    let onClipboardToggle: () -> Void

    @State private var selectedSection: SettingsSection = .general
    @State private var initialLanguage: AppLanguage = L10n.currentOverride
    @State private var searchQuery = ""
    @State private var destination: SettingsSearchTarget?
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sectionSelection

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0.1"
        guard let build = info?["CFBundleVersion"] as? String else { return version }
        return "\(version) (\(build))"
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .padding(8)
            detailPane
        }
        .frame(width: 760, height: 570)
        .airWorkspace()
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AirWorkspaceIcon(symbol: "viewfinder", size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(AppEdition.appName)
                        .font(.system(size: 14.5, weight: .bold))
                    Text(L10n.t("v\(appVersion) · 原生离线", "v\(appVersion) · Native Offline"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 6)

            VStack(spacing: 3) {
                ForEach(SettingsSection.availableCases) { section in
                    let active = selectedSection == section
                    Button {
                        withAnimation(reduceMotion ? nil : AirTheme.smoothSpring) {
                            searchQuery = ""
                            destination = nil
                            selectedSection = section
                        }
                    } label: {
                        AirWorkspaceNavigationLabel(title: section.title, symbol: section.symbol,
                                                    active: active, selection: sectionSelection) { EmptyView() }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)

            Spacer()

            let hasScreenPerm = CGPreflightScreenCaptureAccess()
            Button(action: openPermissions) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(hasScreenPerm ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(hasScreenPerm ? L10n.t("屏幕录制已授权", "Screen Access Granted") : L10n.t("未授权 · 点击前往", "Permission Needed"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(hasScreenPerm ? .secondary : AirTheme.adaptiveAmber)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .airWorkspaceWell()
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
        .frame(width: 208)
        .airWorkspaceRail()
    }

    private var detailPane: some View {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = SettingsSearchEntry.matching(query)
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(query.isEmpty ? selectedSection.title : L10n.t("搜索设置", "Search Settings"))
                        .font(AirType.windowTitle)
                        .accessibilityAddTraits(.isHeader)
                    Text(query.isEmpty ? selectedSection.subtitle : L10n.t("选择结果跳到对应设置", "Choose a result to jump to that setting"))
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                searchField(matches: matches)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
            .airGlassBar()
            Divider().opacity(0.55)

            if query.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        settingsContent
                            .padding(18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(selectedSection)
                    .onPreferenceChange(SettingsTargetReadyKey.self) { target in
                        guard let target else { return }
                        DispatchQueue.main.async {
                            guard destination == target else { return }
                            withAnimation(reduceMotion ? nil : AirTheme.gentleEase) {
                                proxy.scrollTo(target, anchor: .center)
                            }
                        }
                    }
                    .task(id: destination) {
                        guard let target = destination else { return }
                        try? await Task.sleep(for: .seconds(1.8))
                        guard !Task.isCancelled, destination == target else { return }
                        destination = nil
                    }
                }
                .environment(\.highlightedSettingsTarget, destination)
            } else {
                searchResults(matches)
            }
        }
    }

    private var settingsContent: some View {
        Group {
            switch selectedSection {
            case .general: GeneralSettingsView(preferences: preferences, initialLanguage: initialLanguage)
            case .capture: CaptureAndRecordingSettingsView(preferences: preferences)
            case .shortcuts: ShortcutSettingsView(shortcuts: shortcuts)
            case .export: ExportSettingsView(preferences: preferences)
            case .library: LibrarySettingsView(preferences: preferences, openPermissions: openPermissions, onClipboardToggle: onClipboardToggle)
            }
        }
    }

    private func searchField(matches: [SettingsSearchEntry]) -> some View {
        HStack(spacing: 6) {
            Button {
                searchFocused = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel(L10n.t("搜索设置", "Search Settings"))
            TextField(L10n.t("搜索设置", "Search Settings"), text: $searchQuery)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit { if let first = matches.first { open(first) } }
                .onKeyPress(.escape) {
                    guard !searchQuery.isEmpty else { return .ignored }
                    searchQuery = ""
                    return .handled
                }
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("清空搜索", "Clear Search"))
            }
        }
        .font(AirType.control)
        .padding(.horizontal, 8)
        .frame(width: 170, height: 28)
        .airWorkspaceWell()
    }

    private func searchResults(_ matches: [SettingsSearchEntry]) -> some View {
        Group {
            if matches.isEmpty {
                ContentUnavailableView.search(text: searchQuery)
            } else {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(matches) { entry in
                            Button {
                                open(entry)
                            } label: {
                                HStack(spacing: 9) {
                                    AirWorkspaceIcon(symbol: entry.section.symbol, size: 26)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.title).font(AirType.rowTitle)
                                        Text(entry.section.title).font(AirType.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(8)
                                .airWorkspaceCard(cornerRadius: 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func open(_ entry: SettingsSearchEntry) {
        selectedSection = entry.section
        destination = entry.id
        searchQuery = ""
        searchFocused = false
    }
}
