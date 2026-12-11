import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Feedback Bundle Sheet

struct FeedbackBundleSheet: View {
    @Bindable var model: ImageEditorModel
    @State private var draft: FeedbackDraft
    @State private var feedbackNotice: String?

    init(model: ImageEditorModel) {
        self.model = model
        _draft = State(initialValue: FeedbackDraft(
            appName: model.document.sourceAppName,
            appVersion: model.document.sourceAppVersion
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("导出问题反馈包", "Export Issue Bundle")).font(.title3.weight(.semibold))
            TextField(L10n.t("问题标题（可选）", "Issue Title (optional)"), text: $draft.title)

            Group {
                Text(L10n.t("现象", "Symptom")).font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $draft.symptom).frame(height: 58)
                    .scrollContentBackground(.hidden)
                    .airWorkspaceWell()
                Text(L10n.t("复现步骤", "Steps to Reproduce")).font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $draft.reproSteps).frame(height: 68)
                    .scrollContentBackground(.hidden)
                    .airWorkspaceWell()
                Text(L10n.t("预期结果", "Expected Result")).font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $draft.expectedResult).frame(height: 48)
                    .scrollContentBackground(.hidden)
                    .airWorkspaceWell()
            }

            AirInspectorSection(title: L10n.t("附带环境信息（默认精简，仅写入已勾选字段）", "Environment Metadata (only checked fields included)"), icon: "info.circle") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(
                        L10n.t(
                            "来源应用名\(draft.appName.map { "（\($0)）" } ?? "（无）")",
                            "Source App\(draft.appName.map { " (\($0))" } ?? " (None)")"
                        ),
                        isOn: $draft.includeAppName
                    )
                        .disabled(draft.appName == nil)
                    Toggle(
                        L10n.t(
                            "应用版本\(draft.appVersion.map { "（\($0)）" } ?? "（无）")",
                            "App Version\(draft.appVersion.map { " (\($0))" } ?? " (None)")"
                        ),
                        isOn: $draft.includeAppVersion
                    )
                        .disabled(draft.appVersion == nil)
                    Toggle(L10n.t("macOS 系统版本", "macOS Version"), isOn: $draft.includeOSVersion)
                    Toggle(L10n.t("记录时间戳", "Timestamp"), isOn: $draft.includeTimestamp)
                }
            }

            if let feedbackNotice {
                Text(feedbackNotice).font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Button(L10n.t("复制 Markdown 文本", "Copy Markdown")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(draft.renderMarkdown(), forType: .string)
                    feedbackNotice = L10n.t("已复制 Markdown 报告。", "Copied Markdown report.")
                }
                Spacer()
                Button(L10n.t("取消", "Cancel")) { model.showFeedbackSheet = false }
                Button(L10n.t("导出 ZIP…", "Export ZIP…")) { exportZip() }
                Button(L10n.t("导出文件夹…", "Export Folder…")) { exportFolder() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 520)
        .airWorkspace()
    }

    private func exportFolder() {
        guard let img = try? model.document.renderComposite(scale: model.exportScale),
              let png = try? ImageDocument.pngData(img) else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("导出反馈包文件夹", "Export Issue Bundle Folder")
        panel.nameFieldStringValue = ImageDocument.formatFilename(template: L10n.t("反馈包-{date}-{time}", "IssueBundle-{date}-{time}"))
        panel.canCreateDirectories = true
        AirTheme.presentDialog(panel) { res in
            guard res == .OK, let url = panel.url else { return }
            do {
                _ = try FeedbackBundleExporter.exportFolder(draft: draft, pngData: png, to: url)
                model.statusMessage = L10n.t("已导出反馈包：\(url.lastPathComponent)", "Exported bundle: \(url.lastPathComponent)")
                model.showFeedbackSheet = false
            } catch {
                feedbackNotice = L10n.t("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)")
            }
        }
    }

    private func exportZip() {
        guard let img = try? model.document.renderComposite(scale: model.exportScale),
              let png = try? ImageDocument.pngData(img) else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("导出反馈包 ZIP", "Export Issue Bundle ZIP")
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = ImageDocument.formatFilename(template: L10n.t("反馈包-{date}-{time}", "IssueBundle-{date}-{time}")) + ".zip"
        AirTheme.presentDialog(panel) { res in
            guard res == .OK, let url = panel.url else { return }
            do {
                _ = try FeedbackBundleExporter.exportZip(draft: draft, pngData: png, to: url)
                model.statusMessage = L10n.t("已导出 ZIP 反馈包：\(url.lastPathComponent)", "Exported ZIP bundle: \(url.lastPathComponent)")
                model.showFeedbackSheet = false
            } catch {
                feedbackNotice = L10n.t("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)")
            }
        }
    }
}
