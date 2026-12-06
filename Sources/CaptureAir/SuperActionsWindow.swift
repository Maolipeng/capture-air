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

    var selectedWorkflow: SuperActionWorkflow? {
        workflows.first { $0.id == selectedWorkflowID }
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

    func appendStep(_ step: SuperActionStepKind) {
        guard let idx = workflows.firstIndex(where: { $0.id == selectedWorkflowID }) else { return }
        workflows[idx].steps.append(step)
        workflows[idx].version += 1
    }

    func removeStep(at offset: Int) {
        guard let idx = workflows.firstIndex(where: { $0.id == selectedWorkflowID }),
              workflows[idx].steps.indices.contains(offset) else { return }
        workflows[idx].steps.remove(at: offset)
        workflows[idx].version += 1
    }

    func createNewWorkflow() {
        let wf = SuperActionWorkflow(name: "自定义动作 \(workflows.count + 1)", inputType: .image, steps: [.copyImage])
        workflows.append(wf)
        selectedWorkflowID = wf.id
    }

    func deleteSelectedWorkflow() {
        guard let id = selectedWorkflowID, workflows.count > 1 else { return }
        workflows.removeAll { $0.id == id }
        selectedWorkflowID = workflows.first?.id
        stepResults = []
    }

    func loadImageFromFile() {
        let panel = NSOpenPanel()
        panel.title = "选择要处理的图片"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] res in
            guard let self, res == .OK, let url = panel.url,
                  let cg = try? ImageDocument.loadNormalizedImage(from: url) else { return }
            self.activeDocument = ImageDocument(sourceImage: cg, sourceScale: 2.0, sourceAppName: url.lastPathComponent)
            self.stepResults = []
        }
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
            win.setContentSize(NSSize(width: 820, height: 540))
            AirTheme.styleWindow(win, unifiedToolbar: true)
            win.center()
            window = win
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct SuperActionsView: View {
    @Bindable var vm: SuperActionsViewModel

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(vm.workflows, selection: $vm.selectedWorkflowID) { wf in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(wf.name).font(.callout.weight(.medium))
                        Text("\(wf.steps.count) 步 · v\(wf.version)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .tag(wf.id)
                }
                Divider()
                HStack {
                    Button("新建动作") { vm.createNewWorkflow() }
                    Button("删除") { vm.deleteSelectedWorkflow() }
                        .disabled(vm.workflows.count <= 1)
                    Spacer()
                    Button("恢复默认") { vm.resetDefaults() }
                }
                .padding(8)
            }
            .frame(minWidth: 220, idealWidth: 250)

            VStack(alignment: .leading, spacing: 12) {
                if let wf = vm.selectedWorkflow {
                    HStack {
                        Text(wf.name).font(.title3.weight(.semibold))
                        Spacer()
                        Menu("添加步骤") {
                            Button("美化背景（深海蓝）") {
                                vm.appendStep(.beautify(BeautifyStyle(enabled: true, padding: 48, cornerRadius: 14, shadowRadius: 24, background: .ocean)))
                            }
                            Button("添加水印") {
                                vm.appendStep(.watermark(WatermarkStyle(enabled: true, text: "拾屏 Capture Air")))
                            }
                            Button("本机 OCR（标准阅读）") { vm.appendStep(.ocr(.standard)) }
                            Button("本机 OCR（代码缩进）") { vm.appendStep(.ocr(.codeIndent)) }
                            Divider()
                            Button("复制图片") { vm.appendStep(.copyImage) }
                            Button("复制文本") { vm.appendStep(.copyText) }
                            Button("快速保存图片") { vm.appendStep(.saveImage) }
                            Button("置顶贴图") { vm.appendStep(.pinImage) }
                            Button("收纳到晾衣架") { vm.appendStep(.stashImage) }
                            Divider()
                            Button("发给 AI 预览") { vm.appendStep(.openInAI(presetTitle: "解释图片")) }
                        }
                    }

                    let errors = wf.validationErrors()
                    if !errors.isEmpty {
                        Label(errors.joined(separator: " "), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(wf.steps.enumerated()), id: \.offset) { idx, step in
                                HStack(spacing: 10) {
                                    Text("\(idx + 1)")
                                        .font(.caption.monospacedDigit().weight(.bold))
                                        .foregroundStyle(AirTheme.glacialBlue)
                                        .frame(width: 24, height: 24)
                                        .background(AirTheme.glacialBlue.opacity(0.15), in: Circle())
                                    Text(step.title)
                                        .font(.callout.weight(.medium))
                                    Spacer()
                                    if idx < vm.stepResults.count {
                                        statusBadge(vm.stepResults[idx].status)
                                    }
                                    AirIconButton(icon: "minus.circle", title: "移除步骤", size: CGSize(width: 24, height: 24)) {
                                        vm.removeStep(at: idx)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))

                                if idx + 1 < wf.steps.count {
                                    Image(systemName: "arrow.down")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary.opacity(0.65))
                                        .padding(.vertical, 4)
                                }
                            }
                        }
                        .padding(2)
                    }

                    HStack(spacing: 8) {
                        if vm.activeDocument == nil {
                            Button("载入图片…") { vm.loadImageFromFile() }
                                .controlSize(.small)
                            Button("从剪贴板载入") { _ = vm.loadImageFromClipboard() }
                                .controlSize(.small)
                        } else {
                            Label("已载入待处理截图", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                            Button("更换图片…") { vm.loadImageFromFile() }
                                .controlSize(.small)
                        }
                        Spacer()
                        if vm.stepResults.contains(where: { if case .failed = $0.status { return true }; return false }) {
                            Button("幂等重试（跳过已保存）") { vm.runSelected(retrySameRun: true) }
                                .disabled(vm.isRunning || vm.activeDocument == nil)
                        }
                        AirPrimaryCTA(title: "立即运行", icon: "play.fill", height: 28, compact: true) {
                            vm.runSelected(retrySameRun: false)
                        }
                        .disabled(vm.isRunning || vm.activeDocument == nil || !wf.isValid)
                        .opacity((vm.isRunning || vm.activeDocument == nil || !wf.isValid) ? 0.45 : 1)
                    }
                } else {
                    ContentUnavailableView("请选择一个超级动作", systemImage: "wand.and.stars")
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: SuperActionStepResult.Status) -> some View {
        switch status {
        case .pending: Text("等待").font(.caption2).foregroundStyle(.secondary)
        case .running: ProgressView().controlSize(.small)
        case .succeeded(let msg): Text(msg).font(.caption2).foregroundStyle(.green)
        case .skipped(let msg): Text(msg).font(.caption2).foregroundStyle(.blue)
        case .failed(let msg): Text(msg).font(.caption2).foregroundStyle(.red)
        }
    }
}
