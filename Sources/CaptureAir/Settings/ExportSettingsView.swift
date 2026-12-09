import AppKit
import CaptureAirCore
import SwiftUI

struct ExportSettingsView: View {
    @Bindable var preferences: AppPreferences
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 14) {
            AirInspectorSection(title: L10n.t("Retina 分辨率缩放", "Retina Scale"), icon: "display") {
                SettingsRow(L10n.t("复制默认缩放", "Default Copy Scale")) {
                    Picker(L10n.t("复制默认缩放", "Default Copy Scale"), selection: $preferences.copyScale) {
                        ForEach(ExportScale.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }
                Divider()
                SettingsRow(L10n.t("保存默认缩放", "Default Save Scale")) {
                    Picker(L10n.t("保存默认缩放", "Default Save Scale"), selection: $preferences.saveScale) {
                        ForEach(ExportScale.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }
                Divider()
                SettingsRow(L10n.t("保存格式", "Save Format")) {
                    Picker(L10n.t("保存格式", "Save Format"), selection: $preferences.saveFormat) {
                        ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }
                Divider()
                Toggle(L10n.t("复制截图时同时快速保存到预设目录", "Also quick-save to folder when copying"), isOn: $preferences.copyAlsoSaves)
                    .font(AirType.rowTitle)
            }

            AirInspectorSection(title: L10n.t("快速保存位置与命名", "Quick Save Folder & Naming"), icon: "folder") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("文件命名模板", "Filename Template")).font(AirType.rowTitle)
                    TextField(L10n.t("命名模板", "Filename template"), text: $preferences.filenameTemplate)
                        .textFieldStyle(.roundedBorder)
                    Text(L10n.t("可用占位符：{date} 日期、{time} 时间、{app} 来源应用名", "Tokens: {date}, {time}, {app} (source app)"))
                        .font(AirType.caption)
                        .foregroundStyle(.secondary)
                }
                Divider()
                SettingsRow(L10n.t("保存目录", "Save Folder")) {
                    HStack(spacing: 8) {
                        Text(preferences.quickSaveDirectoryURL.lastPathComponent)
                            .font(AirType.control)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Button(L10n.t("更改目录…", "Change…")) { chooseSaveFolder() }
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    private func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("选择快速保存文件夹", "Choose Quick Save Folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = preferences.quickSaveDirectoryURL
        if AirTheme.runModalDialog(panel) == .OK, let url = panel.url {
            preferences.quickSaveDirectoryPath = url.path
        }
    }
}
