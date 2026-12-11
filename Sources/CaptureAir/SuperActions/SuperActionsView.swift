import AppKit
import CaptureAirCore
import SwiftUI
import UniformTypeIdentifiers

struct SuperActionsView: View {
    @Bindable var vm: SuperActionsViewModel
    @State private var draggedStepIndex: Int? = nil
    @State private var dropTargetStepIndex: Int? = nil
    @State private var isImageDropTargeted = false

    var body: some View {
        HSplitView {
            sidebar
                .airWorkspaceRail()
                .padding(8)
                .frame(minWidth: 230, idealWidth: 260, maxWidth: 320)

            detailPane
                .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
        }
        .airWorkspace()
        .onAppear {
            if vm.availableShortcuts.isEmpty {
                vm.refreshShortcuts()
            }
        }
        .onChange(of: vm.selectedWorkflowID) { _, _ in
            vm.expandedStepIndex = nil
            vm.stepResults = []
        }
        .onDrop(of: [.fileURL], isTargeted: $isImageDropTargeted) { providers in
            handleImageDrop(providers)
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(vm.workflows, selection: $vm.selectedWorkflowID) { wf in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(wf.name.isEmpty ? L10n.t("未命名动作", "Untitled Action") : wf.name)
                            .font(AirType.rowTitle)
                            .lineLimit(1)
                        Text(L10n.t("\(wf.steps.count) 步 · v\(wf.version)", "\(wf.steps.count) \(wf.steps.count == 1 ? "step" : "steps") · v\(wf.version)"))
                            .font(AirType.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !wf.isValid {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(AirTheme.adaptiveAmber)
                            .help(wf.validationErrors().joined(separator: "\n"))
                    }
                }
                .padding(.vertical, 2)
                .tag(wf.id)
                .contextMenu {
                    Button(L10n.t("复制副本", "Duplicate")) {
                        vm.selectedWorkflowID = wf.id
                        vm.duplicateSelectedWorkflow()
                    }
                    Divider()
                    Button(L10n.t("删除", "Delete"), role: .destructive) {
                        vm.selectedWorkflowID = wf.id
                        vm.deleteSelectedWorkflow()
                    }
                    .disabled(vm.workflows.count <= 1)
                }
            }
            .scrollContentBackground(.hidden)
            Divider()
            HStack(spacing: 6) {
                Button(L10n.t("新建", "New")) { vm.createNewWorkflow() }
                    .controlSize(.small)
                Button(L10n.t("复制", "Copy")) { vm.duplicateSelectedWorkflow() }
                    .controlSize(.small)
                    .disabled(vm.selectedWorkflow == nil)
                Button(L10n.t("删除", "Delete")) { vm.deleteSelectedWorkflow() }
                    .controlSize(.small)
                    .disabled(vm.workflows.count <= 1)
                Spacer()
                Button(L10n.t("恢复默认", "Reset")) { vm.resetDefaults() }
                    .controlSize(.small)
            }
            .padding(8)
        }
    }

    private var detailPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let wf = vm.selectedWorkflow {
                headerBar(workflow: wf)

                let stepErrors = wf.stepValidationErrors()
                let ioFlow = wf.stepIOFlow()
                if wf.steps.isEmpty {
                    emptyStepsState
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(wf.steps.enumerated()), id: \.offset) { idx, step in
                                let flow = idx < ioFlow.count ? ioFlow[idx] : (.image, .image)
                                let isExpanded = vm.expandedStepIndex == idx && step.isConfigurable
                                let errorText = stepErrors[idx]

                                SuperActionStepCard(
                                    index: idx,
                                    totalCount: wf.steps.count,
                                    step: step,
                                    inputType: flow.input,
                                    outputType: flow.output,
                                    errorMessage: errorText,
                                    resultStatus: idx < vm.stepResults.count ? vm.stepResults[idx].status : nil,
                                    isExpanded: isExpanded,
                                    isDropTarget: dropTargetStepIndex == idx && draggedStepIndex != idx,
                                    availableShortcuts: vm.availableShortcuts,
                                    isLoadingShortcuts: vm.isLoadingShortcuts,
                                    onRefreshShortcuts: { vm.refreshShortcuts() },
                                    onToggleExpand: {
                                        guard step.isConfigurable else { return }
                                        withAnimation(AirTheme.gentleEase) {
                                            vm.expandedStepIndex = (vm.expandedStepIndex == idx) ? nil : idx
                                        }
                                    },
                                    onMoveUp: { vm.moveStep(from: idx, to: idx - 1) },
                                    onMoveDown: { vm.moveStep(from: idx, to: idx + 1) },
                                    onRemove: { vm.removeStep(at: idx) },
                                    onUpdateStep: { updated in vm.updateStep(at: idx, to: updated) }
                                )
                                .onDrag {
                                    draggedStepIndex = idx
                                    return NSItemProvider(object: String(idx) as NSString)
                                }
                                .onDrop(
                                    of: [.text],
                                    delegate: StepReorderDropDelegate(
                                        targetIndex: idx,
                                        draggedIndex: $draggedStepIndex,
                                        dropTargetIndex: $dropTargetStepIndex
                                    ) { from, to in
                                        withAnimation(AirTheme.quickSpring) {
                                            vm.moveStep(from: from, to: to)
                                        }
                                    }
                                )

                                if idx + 1 < wf.steps.count {
                                    Image(systemName: "arrow.down")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(stepErrors[idx + 1] != nil ? AirTheme.adaptiveAmber : .secondary.opacity(0.65))
                                        .padding(.vertical, 4)
                                }
                            }
                        }
                        .padding(2)
                    }
                }

                Divider()
                footerBar(workflow: wf)
            } else {
                ContentUnavailableView(L10n.t("请选择一个超级动作", "Select a Super Action"), systemImage: "wand.and.stars")
            }
        }
        .padding(14)
        .overlay {
            if isImageDropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(AirTheme.glacialBlue, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .background(AirTheme.glacialBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        Label(L10n.t("松手载入待处理图片（支持 PNG / JPG / PSD）", "Drop to load image (PNG / JPG / PSD)"), systemImage: "photo.badge.plus")
                            .font(.headline)
                            .foregroundStyle(AirTheme.glacialBlue)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .airGlassSurface(in: Capsule(), variant: .regular, interactive: false, includeBehindWindowBacking: false, shadowRadius: 6, shadowY: 2)
                    )
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    private func headerBar(workflow wf: SuperActionWorkflow) -> some View {
        HStack(spacing: 10) {
            TextField(
                L10n.t("输入超级动作名称", "Super Action Name"),
                text: Binding(
                    get: { wf.name },
                    set: { vm.renameSelectedWorkflow($0) }
                )
            )
            .textFieldStyle(.plain)
            .font(.title3.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
            .help(L10n.t("点击修改超级动作名称", "Click to rename Super Action"))

            Menu {
                Section(L10n.t("图像加工（可自定义参数）", "Image Effects (Configurable)")) {
                    Button(L10n.t("美化背景…", "Beautify Background…")) {
                        vm.appendStep(.beautify(BeautifyStyle(enabled: true, padding: 48, cornerRadius: 14, shadowRadius: 24, background: .ocean)))
                    }
                    Button(L10n.t("添加文字水印…", "Add Text Watermark…")) {
                        vm.appendStep(.watermark(WatermarkStyle(enabled: true, text: L10n.t("拾屏 Capture Air", "Capture Air"), opacity: 0.36, tiled: false, colorMode: .auto)))
                    }
                    Button(L10n.t("复古胶片质感…", "Retro Film Look…")) {
                        vm.appendStep(.retro(RetroStyle(enabled: true, intensity: 0.55)))
                    }
                }
                Section(L10n.t("本机 OCR 识别", "On-Device OCR")) {
                    Button(L10n.t("本机 OCR（标准阅读）", "OCR (Standard)")) { vm.appendStep(.ocr(.standard)) }
                    Button(L10n.t("本机 OCR（代码缩进）", "OCR (Code Indent)")) { vm.appendStep(.ocr(.codeIndent)) }
                    Button(L10n.t("本机 OCR（Markdown 表格）", "OCR (Markdown Table)")) { vm.appendStep(.ocr(.tableMarkdown)) }
                    Button(L10n.t("本机 OCR（TSV 表格）", "OCR (TSV Table)")) { vm.appendStep(.ocr(.tableTSV)) }
                }
                Section(L10n.t("输出与交付", "Output & Delivery")) {
                    Button(L10n.t("复制图片", "Copy Image")) { vm.appendStep(.copyImage) }
                    Button(L10n.t("复制文本", "Copy Text")) { vm.appendStep(.copyText) }
                    Button(L10n.t("快速保存图片", "Quick Save Image")) { vm.appendStep(.saveImage) }
                    Button(L10n.t("置顶贴图", "Pin to Screen")) { vm.appendStep(.pinImage) }
                    Button(L10n.t("收纳到晾衣架", "Save to Stash")) { vm.appendStep(.stashImage) }
                }
                Section(L10n.t("AI 协作", "AI Assistant")) {
                    Button(L10n.t("发给 AI 预览…", "Send to AI Preview…")) {
                        vm.appendStep(.openInAI(presetTitle: L10n.t("解释图片", "Explain Screenshot")))
                    }
                }
                Section(L10n.t("macOS 自动化（快捷指令 / 脚本）", "macOS Automation (Shortcuts / Scripts)")) {
                    Button(L10n.t("运行 macOS 快捷指令…", "Run macOS Shortcut…")) {
                        vm.refreshShortcuts()
                        vm.appendStep(.runShortcut(name: vm.availableShortcuts.first ?? "", outputMode: .passthrough, timeoutSeconds: 30))
                    }
                    Button(L10n.t("运行 Shell 脚本…", "Run Shell Script…")) {
                        vm.appendStep(.runShellScript(
                            shell: .zsh,
                            script: "# $CAPTURE_AIR_IMAGE_PATH / $CAPTURE_AIR_TEXT_PATH / $CAPTURE_AIR_OUTPUT_PATH\n",
                            outputMode: .passthrough,
                            timeoutSeconds: 30
                        ))
                    }
                }
            } label: {
                Label(L10n.t("添加步骤", "Add Step"), systemImage: "plus")
            }
            .fixedSize()
        }
    }

    private var emptyStepsState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "plus.square.dashed")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text(L10n.t("当前动作还没有步骤", "No Steps Yet"))
                .font(.callout.weight(.medium))
            Text(L10n.t("点击右上角「添加步骤」自由组合美化、水印、OCR、保存或 AI 处理流程。", "Click \"Add Step\" above to chain beautify, watermark, OCR, save, or AI actions."))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func footerBar(workflow wf: SuperActionWorkflow) -> some View {
        HStack(spacing: 8) {
            if let doc = vm.activeDocument {
                HStack(spacing: 7) {
                    Image(decorative: doc.sourceImage, scale: 2)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 32, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(doc.sourceAppName ?? L10n.t("待处理截图", "Active Image"))
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Text("\(doc.sourceImage.width) × \(doc.sourceImage.height) px")
                            .font(AirType.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Button(L10n.t("更换图片…", "Replace…")) { vm.loadImageFromFile() }
                    .controlSize(.small)
                Button(L10n.t("剪贴板", "Clipboard")) { _ = vm.loadImageFromClipboard() }
                    .controlSize(.small)
            } else {
                Button(L10n.t("载入图片…", "Load Image…")) { vm.loadImageFromFile() }
                    .controlSize(.small)
                Button(L10n.t("从剪贴板载入", "From Clipboard")) { _ = vm.loadImageFromClipboard() }
                    .controlSize(.small)
                Text(L10n.t("或直接拖入图片", "or drop an image"))
                    .font(AirType.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if vm.isRunning {
                Button(L10n.t("停止", "Stop")) { vm.cancelRun() }
                    .controlSize(.small)
            } else if vm.canRetrySelectedRun {
                Button(L10n.t("幂等重试", "Retry")) { vm.runSelected(retrySameRun: true) }
                    .controlSize(.small)
                    .disabled(vm.activeDocument == nil)
            }
            AirPrimaryCTA(title: L10n.t("立即运行", "Run"), icon: "play.fill", height: 28, compact: true) {
                vm.runSelected(retrySameRun: false)
            }
            .disabled(vm.isRunning || vm.activeDocument == nil || !wf.isValid)
            .opacity((vm.isRunning || vm.activeDocument == nil || !wf.isValid) ? 0.45 : 1)
        }
    }

    private func handleImageDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let direct = item as? URL {
                url = direct
            } else {
                url = nil
            }
            guard let fileURL = url else { return }
            Task { @MainActor in
                vm.loadImage(from: fileURL)
            }
        }
        return true
    }
}

// MARK: - Reorderable & Inline-Editable Step Card

private struct StepReorderDropDelegate: DropDelegate {
    let targetIndex: Int
    @Binding var draggedIndex: Int?
    @Binding var dropTargetIndex: Int?
    let onMove: (Int, Int) -> Void

    func dropEntered(info: DropInfo) {
        dropTargetIndex = targetIndex
    }

    func dropExited(info: DropInfo) {
        if dropTargetIndex == targetIndex {
            dropTargetIndex = nil
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            draggedIndex = nil
            dropTargetIndex = nil
        }
        guard let from = draggedIndex, from != targetIndex else { return false }
        onMove(from, targetIndex)
        return true
    }
}
