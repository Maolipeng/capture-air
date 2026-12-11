import AppKit
import CaptureAirCore
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class SuperActionsViewModel {
    private struct RunTarget: Equatable {
        let workflow: SuperActionWorkflow
        let inputRevision: UUID
    }

    var workflows: [SuperActionWorkflow] {
        didSet { persist() }
    }
    var selectedWorkflowID: UUID?
    var expandedStepIndex: Int? = nil
    var stepResults: [SuperActionStepResult] = []
    var isRunning = false
    var activeDocument: ImageDocument? {
        didSet { inputRevision = UUID() }
    }
    var availableShortcuts: [String] = []
    var isLoadingShortcuts = false

    private var inputRevision = UUID()
    @ObservationIgnored private var lastRun: (target: RunTarget, context: SuperActionRunContext)?
    @ObservationIgnored private var runTask: Task<Void, Never>?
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

    private var selectedRunTarget: RunTarget? {
        guard activeDocument != nil, let workflow = selectedWorkflow else { return nil }
        return RunTarget(workflow: workflow, inputRevision: inputRevision)
    }

    var canRetrySelectedRun: Bool {
        guard let target = selectedRunTarget, lastRun?.target == target else { return false }
        return stepResults.contains {
            if case .failed = $0.status { return true }
            return false
        }
    }

    func refreshShortcuts() {
        guard !isLoadingShortcuts else { return }
        isLoadingShortcuts = true
        Task { @MainActor [weak self] in
            let list = await SuperActionExternalExecutor.listShortcuts()
            guard let self else { return }
            self.availableShortcuts = list
            self.isLoadingShortcuts = false
        }
    }

    func runSelected(retrySameRun: Bool = false) {
        guard let target = selectedRunTarget, let doc = activeDocument, let callbacks, !isRunning else { return }
        let context: SuperActionRunContext
        if retrySameRun {
            guard canRetrySelectedRun, let lastRun else { return }
            context = lastRun.context
        } else {
            context = SuperActionRunContext()
        }
        lastRun = (target, context)
        stepResults = []
        isRunning = true
        runTask = Task { @MainActor [weak self] in
            defer {
                self?.isRunning = false
                self?.runTask = nil
            }
            guard let self else { return }
            let final = await SuperActionRunner.execute(
                workflow: target.workflow,
                document: doc,
                context: context,
                callbacks: callbacks
            ) { progress in
                guard self.selectedRunTarget == target else { return }
                self.stepResults = progress
            }
            if self.selectedRunTarget == target {
                self.stepResults = final
            }
        }
    }

    func cancelRun() {
        runTask?.cancel()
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
        let wf = SuperActionWorkflow(name: L10n.t("自定义动作 \(workflows.count + 1)", "Custom Action \(workflows.count + 1)"), inputType: .image, steps: [.copyImage])
        workflows.append(wf)
        selectedWorkflowID = wf.id
        expandedStepIndex = nil
        stepResults = []
    }

    func duplicateSelectedWorkflow() {
        guard let wf = selectedWorkflow else { return }
        let copy = SuperActionWorkflow(
            name: L10n.t("\(wf.name) 副本", "\(wf.name) Copy"),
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
        panel.title = L10n.t("选择要处理的图片（支持 PNG / JPG / PSD）", "Choose an Image (PNG / JPG / PSD)")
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
            activeDocument = ImageDocument(sourceImage: cg, sourceScale: 2.0, sourceAppName: L10n.t("剪贴板", "Clipboard"))
            stepResults = []
            return true
        }
        if let tiff = pb.data(forType: .tiff),
           let ns = NSImage(data: tiff),
           let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            activeDocument = ImageDocument(sourceImage: cg, sourceScale: 2.0, sourceAppName: L10n.t("剪贴板", "Clipboard"))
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
