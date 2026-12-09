import AppKit
import CaptureAirCore
import SwiftUI

struct GeneralSettingsView: View {
    @Bindable var preferences: AppPreferences
    let initialLanguage: AppLanguage

    var body: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: L10n.t("外观、语言与启动", "Appearance, Language & Startup"), icon: "paintbrush") {
                SettingsRow(L10n.t("应用外观", "Appearance")) {
                    Picker(L10n.t("应用外观", "Appearance"), selection: $preferences.appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                }
                Divider()
                SettingsRow(L10n.t("界面语言", "Language")) {
                    Picker(L10n.t("界面语言", "Language"), selection: $preferences.appLanguage) {
                        ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }
                if preferences.appLanguage != initialLanguage {
                    HStack(spacing: 8) {
                        Text(L10n.t("切换语言后重启应用即可完全生效。", "Relaunch to apply the new language everywhere."))
                            .font(AirType.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.t("立即重启生效", "Relaunch Now")) {
                            relaunchApp()
                        }
                        .controlSize(.small)
                    }
                }
                Divider()
                Toggle(L10n.t("登录 macOS 时自动启动拾屏", "Launch Capture Air at login"), isOn: $preferences.launchAtLogin)
                    .font(AirType.rowTitle)
                if let err = preferences.loginItemError {
                    Text(err).font(AirType.caption).foregroundStyle(AirTheme.adaptiveAmber)
                }
                Divider()
                Toggle(L10n.t("截图完成后显示角落快捷拖拽浮窗", "Show corner quick-drag overlay after capture"), isOn: $preferences.quickOverlayEnabled)
                    .font(AirType.rowTitle)
                if preferences.quickOverlayEnabled {
                    SettingsRow(L10n.t("浮窗停留时间", "Overlay Stay Duration")) {
                        Picker(L10n.t("浮窗停留时间", "Overlay Stay Duration"), selection: $preferences.quickOverlayDuration) {
                            ForEach(QuickOverlayDuration.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 280)
                    }
                }
                Divider()
                Toggle(L10n.t("复制图片或保存后关闭编辑器", "Close editor after copying or saving an image"), isOn: $preferences.closeEditorAfterCopyOrSave)
                    .font(AirType.rowTitle)
            }

            AirInspectorSection(title: L10n.t("屏幕取色偏好", "Color Picker"), icon: "eyedropper") {
                SettingsRow(L10n.t("默认复制颜色格式", "Default Copy Format")) {
                    Picker(L10n.t("默认复制颜色格式", "Default Copy Format"), selection: $preferences.colorFormat) {
                        ForEach(ColorCopyFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 210)
                }
            }
        }
    }

    private func relaunchApp() {
        let url = Bundle.main.bundleURL
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }
}
