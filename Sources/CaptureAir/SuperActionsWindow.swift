import AppKit
import CaptureAirCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class SuperActionsViewModel {
    var workflows: [SuperActionWorkflow] {
        didSet { persist() }
    }
    var selectedWorkflowID: UUID?
    var expandedStepIndex: Int? = nil
    var stepResults: [SuperActionStepResult] = []
    var isRunning = false
    var activeDocument: ImageDocument?

    @ObservationIgnored private var lastRunContext: SuperActionRunContext?
    @ObservationIgnored var callbacks: SuperActionCallbacks?

    private static let defaultsKey = "superActionWorkflowsV1"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([SuperActionWorkflow].self, from: data),
           !decoded.isEmpty {
            self.workflows = decoded
        } else {
            self.workflows = SuperActionWorkflow.builtInDefaults
        }
        self.selectedWorkflowID = workflows.first?.id
    }

    var selectedWorkflowIndex: Int? {
        workflows.firstIndex { $0.id == selectedWorkflowID }
    }

    var selectedWorkflow: SuperActionWorkflow? {
        selectedWorkflowIndex.map { workflows[$0] }
    }

    func runSelected(retrySameRun: Bool = false) {
        guard let workflow = selectedWorkflow, let doc = activeDocument, let callbacks, !isRunning else { return }
        let context = retrySameRun ? (lastRunContext ?? SuperActionRunContext()) : SuperActionRunContext()
        lastRunContext = context
        isRunning = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let final = await SuperActionRunner.execute(
                workflow: workflow,
                document: doc,
                context: context,
                callbacks: callbacks
            ) { progress in
                self.stepResults = progress
            }
            self.stepResults = final
            self.isRunning = false
        }
    }

    func renameSelectedWorkflow(_ name: String) {
        guard let idx = selectedWorkflowIndex else { return }
        workflows[idx].name = name
    }

    func appendStep(_ step: SuperActionStepKind) {
        guard let idx = selectedWorkflowIndex else { return }
        workflows[idx].steps.append(step)
        workflows[idx].version += 1
        stepResults = []
        if step.isConfigurable {
            expandedStepIndex = workflows[idx].steps.count - 1
        }
    }

    func updateStep(at offset: Int, to updated: SuperActionStepKind) {
        guard let idx = selectedWorkflowIndex,
              workflows[idx].steps.indices.contains(offset) else { return }
        workflows[idx].steps[offset] = updated
        workflows[idx].version += 1
        stepResults = []
    }

    func moveStep(from source: Int, to destination: Int) {
        guard let idx = selectedWorkflowIndex,
              workflows[idx].steps.indices.contains(source),
              workflows[idx].steps.indices.contains(destination),
              source != destination else { return }
        workflows[idx].moveStep(from: source, to: destination)
        stepResults = []
        if let expanded = expandedStepIndex {
            if expanded == source {
                expandedStepIndex = destination
            } else if source < destination && expanded > source && expanded <= destination {
                expandedStepIndex = expanded - 1
            } else if source > destination && expanded >= destination && expanded < source {
                expandedStepIndex = expanded + 1
            }
        }
    }

    func removeStep(at offset: Int) {
        guard let idx = selectedWorkflowIndex,
              workflows[idx].steps.indices.contains(offset) else { return }
        workflows[idx].steps.remove(at: offset)
        workflows[idx].version += 1
        stepResults = []
        if expandedStepIndex == offset {
            expandedStepIndex = nil
        } else if let expanded = expandedStepIndex, expanded > offset {
            expandedStepIndex = expanded - 1
        }
    }

    func createNewWorkflow() {
        let wf = SuperActionWorkflow(name: "自定义动作 \(workflows.count + 1)", inputType: .image, steps: [.copyImage])
        workflows.append(wf)
        selectedWorkflowID = wf.id
        expandedStepIndex = nil
        stepResults = []
    }

    func duplicateSelectedWorkflow() {
        guard let wf = selectedWorkflow else { return }
        let copy = SuperActionWorkflow(
            name: "\(wf.name) 副本",
            inputType: wf.inputType,
            steps: wf.steps
        )
        if let idx = selectedWorkflowIndex {
            workflows.insert(copy, at: idx + 1)
        } else {
            workflows.append(copy)
        }
        selectedWorkflowID = copy.id
        expandedStepIndex = nil
        stepResults = []
    }

    func deleteSelectedWorkflow() {
        guard let id = selectedWorkflowID, workflows.count > 1 else { return }
        workflows.removeAll { $0.id == id }
        selectedWorkflowID = workflows.first?.id
        expandedStepIndex = nil
        stepResults = []
    }

    func loadImageFromFile() {
        let panel = NSOpenPanel()
        panel.title = "选择要处理的图片（支持 PNG / JPG / PSD）"
        var types: [UTType] = [.png, .jpeg, .tiff, .heic, .webP, .image]
        if let psd = UTType("com.adobe.photoshop-image") {
            types.insert(psd, at: 0)
        }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        AirTheme.presentDialog(panel) { [weak self] res in
            guard let self, res == .OK, let url = panel.url else { return }
            self.loadImage(from: url)
        }
    }

    func loadImage(from url: URL) {
        guard let cg = try? ImageDocument.loadNormalizedImage(from: url) else { return }
        activeDocument = ImageDocument(sourceImage: cg, sourceScale: 2.0, sourceAppName: url.lastPathComponent)
        stepResults = []
    }

    func loadImageFromClipboard() -> Bool {
        let pb = NSPasteboard.general
        if let png = pb.data(forType: .png),
           let ns = NSImage(data: png),
           let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            activeDocument = ImageDocument(sourceImage: cg, sourceScale: 2.0, sourceAppName: "剪贴板")
            stepResults = []
            return true
        }
        if let tiff = pb.data(forType: .tiff),
           let ns = NSImage(data: tiff),
           let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            activeDocument = ImageDocument(sourceImage: cg, sourceScale: 2.0, sourceAppName: "剪贴板")
            stepResults = []
            return true
        }
        return false
    }

    func resetDefaults() {
        workflows = SuperActionWorkflow.builtInDefaults
        selectedWorkflowID = workflows.first?.id
        expandedStepIndex = nil
        stepResults = []
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(workflows) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

@MainActor
final class SuperActionsWindowController {
    let viewModel = SuperActionsViewModel()
    private var window: NSWindow?

    func present(with document: ImageDocument? = nil) {
        if let document {
            viewModel.activeDocument = document
            viewModel.stepResults = []
        }
        if window == nil {
            let win = NSWindow(contentViewController: NSHostingController(rootView: SuperActionsView(vm: viewModel)))
            win.title = "拾屏 · 超级动作"
            win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            win.isReleasedWhenClosed = false
            win.setContentSize(NSSize(width: 900, height: 600))
            AirTheme.styleWindow(win, unifiedToolbar: true, level: AirTheme.WindowPriority.workspace)
            win.center()
            window = win
        }
        if let window {
            AirTheme.presentWindow(window, level: AirTheme.WindowPriority.workspace)
        }
    }
}

private struct SuperActionsView: View {
    @Bindable var vm: SuperActionsViewModel
    @State private var draggedStepIndex: Int? = nil
    @State private var dropTargetStepIndex: Int? = nil
    @State private var isImageDropTargeted = false

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 230, idealWidth: 260, maxWidth: 320)

            detailPane
                .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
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
                        Text(wf.name.isEmpty ? "未命名动作" : wf.name)
                            .font(AirType.rowTitle)
                            .lineLimit(1)
                        Text("\(wf.steps.count) 步 · v\(wf.version)")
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
                    Button("复制副本") {
                        vm.selectedWorkflowID = wf.id
                        vm.duplicateSelectedWorkflow()
                    }
                    Divider()
                    Button("删除", role: .destructive) {
                        vm.selectedWorkflowID = wf.id
                        vm.deleteSelectedWorkflow()
                    }
                    .disabled(vm.workflows.count <= 1)
                }
            }
            Divider()
            HStack(spacing: 6) {
                Button("新建") { vm.createNewWorkflow() }
                    .controlSize(.small)
                Button("复制") { vm.duplicateSelectedWorkflow() }
                    .controlSize(.small)
                    .disabled(vm.selectedWorkflow == nil)
                Button("删除") { vm.deleteSelectedWorkflow() }
                    .controlSize(.small)
                    .disabled(vm.workflows.count <= 1)
                Spacer()
                Button("恢复默认") { vm.resetDefaults() }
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
                ContentUnavailableView("请选择一个超级动作", systemImage: "wand.and.stars")
            }
        }
        .padding(14)
        .overlay {
            if isImageDropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(AirTheme.glacialBlue, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .background(AirTheme.glacialBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        Label("松手载入待处理图片（支持 PNG / JPG / PSD）", systemImage: "photo.badge.plus")
                            .font(.headline)
                            .foregroundStyle(AirTheme.glacialBlue)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.regularMaterial, in: Capsule())
                    )
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    private func headerBar(workflow wf: SuperActionWorkflow) -> some View {
        HStack(spacing: 10) {
            TextField(
                "输入超级动作名称",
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
            .help("点击修改超级动作名称")

            Menu {
                Section("图像加工（可自定义参数）") {
                    Button("美化背景…") {
                        vm.appendStep(.beautify(BeautifyStyle(enabled: true, padding: 48, cornerRadius: 14, shadowRadius: 24, background: .ocean)))
                    }
                    Button("添加文字水印…") {
                        vm.appendStep(.watermark(WatermarkStyle(enabled: true, text: "拾屏 Capture Air", opacity: 0.36, tiled: false, colorMode: .auto)))
                    }
                    Button("复古胶片质感…") {
                        vm.appendStep(.retro(RetroStyle(enabled: true, intensity: 0.55)))
                    }
                }
                Section("本机 OCR 识别") {
                    Button("本机 OCR（标准阅读）") { vm.appendStep(.ocr(.standard)) }
                    Button("本机 OCR（代码缩进）") { vm.appendStep(.ocr(.codeIndent)) }
                    Button("本机 OCR（Markdown 表格）") { vm.appendStep(.ocr(.tableMarkdown)) }
                    Button("本机 OCR（TSV 表格）") { vm.appendStep(.ocr(.tableTSV)) }
                }
                Section("输出与交付") {
                    Button("复制图片") { vm.appendStep(.copyImage) }
                    Button("复制文本") { vm.appendStep(.copyText) }
                    Button("快速保存图片") { vm.appendStep(.saveImage) }
                    Button("置顶贴图") { vm.appendStep(.pinImage) }
                    Button("收纳到晾衣架") { vm.appendStep(.stashImage) }
                }
                Section("AI 协作") {
                    Button("发给 AI 预览…") { vm.appendStep(.openInAI(presetTitle: "解释图片")) }
                }
            } label: {
                Label("添加步骤", systemImage: "plus")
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
            Text("当前动作还没有步骤")
                .font(.callout.weight(.medium))
            Text("点击右上角「添加步骤」自由组合美化、水印、OCR、保存或 AI 处理流程。")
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
                        Text(doc.sourceAppName ?? "待处理截图")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Text("\(doc.sourceImage.width) × \(doc.sourceImage.height) px")
                            .font(AirType.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Button("更换图片…") { vm.loadImageFromFile() }
                    .controlSize(.small)
                Button("剪贴板") { _ = vm.loadImageFromClipboard() }
                    .controlSize(.small)
            } else {
                Button("载入图片…") { vm.loadImageFromFile() }
                    .controlSize(.small)
                Button("从剪贴板载入") { _ = vm.loadImageFromClipboard() }
                    .controlSize(.small)
                Text("或直接拖入图片")
                    .font(AirType.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if vm.stepResults.contains(where: { if case .failed = $0.status { return true }; return false }) {
                Button("幂等重试") { vm.runSelected(retrySameRun: true) }
                    .controlSize(.small)
                    .disabled(vm.isRunning || vm.activeDocument == nil)
            }
            AirPrimaryCTA(title: "立即运行", icon: "play.fill", height: 28, compact: true) {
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

private struct SuperActionStepCard: View {
    let index: Int
    let totalCount: Int
    let step: SuperActionStepKind
    let inputType: SuperActionIOType
    let outputType: SuperActionIOType
    let errorMessage: String?
    let resultStatus: SuperActionStepResult.Status?
    let isExpanded: Bool
    let isDropTarget: Bool
    let onToggleExpand: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onRemove: () -> Void
    let onUpdateStep: (SuperActionStepKind) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(isHovered ? 0.85 : 0.55))
                    .help("按住拖动可调整步骤顺序")

                Text("\(index + 1)")
                    .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(errorMessage != nil ? AirTheme.adaptiveAmber : AirTheme.glacialBlue)
                    .frame(width: 26, height: 26)
                    .background(
                        (errorMessage != nil ? AirTheme.adaptiveAmber : AirTheme.glacialBlue).opacity(0.15),
                        in: Circle()
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(step.title)
                        .font(AirType.rowTitle)
                        .lineLimit(1)
                    if let errorMessage {
                        Text(errorMessage)
                            .font(AirType.caption)
                            .foregroundStyle(AirTheme.adaptiveAmber)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { onToggleExpand() }

                Spacer(minLength: 6)

                if let resultStatus {
                    statusBadge(resultStatus)
                }

                Text("\(inputType.title) → \(outputType.title)")
                    .font(AirType.badge)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AirTheme.trayFill(scheme), in: Capsule())

                if step.isConfigurable {
                    AirIconButton(
                        icon: isExpanded ? "chevron.up" : "slider.horizontal.3",
                        title: isExpanded ? "收起参数设置" : "编辑步骤参数",
                        isSelected: isExpanded,
                        size: CGSize(width: 26, height: 26)
                    ) {
                        onToggleExpand()
                    }
                }

                AirIconButton(
                    icon: "arrow.up",
                    title: "上移一步",
                    isDisabled: index == 0,
                    size: CGSize(width: 24, height: 24)
                ) {
                    onMoveUp()
                }

                AirIconButton(
                    icon: "arrow.down",
                    title: "下移一步",
                    isDisabled: index + 1 >= totalCount,
                    size: CGSize(width: 24, height: 24)
                ) {
                    onMoveDown()
                }

                AirIconButton(icon: "minus.circle", title: "移除步骤", size: CGSize(width: 26, height: 26)) {
                    onRemove()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            if isExpanded {
                Divider().padding(.horizontal, 12)
                stepParameterEditor
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isDropTarget ? AirTheme.glacialBlue.opacity(scheme == .dark ? 0.16 : 0.09) : AirTheme.cardFill(scheme))
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : (isHovered || isExpanded ? 0.08 : 0.04)), radius: isHovered || isExpanded ? 6 : 3, y: 1.5)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isDropTarget
                        ? AirTheme.glacialBlue
                        : (errorMessage != nil ? AirTheme.adaptiveAmber.opacity(0.85) : (isExpanded ? AirTheme.glacialBlue.opacity(0.35) : AirTheme.cardBorder(scheme))),
                    lineWidth: isDropTarget || errorMessage != nil ? 1.5 : 0.9
                )
        )
        .onHover { isIn in
            withAnimation(AirTheme.gentleEase) { isHovered = isIn }
        }
    }

    @ViewBuilder
    private var stepParameterEditor: some View {
        switch step {
        case .beautify(let style):
            beautifyEditor(style)
        case .watermark(let wm):
            watermarkEditor(wm)
        case .retro(let retro):
            retroEditor(retro)
        case .ocr(let mode):
            ocrEditor(mode)
        case .openInAI(let presetTitle):
            aiEditor(presetTitle)
        default:
            EmptyView()
        }
    }

    private func beautifyEditor(_ style: BeautifyStyle) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("背景渐变风格").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(BackgroundPreset.allCases) { preset in
                    let active = style.background == preset
                    Button {
                        var next = style
                        next.enabled = true
                        next.background = preset
                        onUpdateStep(.beautify(next))
                    } label: {
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(AirTheme.gradient(for: preset))
                                .frame(height: 24)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(active ? AirTheme.glacialBlue : Color.primary.opacity(0.15), lineWidth: active ? 2 : 0.8)
                                )
                            Text(preset.title)
                                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? AirTheme.glacialBlue : .secondary)
                        }
                    }
                    .buttonStyle(AirPressButtonStyle())
                }
            }

            HStack(spacing: 14) {
                compactSlider(label: "留白", valueText: "\(Int(style.padding)) pt", value: Binding(
                    get: { Double(style.padding) },
                    set: { v in var n = style; n.enabled = true; n.padding = CGFloat(v); onUpdateStep(.beautify(n)) }
                ), range: 16...120)

                compactSlider(label: "圆角", valueText: "\(Int(style.cornerRadius)) pt", value: Binding(
                    get: { Double(style.cornerRadius) },
                    set: { v in var n = style; n.enabled = true; n.cornerRadius = CGFloat(v); onUpdateStep(.beautify(n)) }
                ), range: 0...32)

                compactSlider(label: "阴影", valueText: "\(Int(style.shadowRadius)) pt", value: Binding(
                    get: { Double(style.shadowRadius) },
                    set: { v in var n = style; n.enabled = true; n.shadowRadius = CGFloat(v); onUpdateStep(.beautify(n)) }
                ), range: 0...48)
            }
        }
    }

    private func watermarkEditor(_ wm: WatermarkStyle) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Text("水印文字")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .leading)
                TextField("输入自定义水印内容", text: Binding(
                    get: { wm.text },
                    set: { v in var n = wm; n.enabled = true; n.text = v; onUpdateStep(.watermark(n)) }
                ))
                .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 10) {
                Text("配色")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .leading)
                Picker("配色", selection: Binding(
                    get: { wm.colorMode },
                    set: { v in var n = wm; n.enabled = true; n.colorMode = v; onUpdateStep(.watermark(n)) }
                )) {
                    ForEach(WatermarkColorMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 196)

                Spacer()

                Toggle("斜向平铺整张画面", isOn: Binding(
                    get: { wm.tiled },
                    set: { v in var n = wm; n.enabled = true; n.tiled = v; onUpdateStep(.watermark(n)) }
                ))
                .controlSize(.small)
            }

            HStack(spacing: 16) {
                compactSlider(label: "不透明度", valueText: "\(Int((wm.opacity * 100).rounded()))%", value: Binding(
                    get: { Double(wm.opacity) },
                    set: { v in var n = wm; n.enabled = true; n.opacity = CGFloat(v); onUpdateStep(.watermark(n)) }
                ), range: 0.10...0.90)

                compactSlider(label: "字号大小", valueText: "\(Int((wm.scale * 100).rounded()))%", value: Binding(
                    get: { Double(wm.scale) },
                    set: { v in var n = wm; n.enabled = true; n.scale = CGFloat(v); onUpdateStep(.watermark(n)) }
                ), range: 0.6...2.0)
            }
        }
    }

    private func retroEditor(_ retro: RetroStyle) -> some View {
        compactSlider(label: "胶片颗粒与暗角强度", valueText: "\(Int((retro.intensity * 100).rounded()))%", value: Binding(
            get: { Double(retro.intensity) },
            set: { v in onUpdateStep(.retro(RetroStyle(enabled: true, intensity: CGFloat(v)))) }
        ), range: 0.2...1.0)
    }

    private func ocrEditor(_ mode: OCRReadingMode) -> some View {
        HStack(spacing: 10) {
            Text("输出排版")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Picker("输出排版", selection: Binding(
                get: { mode },
                set: { onUpdateStep(.ocr($0)) }
            )) {
                ForEach(OCRReadingMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private func aiEditor(_ presetTitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("预设 / 指令")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 66, alignment: .leading)
                TextField("输入 AI 模板名称或指令", text: Binding(
                    get: { presetTitle },
                    set: { onUpdateStep(.openInAI(presetTitle: $0)) }
                ))
                .textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 6) {
                ForEach(["解释图片", "总结重点", "提取代码并解释", "翻译成中文"], id: \.self) { chip in
                    Button(chip) {
                        onUpdateStep(.openInAI(presetTitle: chip))
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func compactSlider(label: String, valueText: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(AirType.caption).foregroundStyle(.secondary)
                Spacer()
                Text(valueText).font(AirType.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .controlSize(.small)
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: SuperActionStepResult.Status) -> some View {
        switch status {
        case .pending: Text("等待").font(AirType.caption).foregroundStyle(.secondary)
        case .running: ProgressView().controlSize(.small)
        case .succeeded(let msg): Text(msg).font(AirType.captionMedium).foregroundStyle(.green)
        case .skipped(let msg): Text(msg).font(AirType.captionMedium).foregroundStyle(AirTheme.glacialBlue)
        case .failed(let msg): Text(msg).font(AirType.captionMedium).foregroundStyle(.red)
        }
    }
}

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
