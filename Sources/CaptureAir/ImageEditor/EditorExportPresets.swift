import CaptureAirCore
import SwiftUI

struct EditorExportPreset: Codable, Identifiable {
    let id: String
    let name: String
    let format: ExportFormat
    let scale: ExportScale
    let quality: Double
    let filenameTemplate: String

    static var builtIn: [Self] {
        [
            .init(id: "issue", name: L10n.t("缺陷反馈", "Issue Report"), format: .png, scale: .standard1x, quality: 0.88,
                  filenameTemplate: L10n.t("问题反馈 {date} {time} {app}", "Issue {date} {time} {app}")),
            .init(id: "archive", name: L10n.t("原图归档", "Full-Resolution Archive"), format: .png, scale: .original2x, quality: 0.88,
                  filenameTemplate: L10n.t("归档 {date} {time} {app}", "Archive {date} {time} {app}")),
            .init(id: "share", name: L10n.t("聊天分享", "Chat Share"), format: .jpeg, scale: .standard1x, quality: 0.76,
                  filenameTemplate: L10n.t("分享 {date} {time} {app}", "Share {date} {time} {app}"))
        ]
    }

    @MainActor
    func matches(_ model: ImageEditorModel) -> Bool {
        model.exportFormat == format && model.exportScale == scale && model.currentFilenameTemplate == filenameTemplate
            && (format != .jpeg || model.jpegQuality == quality)
    }
}

struct EditorExportPresetsView: View {
    let model: ImageEditorModel
    let preferences: AppPreferences

    @State private var showNewPreset = false
    @State private var name = ""
    @State private var template = ""
    @State private var presetToRemove: EditorExportPreset?
    @State private var confirmRemove = false

    var body: some View {
        let presets = EditorExportPreset.builtIn + preferences.editorExportPresets
        let chosen = presets.first { $0.id == model.activeExportPresetID && $0.matches(model) }

        Menu {
            ForEach(presets) { preset in
                Button {
                    model.applyExportPreset(preset)
                } label: {
                    if chosen?.id == preset.id {
                        Label(preset.name, systemImage: "checkmark")
                    } else {
                        Text(preset.name)
                    }
                }
            }
            Divider()
            Button(L10n.t("恢复默认导出", "Restore Export Defaults")) { model.applyExportPreset(nil) }
            Button(L10n.t("保存当前设置为预设…", "Save Current Settings as Preset…")) {
                name = ""
                template = model.currentFilenameTemplate
                showNewPreset = true
            }
            if !preferences.editorExportPresets.isEmpty {
                Menu(L10n.t("删除自定义预设", "Delete Custom Preset")) {
                    ForEach(preferences.editorExportPresets) { preset in
                        Button(preset.name, role: .destructive) {
                            presetToRemove = preset
                            confirmRemove = true
                        }
                    }
                }
            }
        } label: {
            Label(chosen?.name ?? L10n.t("导出预设", "Export Presets"), systemImage: "slider.horizontal.3")
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .controlSize(.small)
        .help(L10n.t("套用一组导出设置", "Apply a set of export settings"))
        .sheet(isPresented: $showNewPreset) { newPresetSheet }
        .alert(L10n.t("删除导出预设？", "Delete Export Preset?"),
               isPresented: $confirmRemove, presenting: presetToRemove) { preset in
            Button(L10n.t("取消", "Cancel"), role: .cancel) {}
            Button(L10n.t("删除", "Delete"), role: .destructive) {
                preferences.editorExportPresets.removeAll { $0.id == preset.id }
            }
        } message: { preset in
            Text(preset.name)
        }
    }

    private var newPresetSheet: some View {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let conflict = (EditorExportPreset.builtIn + preferences.editorExportPresets)
            .contains { $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame }
        return VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("保存导出预设", "Save Export Preset")).font(AirType.windowTitle)
            let settings = "\(model.exportFormat.title) · \(model.exportScale.title)"
            Text(model.exportFormat == .jpeg ? "\(settings) · \(Int(model.jpegQuality * 100))%" : settings)
                .font(AirType.captionMedium)
                .foregroundStyle(.secondary)
            TextField(L10n.t("预设名称", "Preset Name"), text: $name)
            TextField(L10n.t("文件命名模板", "Filename Template"), text: $template)
            Text(conflict
                 ? L10n.t("已有同名预设", "A preset with this name already exists")
                 : L10n.t("模板可使用 {date}、{time} 和 {app}", "Templates support {date}, {time}, and {app}"))
                .font(AirType.caption)
                .foregroundStyle(conflict ? AirTheme.adaptiveAmber : .secondary)
            HStack {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { showNewPreset = false }.keyboardShortcut(.cancelAction)
                Button(L10n.t("保存", "Save")) {
                    let preset = EditorExportPreset(id: UUID().uuidString, name: cleanName, format: model.exportFormat,
                                                   scale: model.exportScale, quality: model.jpegQuality, filenameTemplate: cleanTemplate)
                    preferences.editorExportPresets.append(preset)
                    model.applyExportPreset(preset)
                    showNewPreset = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(cleanName.isEmpty || cleanTemplate.isEmpty || conflict)
            }
        }
        .padding(18)
        .frame(width: 392)
        .airWorkspace()
    }
}
