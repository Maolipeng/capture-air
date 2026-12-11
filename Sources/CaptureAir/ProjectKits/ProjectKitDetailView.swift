import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers

struct ProjectKitDetailView: View {
    let vm: LibraryViewModel
    @Bindable var state: ProjectKitWorkbenchState
    let selectedKit: ProjectKit?
    @Environment(\.colorScheme) private var scheme
    @State private var isFileDropTargeted = false

    @ViewBuilder
    var body: some View {
        if let kit = selectedKit {
            VStack(spacing: 0) {
                kitHeader(kit)
                Divider()
                ProjectKitItemsView(vm: vm, kit: kit)
            }
            .onDrop(of: [.fileURL], isTargeted: $isFileDropTargeted) { providers in
                state.importDroppedFiles(providers, into: kit.id, using: vm)
            }
            .overlay {
                if isFileDropTargeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(AirTheme.glacialBlue, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .background(AirTheme.glacialBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
        } else {
            VStack(spacing: 14) {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(AirTheme.glacialBlue.opacity(0.65))
                Text(L10n.t("开启一个项目物料集，自动整理全部截图与录屏", "Start a Project Kit to auto-organize captures"))
                    .font(AirType.windowTitle)
                Text(L10n.t("连续截图、标注美化成品、滚动长截图、MP4 录屏与 GIF 将自动归集、顺序编号，并支持一键导出整洁文件夹、ZIP 或图文 Markdown 清单。", "Screenshots, annotated exports, scrolling captures, MP4 recordings, and GIFs are collected and numbered in order — ready to export as a folder, ZIP, or Markdown manifest."))
                    .font(AirType.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                AirPrimaryCTA(title: L10n.t("新建并开始采集", "New Project Kit"), icon: "plus.circle.fill", height: 34) {
                    state.beginCreatingKit()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        }
    }

    private func kitHeader(_ kit: ProjectKit) -> some View {
        let isCollecting = vm.isProjectKitActive(kit.id)
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                TextField(L10n.t("项目名称", "Project Name"), text: $state.renameDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(AirTheme.trayFill(scheme), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .onSubmit {
                        vm.renameProjectKit(kit.id, to: state.renameDraft)
                    }

                Button {
                    vm.setActiveProjectKit(isCollecting ? nil : kit.id)
                } label: {
                    HStack(spacing: 6) {
                        AirLiveDot(color: isCollecting ? .green : .secondary, size: 7, pulsing: isCollecting)
                        Text(isCollecting ? L10n.t("采集中 · 点击暂停", "Collecting · Pause") : L10n.t("开始自动采集", "Auto-Collect"))
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(isCollecting ? .green : AirTheme.floatingAdaptiveInk(scheme))
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .background(
                        isCollecting ? Color.green.opacity(scheme == .dark ? 0.22 : 0.14) : AirTheme.trayFill(scheme),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(isCollecting ? Color.green.opacity(0.45) : Color.primary.opacity(0.14), lineWidth: 1)
                    )
                }
                .buttonStyle(AirPressButtonStyle())
                .disabled(kit.isArchived)
            }

            // Smart naming configuration & live preview
            HStack(spacing: 10) {
                Text(L10n.t("命名规则", "Naming"))
                    .font(AirType.captionMedium)
                    .foregroundStyle(.secondary)
                Picker(L10n.t("命名规则", "Naming"), selection: Binding(
                    get: { kit.namingPreset },
                    set: { next in
                        vm.updateProjectKitNaming(kit.id, preset: next, customTemplate: state.customTemplateDraft)
                    }
                )) {
                    ForEach(ProjectKitNamingPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .labelsHidden()
                .frame(width: 174)

                if kit.namingPreset == .custom {
                    TextField("{index}_{project}_{label}", text: $state.customTemplateDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(width: 200)
                        .onSubmit {
                            vm.updateProjectKitNaming(kit.id, preset: .custom, customTemplate: state.customTemplateDraft)
                        }
                }

                Spacer()

                let sampleName = state.sampleFilenamePreview(for: kit, in: vm)
                Text(L10n.t("预览：\(sampleName)", "Preview: \(sampleName)"))
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(AirTheme.glacialBlue)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(AirTheme.glacialBlue.opacity(scheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            // Export & import toolbar
            HStack(spacing: 8) {
                Picker(L10n.t("目录结构", "Folder Layout"), selection: $state.exportLayout) {
                    ForEach(ProjectKitExportLayout.allCases) { layout in
                        Text(layout.title).tag(layout)
                    }
                }
                .labelsHidden()
                .frame(width: 166)

                Toggle(L10n.t("附带 Markdown 清单", "Include Markdown"), isOn: $state.includeMarkdown)
                    .toggleStyle(.checkbox)
                    .font(AirType.caption)

                Spacer()

                Button {
                    vm.importFilesIntoProjectKit(kit.id)
                } label: {
                    Label(L10n.t("导入文件", "Import"), systemImage: "plus.rectangle.on.folder")
                }
                .controlSize(.small)

                let imageIDs = vm.selectedKitItems.filter { $0.asset.kind != .recording && $0.isImageOrGIF }.prefix(4).map(\.asset.id)
                if imageIDs.count >= 2 {
                    Button {
                        vm.selectedAssetIDs = Set(imageIDs)
                        vm.showCollageSheet = true
                    } label: {
                        Label(L10n.t("拼图", "Collage"), systemImage: "rectangle.split.2x2")
                    }
                    .controlSize(.small)
                    .help(L10n.t("用当前物料集前 \(imageIDs.count) 张图一键生成对比拼图", "Create a collage from the first \(imageIDs.count) images in this kit"))
                }

                Button {
                    vm.archiveProjectKitAsEvidence(kit)
                } label: {
                    Label(L10n.t("整包存证", "Archive Evidence"), systemImage: "checkmark.shield")
                }
                .controlSize(.small)
                .help(L10n.t("将当前物料集全部文件汇总为一份存证清单，便于单次时间戳统一认证", "Archive all files in this kit into one evidence manifest for a single timestamp"))
                .disabled(vm.selectedKitItems.isEmpty)

                Button {
                    vm.exportProjectKitFolder(kit, layout: state.exportLayout, includeMarkdown: state.includeMarkdown)
                } label: {
                    Label(L10n.t("导出文件夹", "Folder"), systemImage: "folder")
                }
                .controlSize(.small)
                .help(L10n.t("导出项目物料文件夹", "Export Project Kit to Folder"))
                .disabled(vm.selectedKitItems.isEmpty)

                AirPrimaryCTA(title: L10n.t("打包 ZIP", "ZIP"), icon: "archivebox.fill", height: 28, compact: true) {
                    vm.exportProjectKitZip(kit, layout: state.exportLayout, includeMarkdown: state.includeMarkdown)
                }
                .help(L10n.t("打包导出项目物料 ZIP", "Export Project Kit as ZIP"))
                .disabled(vm.selectedKitItems.isEmpty)
                .opacity(vm.selectedKitItems.isEmpty ? 0.45 : 1)
            }
        }
        .padding(14)
        .background(Color.primary.opacity(scheme == .dark ? 0.03 : 0.02))
    }
}
