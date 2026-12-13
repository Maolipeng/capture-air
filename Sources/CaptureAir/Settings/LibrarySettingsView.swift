import AppKit
import CaptureAirCore
import SwiftUI

struct LibrarySettingsView: View {
    @Bindable var preferences: AppPreferences
    let openPermissions: () -> Void
    let onClipboardToggle: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: L10n.t("本地历史与隐私", "Local History & Privacy"), icon: "tray.full") {
                Toggle(L10n.t("记录截图与录屏历史（默认保留 30 天 / 1 GB）", "Keep capture & recording history (30 days / 1 GB)"), isOn: $preferences.historyEnabled)
                    .font(AirType.rowTitle)
                    .settingsSearchTarget(.history)
                Text(L10n.t("启用历史记录时，未交付的编辑会自动保留为本地草稿。", "When history is enabled, unexported edits are kept as local drafts."))
                    .font(AirType.caption)
                    .foregroundStyle(.secondary)
                Divider()
                Toggle(L10n.t("启用剪贴板历史（默认保留 7 天 / 200 条）", "Enable clipboard history (7 days / 200 items)"), isOn: Binding(
                    get: { preferences.clipboardHistoryEnabled },
                    set: { enabled in
                        preferences.clipboardHistoryEnabled = enabled
                        onClipboardToggle()
                    }
                ))
                .font(AirType.rowTitle)
                .settingsSearchTarget(.clipboard)
                Divider()
                Toggle(L10n.t("自动跳过带敏感标记的内容和可识别的密钥", "Skip sensitive items and recognizable credentials"), isOn: Binding(
                    get: { preferences.skipSensitiveClipboard },
                    set: { enabled in
                        preferences.skipSensitiveClipboard = enabled
                        onClipboardToggle()
                    }
                ))
                .font(AirType.rowTitle)
                .settingsSearchTarget(.privacy)
                if !preferences.skipSensitiveClipboard {
                    Text(L10n.t("已关闭敏感过滤：密码管理器或一次性验证码可能会被记录到本地剪贴板历史，请按需使用。", "Sensitive filter is off: passwords or one-time codes may be stored in local clipboard history."))
                        .font(AirType.caption)
                        .foregroundStyle(AirTheme.adaptiveAmber)
                }
            }

            AirInspectorSection(title: L10n.t("系统权限管理", "System Permissions"), icon: "checkmark.shield") {
                SettingsRow(L10n.t("屏幕录制与系统录音", "Screen & System Audio Recording")) {
                    Button(L10n.t("打开系统设置…", "Open Settings…"), action: openPermissions)
                        .controlSize(.small)
                }
                Divider()
                SettingsRow(L10n.t("辅助功能（剪贴板双击直粘光标处）", "Accessibility (paste directly at cursor)")) {
                    Button(L10n.t("打开系统设置…", "Open Settings…")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
            }
            .settingsSearchTarget(.permissions)
        }
    }
}
