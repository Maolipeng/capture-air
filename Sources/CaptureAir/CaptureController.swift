import AppKit
import CaptureAirCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class CapturePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if (contentView as? CaptureCanvas)?.handleCommand(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class CaptureSession {
    struct DisplayEntry {
        let snapshot: ScreenCapture.Snapshot
        let panel: CapturePanel
        let canvas: CaptureCanvas
    }

    let entries: [DisplayEntry]
    let previousApp: NSRunningApplication?
    var savePanel: NSSavePanel?

    var primary: DisplayEntry { entries[0] }
    var snapshot: ScreenCapture.Snapshot { primary.snapshot }
    var panel: CapturePanel { primary.panel }
    var canvas: CaptureCanvas { primary.canvas }

    init(
        snapshots: [ScreenCapture.Snapshot],
        mode: CaptureMode,
        previousApp: NSRunningApplication?,
        defaultScale: ExportScale,
        colorFormat: ColorCopyFormat,
        initialSelection: CGRect?,
        showModeDock: Bool,
        modeDockPosition: CaptureModeDockPosition,
        visibleModeDockTabs: [QuickCaptureTab],
        initialModeDockOriginRatio: CGPoint?,
        activeProjectKitBadge: String?
    ) {
        precondition(!snapshots.isEmpty, "CaptureSession requires at least one display snapshot")
        self.previousApp = previousApp
        let appName = previousApp?.localizedName
        let appVersion = previousApp?.bundleURL
            .flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }

        self.entries = snapshots.enumerated().map { index, snap in
            let isPrimary = (index == 0)
            let canvas = CaptureCanvas(
                snapshot: snap,
                mode: mode,
                sourceAppName: appName,
                sourceAppVersion: appVersion,
                defaultScale: defaultScale,
                colorFormat: colorFormat,
                initialSelection: isPrimary ? initialSelection : nil,
                showModeDock: isPrimary && showModeDock,
                modeDockPosition: modeDockPosition,
                visibleModeDockTabs: visibleModeDockTabs,
                initialModeDockOriginRatio: isPrimary ? initialModeDockOriginRatio : nil,
                activeProjectKitBadge: activeProjectKitBadge
            )
            let panel = CapturePanel(
                contentRect: snap.screenFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.hasShadow = false
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.acceptsMouseMovedEvents = true
            panel.contentView = canvas
            panel.setFrame(snap.screenFrame, display: true)
            return DisplayEntry(snapshot: snap, panel: panel, canvas: canvas)
        }
    }

    func present() {
        for entry in entries.dropFirst() {
            entry.panel.orderFrontRegardless()
        }
        primary.panel.orderFrontRegardless()
        NSApp.activate()
        primary.panel.makeKeyAndOrderFront(nil)
        primary.panel.makeFirstResponder(primary.canvas)
    }

    func makeKey(entry: DisplayEntry) {
        entry.panel.makeKeyAndOrderFront(nil)
        entry.panel.makeFirstResponder(entry.canvas)
    }

    func orderOutAll() {
        for entry in entries {
            entry.panel.orderOut(nil)
        }
    }
}

@MainActor
@Observable
final class CaptureController: NSObject {
    let preferences = AppPreferences()
    let shortcuts = Shortcuts()
    let pins = PinManager()
    let ocrPanel = OCRPanelController()
    let editorManager = ImageEditorWindowManager()
    let recordingStudio = RecordingStudioWindowManager()
    let quickOverlay = QuickOverlayController()
    let whiteboard = PresentationWhiteboard()
    let liveMirror = LiveMirrorSession()
    let aiPanel = AIPanelController()
    let superActions = SuperActionsWindowController()
    let onboarding = OnboardingWindowController()
    let desktopIcons = DesktopIconManager()
    @ObservationIgnored let libraryStore: LibraryStore?
    @ObservationIgnored let clipboardMonitor: ClipboardMonitor?
    @ObservationIgnored private var libraryWindow: LibraryWindowController?
    @ObservationIgnored private var clipboardFloating: ClipboardFloatingController?

    private(set) var isCapturing = false
    private(set) var isScrolling = false
    private(set) var isRecording = false
    private(set) var isRecordingMP4 = false
    private(set) var isRecordingPaused = false
    private(set) var isRecordingSystemAudioOn = false
    private(set) var isRecordingMicrophoneOn = false
    private(set) var isRecordingMouseTrailOn = false
    private(set) var isWhiteboardActive = false
    private(set) var isMirrorActive = false
    private(set) var countdownSeconds: Int?
    private(set) var activeProjectKit: ProjectKit?
    private(set) var recentProjectKits: [ProjectKit] = []

    @ObservationIgnored private var session: CaptureSession?
    @ObservationIgnored private var scrolling: ScrollingCapture?
    @ObservationIgnored private var recorder: ScreenRecorder?
    @ObservationIgnored private var recordSetupWindow: NSWindow?
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var countdownPanel: NSPanel?
    @ObservationIgnored private var toastPanel: NSPanel?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var settingsWindow: NSWindow?
    @ObservationIgnored private var requestedPermission = false
    @ObservationIgnored private var diffBaseline: DiffBaseline?
    private let screenshotArchiveQueue = DispatchQueue(label: "com.captureair.screenshot-archive", qos: .utility)

    override init() {
        let store = try? LibraryStore(reconcileOnInit: false)
        self.libraryStore = store
        self.clipboardMonitor = store.map { ClipboardMonitor(store: $0) }
        super.init()

        if let store {
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .seconds(1.5))
                store.reconcileStorage()
            }
        }

        if let store, let monitor = clipboardMonitor {
            monitor.skipSensitiveTypes = preferences.skipSensitiveClipboard
            let vm = LibraryViewModel(store: store, preferences: preferences, clipboardMonitor: monitor)
            vm.onCopyImage = { [weak self] img in try? self?.copyImageToClipboard(img) }
            vm.onCopyText = { [weak self] text in self?.copyTextToClipboard(text) }
            vm.onOpenEditor = { [weak self] img, scale, app in
                self?.openEditor(document: ImageDocument(sourceImage: img, sourceScale: scale, sourceAppName: app))
            }
            vm.onOpenEditableDocument = { [weak self] doc, assetID in
                self?.openEditor(document: doc, title: L10n.t("拾屏 · 复改标注", "Capture Air · Re-edit Annotations"), sourceAssetID: assetID)
            }
            vm.onPinImage = { [weak self] img, scale in
                self?.pins.addPin(image: img, scale: scale, near: NSEvent.mouseLocation)
            }
            vm.onRecognizeImage = { [weak self] img, assetID in
                self?.ocrPanel.presentForImage(img) { text in
                    if let assetID {
                        try? store.updateAssetOCR(id: assetID, text: text)
                        self?.libraryWindow?.reloadIfVisible()
                    }
                }
            }
            vm.onSaveCollage = { [weak self] img in
                guard let self else { return }
                _ = try? store.recordImageAsset(image: img, kind: .collage, title: L10n.t("多图对比拼图", "Comparison Collage"), sourceApp: L10n.appName)
                self.libraryWindow?.reloadIfVisible()
                self.showToast(L10n.t("已生成并复制多图拼图", "Collage created and copied"))
            }
            vm.onOpenFloatingClipboard = { [weak self] in
                self?.toggleClipboardFloatingPanel()
            }
            vm.onActiveProjectKitChanged = { [weak self] kitID in
                self?.activateProjectKit(kitID, silent: true)
            }
            vm.onProjectKitsMutated = { [weak self] in
                self?.refreshProjectKitState()
            }
            libraryWindow = LibraryWindowController(viewModel: vm)
            refreshProjectKitState()

            let floating = ClipboardFloatingController(store: store, preferences: preferences, monitor: monitor)
            floating.model.onCopyImage = { [weak self] img in try? self?.copyImageToClipboard(img) }
            floating.model.onCopyText = { [weak self] text in self?.copyTextToClipboard(text) }
            floating.model.onOpenEditor = { [weak self] img, scale, app in
                self?.openEditor(document: ImageDocument(sourceImage: img, sourceScale: scale, sourceAppName: app))
            }
            floating.model.onPinImage = { [weak self] img, scale in
                self?.pins.addPin(image: img, scale: scale, near: NSEvent.mouseLocation)
            }
            floating.model.onRecognizeImage = { [weak self] img in
                self?.ocrPanel.presentForImage(img)
            }
            floating.model.onStashNote = { [weak self] title, text in
                _ = try? store.stashNote(title: title, text: text)
                self?.libraryWindow?.reloadIfVisible()
            }
            floating.model.onDataChanged = { [weak self] in
                self?.libraryWindow?.reloadIfVisible()
            }
            clipboardFloating = floating

            monitor.onUpdated = { [weak self] in
                self?.libraryWindow?.reloadIfVisible()
                self?.clipboardFloating?.reloadIfVisible()
            }
            if preferences.clipboardHistoryEnabled {
                monitor.start()
            }
        }

        pins.onOpenEditor = { [weak self] image, scale in
            self?.openEditor(document: ImageDocument(sourceImage: image, sourceScale: scale))
        }
        pins.onRecognize = { [weak self] image in
            self?.ocrPanel.presentForImage(image)
        }

        whiteboard.onSnapshot = { [weak self] image, scale in
            guard let self else { return }
            let wbName = L10n.t("演示画板", "Whiteboard")
            let recorded = self.recordCaptureAsset(image, kind: .screenshot, appName: wbName)
            self.openEditor(
                document: ImageDocument(sourceImage: image, sourceScale: scale, sourceAppName: wbName),
                sourceAssetID: recorded.asset?.id
            )
        }
        whiteboard.onClosed = { [weak self] in
            self?.isWhiteboardActive = false
        }

        liveMirror.onSnapshot = { [weak self] image in
            guard let self else { return }
            try? self.copyImageToClipboard(image)
            self.showToast(L10n.t("已抓取实时镜像画面并复制到剪贴板", "Mirror snapshot copied to clipboard"))
        }
        liveMirror.onClosed = { [weak self] in
            self?.isMirrorActive = false
        }

        aiPanel.model.onStashNote = { [weak self] title, text in
            guard let self, let store = self.libraryStore else { return }
            _ = try? store.stashNote(title: title, text: text)
            self.libraryWindow?.reloadIfVisible()
        }

        superActions.viewModel.callbacks = SuperActionCallbacks(
            copyImage: { [weak self] img in try self?.copyImageToClipboard(img) },
            copyText: { [weak self] text in self?.copyTextToClipboard(text) },
            saveImage: { [weak self] img, app in
                guard let self, let url = self.quickSaveImage(img, format: .png, appName: app) else {
                    throw CaptureError.unableToRender
                }
                return url
            },
            pinImage: { [weak self] img, scale in
                self?.pins.addPin(image: img, scale: scale, near: NSEvent.mouseLocation)
            },
            stashImage: { [weak self] img, app in
                guard let self, let store = self.libraryStore else { return }
                let asset = try store.recordImageAsset(
                    image: img, kind: .screenshot,
                    title: ImageDocument.formatFilename(template: self.preferences.filenameTemplate, appName: app),
                    sourceApp: app
                )
                _ = try store.stashAsset(asset)
                self.libraryWindow?.reloadIfVisible()
            },
            openInAI: { [weak self] img, text, preset in
                self?.aiPanel.present(image: img, text: text, presetTitle: preset)
            }
        )

        NotificationCenter.default.addObserver(forName: .captureAirStartRegionFromIntent, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.start(.region) }
        }
    }

    func start(_ mode: CaptureMode, initialSelection: CGRect? = nil) {
        let isContinuousMode = mode == .scrolling || mode == .recordRegion || mode == .recordFullScreen || mode == .recordGIF || mode == .recordWindow || mode == .recordWindowGIF || mode == .mirrorRegion || mode == .mirrorWindow
        guard !isCapturing && !(isContinuousMode && (isRecording || isMirrorActive)) else { return }
        if isRecording && !isContinuousMode { return }
        cancelDelay()
        guard let screen = currentMouseScreen() else { return }
        let previous = NSWorkspace.shared.frontmostApplication
        let previousApp = previous?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : previous
        isCapturing = true

        request = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            guard checkPermission() else {
                isCapturing = false
                request = nil
                return
            }

            if mode == .recordFullScreen {
                do {
                    let snapshot = try await ScreenCapture.snapshot(on: screen, includeWindows: false)
                    try Task.checkCancellation()
                    let fullRegion = CGRect(origin: .zero, size: snapshot.screenFrame.size)
                    isCapturing = false
                    request = nil
                    presentRecordingSetup(snapshot: snapshot, region: fullRegion, format: .mp4, previousApp: previousApp)
                } catch is CancellationError {
                    return
                } catch {
                    isCapturing = false
                    showAlert(L10n.t("无法准备录屏", "Couldn't Prepare Recording"), error.localizedDescription)
                }
                request = nil
                return
            }

            do {
                // Freeze all connected displays concurrently so the user can drag on any screen
                // or drag seamlessly across screen boundaries in one continuous gesture.
                let snapshots = try await ScreenCapture.snapshotAllDisplays(preferredScreen: screen, includeWindows: true)
                try Task.checkCancellation()
                let next = CaptureSession(
                    snapshots: snapshots,
                    mode: mode,
                    previousApp: previousApp,
                    defaultScale: preferences.copyScale,
                    colorFormat: preferences.colorFormat,
                    initialSelection: initialSelection,
                    showModeDock: preferences.showCaptureModeDock,
                    modeDockPosition: preferences.captureModeDockPosition,
                    visibleModeDockTabs: preferences.visibleCaptureModeTabs,
                    initialModeDockOriginRatio: preferences.captureModeDockRememberDrag ? preferences.captureModeDockCustomOriginRatio : nil,
                    activeProjectKitBadge: activeProjectKit.map { "\($0.name) · \($0.itemCount)" }
                )
                connect(next)
                session = next
                next.present()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                isCapturing = false
                showAlert(L10n.t("无法截图", "Couldn't Capture Screen"), error.localizedDescription)
            }
            request = nil
        }
    }

    func startDelayed(_ mode: CaptureMode, seconds: Int) {
        guard !isCapturing, seconds > 0 else { return }
        cancelDelay()
        countdownSeconds = seconds
        showCountdownHUD(seconds: seconds)

        countdownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for remaining in stride(from: seconds, through: 1, by: -1) {
                self.countdownSeconds = remaining
                self.showCountdownHUD(seconds: remaining)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            self.dismissCountdownHUD()
            self.countdownSeconds = nil
            self.countdownTask = nil
            self.start(mode)
        }
    }

    func cancelDelay() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownSeconds = nil
        dismissCountdownHUD()
    }

    func startReuseLastSelection() {
        guard let screen = currentMouseScreen(),
              let key = displayKey(for: screen),
              let rect = preferences.lastSelection(for: key) else {
            showToast(L10n.t("当前显示器暂无上次选区记录", "No previous area saved for this display"))
            return
        }
        start(.region, initialSelection: rect)
    }

    func canReuseLastSelection() -> Bool {
        guard let screen = currentMouseScreen(), let key = displayKey(for: screen) else { return false }
        return preferences.hasLastSelection(for: key)
    }

    func openImageFile() {
        let panel = NSOpenPanel()
        panel.title = L10n.t("打开图片或设计稿（支持 PNG / JPG / PSD）", "Open Image or Design (PNG / JPG / PSD)")
        var types: [UTType] = [.png, .jpeg, .tiff, .heic, .webP, .image]
        if let psd = UTType("com.adobe.photoshop-image") {
            types.insert(psd, at: 0)
        }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        AirTheme.presentDialog(panel) { [weak self] result in
            guard let self, result == .OK, let url = panel.url else { return }
            do {
                let image = try ImageDocument.loadNormalizedImage(from: url)
                let doc = ImageDocument(sourceImage: image, sourceScale: 1.0, sourceAppName: url.deletingPathExtension().lastPathComponent)
                self.openEditor(document: doc, title: "\(L10n.appName) · \(url.lastPathComponent)")
            } catch {
                let hint = url.pathExtension.lowercased() == "psd"
                    ? L10n.t("无法解析该 PSD（请在 Photoshop 保存时开启「最大化兼容性」，或导出为 PNG 后重试）。", "Couldn't read this PSD. Save with \"Maximize Compatibility\" in Photoshop or export as PNG.")
                    : error.localizedDescription
                self.showAlert(L10n.t("无法打开图片", "Couldn't Open Image"), hint)
            }
        }
    }

    func openQuickTranslate() {
        let pasteText = NSPasteboard.general.string(forType: .string) ?? ""
        ocrPanel.presentQuickTranslate(initialText: pasteText.count <= 2000 ? pasteText : "")
    }

    func openLibrary(tab: LibraryTab? = nil) {
        refreshProjectKitState()
        libraryWindow?.present(tab: tab)
    }

    // MARK: - Project Material Kits (项目物料集)

    func refreshProjectKitState() {
        guard let store = libraryStore else {
            activeProjectKit = nil
            recentProjectKits = []
            return
        }
        let kits = (try? store.fetchProjectKits(includeArchived: false)) ?? []
        recentProjectKits = kits
        if let activeID = preferences.activeProjectKitID {
            if let match = kits.first(where: { $0.id == activeID }) {
                activeProjectKit = match
            } else {
                preferences.activeProjectKitID = nil
                activeProjectKit = nil
            }
        } else {
            activeProjectKit = nil
        }
    }

    func activateProjectKit(_ id: UUID?, silent: Bool = false) {
        preferences.activeProjectKitID = id
        refreshProjectKitState()
        libraryWindow?.reloadIfVisible()
        guard !silent else { return }
        if let kit = activeProjectKit {
            showToast(L10n.t("已开启物料集「\(kit.name)」，截图与录屏将自动归集", "Collecting into \"\(kit.name)\" — captures & recordings auto-saved"))
        } else {
            showToast(L10n.t("已暂停项目物料自动归集", "Paused auto-collecting to Project Kit"))
        }
    }

    func promptCreateProjectKit() {
        guard let store = libraryStore else { return }
        let alert = NSAlert()
        alert.messageText = L10n.t("新建项目物料集", "New Project Kit")
        alert.informativeText = L10n.t("开启后，后续所有截图、标注成品、长截图与录屏都将自动按序归集并智能命名，随时一键打包交付。", "When active, new screenshots, annotated exports, scrolling captures, and recordings are automatically organized and named for one-click handoff.")
        alert.addButton(withTitle: L10n.t("创建并开始采集", "Create & Start Collecting"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        input.placeholderString = L10n.t("例如：登录页改版 / v0.1.9发版物料", "e.g., Login Redesign / v1.0 Release Kit")
        let df = DateFormatter()
        df.dateFormat = "MMdd"
        input.stringValue = L10n.t("项目物料-\(df.string(from: .now))", "Project-Kit-\(df.string(from: .now))")
        alert.accessoryView = input
        alert.window.initialFirstResponder = input

        if AirTheme.runAlert(alert) == .alertFirstButtonReturn {
            let name = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            if let created = try? store.createProjectKit(name: name) {
                activateProjectKit(created.id)
                libraryWindow?.reloadIfVisible()
            }
        }
    }

    func syncClipboardMonitoring() {
        clipboardMonitor?.skipSensitiveTypes = preferences.skipSensitiveClipboard
        clipboardMonitor?.setEnabled(preferences.clipboardHistoryEnabled)
    }

    func handleScreenChange() {
        request?.cancel()
        request = nil
        cancelDelay()
        if let scrolling, scrolling.state.progress.frames > 0 {
            completeScroll()
        } else if isRecording {
            recorder?.stopAndDeliver()
        } else {
            finish()
        }
    }

    func showSettings() {
        if settingsWindow == nil {
            let view = CaptureSettings(
                preferences: preferences,
                shortcuts: shortcuts,
                openPermissions: openPermissionSettings,
                onClipboardToggle: { [weak self] in self?.syncClipboardMonitoring() }
            )
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = L10n.t("拾屏设置", "Capture Air Settings")
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            AirTheme.styleWindow(window, unifiedToolbar: true, level: AirTheme.WindowPriority.popup)
            window.center()
            settingsWindow = window
        }
        if let settingsWindow {
            AirTheme.presentWindow(settingsWindow, level: AirTheme.WindowPriority.popup)
        }
    }

    func completeScrollFromMenu() {
        completeScroll()
    }

    func cancelScrollFromMenu() {
        finish()
    }

    func toggleRecordingPauseFromMenu() {
        recorder?.togglePause()
        isRecordingPaused = recorder?.hudState.isPaused ?? false
    }

    func toggleRecordingSystemAudioFromMenu() {
        recorder?.toggleSystemAudio()
        syncRecordingAudioFlags()
    }

    func toggleRecordingMicrophoneFromMenu() {
        recorder?.toggleMicrophone()
        syncRecordingAudioFlags()
    }

    func toggleRecordingMouseTrailFromMenu() {
        recorder?.toggleMouseTrail()
        syncRecordingAudioFlags()
    }

    private func syncRecordingAudioFlags() {
        isRecordingSystemAudioOn = recorder?.hudState.isSystemAudioEnabled ?? false
        isRecordingMicrophoneOn = recorder?.hudState.isMicrophoneEnabled ?? false
        isRecordingMouseTrailOn = recorder?.hudState.isMouseTrailEnabled ?? false
    }

    func addRecordingMarkerFromMenu() {
        recorder?.addStepMarker()
    }

    func stopRecordingFromMenu() {
        recorder?.stopAndDeliver()
    }

    func cancelRecordingFromMenu() {
        recorder?.cancel()
    }

    func showOnboardingIfNeeded() {
        guard !preferences.hasCompletedOnboarding else { return }
        showOnboarding()
    }

    func showOnboarding() {
        onboarding.present(
            shortcuts: shortcuts,
            onOpenPermissions: { [weak self] in self?.openPermissionSettings() },
            onStartFirstCapture: { [weak self] in self?.start(.region) },
            onDismiss: { [weak self] in self?.preferences.hasCompletedOnboarding = true }
        )
    }

    func handleShortcut(_ action: ShortcutAction) {
        switch action {
        case .region: start(.region)
        case .window: start(.window)
        case .scrolling: start(.scrolling)
        case .silentOCR: start(.silentOCR)
        case .clipboardPanel: toggleClipboardFloatingPanel()
        case .pinClipboard: pinImageFromClipboard()
        case .whiteboard: handleWhiteboardHotkey()
        case .reuseLastSelection: startReuseLastSelection()
        }
    }

    func toggleClipboardFloatingPanel() {
        clipboardFloating?.toggle()
    }

    func pinImageFromClipboard() {
        let pb = NSPasteboard.general
        if let png = pb.data(forType: .png),
           let ns = NSImage(data: png),
           let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            pins.addPin(image: cg, scale: currentMouseScreen()?.backingScaleFactor ?? 2.0, near: NSEvent.mouseLocation)
            showToast(L10n.t("已将剪贴板图片置顶为贴图", "Pinned image from clipboard"))
            return
        }
        if let tiff = pb.data(forType: .tiff),
           let ns = NSImage(data: tiff),
           let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            pins.addPin(image: cg, scale: currentMouseScreen()?.backingScaleFactor ?? 2.0, near: NSEvent.mouseLocation)
            showToast(L10n.t("已将剪贴板图片置顶为贴图", "Pinned image from clipboard"))
            return
        }
        if let store = libraryStore,
           let latestImgEntry = (try? store.fetchClipboardEntries(limit: 30))?.first(where: { $0.kind == .image }),
           let url = store.clipboardFileURL(for: latestImgEntry),
           let cg = try? ImageDocument.loadNormalizedImage(from: url) {
            pins.addPin(image: cg, scale: currentMouseScreen()?.backingScaleFactor ?? 2.0, near: NSEvent.mouseLocation)
            showToast(L10n.t("已将最近剪贴板图片置顶为贴图", "Pinned recent clipboard image"))
            return
        }
        showToast(L10n.t("剪贴板中暂无可置顶的图片", "No image found in clipboard to pin"))
    }

    func handleWhiteboardHotkey() {
        if isWhiteboardActive {
            whiteboard.toggleClickThrough()
        } else if let screen = currentMouseScreen() {
            whiteboard.start(on: screen)
            isWhiteboardActive = true
        }
    }

    func toggleWhiteboard() {
        if isWhiteboardActive {
            whiteboard.stop()
            isWhiteboardActive = false
        } else if let screen = currentMouseScreen() {
            whiteboard.start(on: screen)
            isWhiteboardActive = true
        }
    }

    func stopMirror() {
        liveMirror.stop()
        isMirrorActive = false
    }

    func openAIPanel(image: CGImage? = nil, text: String? = nil) {
        aiPanel.present(image: image, text: text)
    }

    func openSuperActions(document: ImageDocument? = nil) {
        superActions.present(with: document)
    }

    func openPermissionSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Session Wiring

    private func connect(_ session: CaptureSession) {
        for entry in session.entries {
            let canvas = entry.canvas
            let snapshot = entry.snapshot

            canvas.onCancel = { [weak self] in self?.finish() }
            canvas.onScrollRegion = { [weak self, weak session] region in
                guard let self, let session, self.session === session else { return }
                self.startScroll(in: session, entry: entry, region: region)
            }
            canvas.onRecordRegion = { [weak self, weak session] region, format in
                guard let self, let session, self.session === session else { return }
                let previousApp = session.previousApp
                self.finish(restorePreviousApp: false)
                self.presentRecordingSetup(snapshot: snapshot, region: region, format: format, previousApp: previousApp)
            }
            canvas.onRecordWindow = { [weak self, weak session] target, format in
                guard let self, let session, self.session === session else { return }
                let previousApp = session.previousApp
                self.finish(restorePreviousApp: false)
                self.presentWindowRecordingSetup(snapshot: snapshot, target: target, format: format, previousApp: previousApp)
            }
            canvas.onMirrorRegion = { [weak self, weak session] region in
                guard let self, let session, self.session === session else { return }
                let scaleX = CGFloat(snapshot.image.width) / snapshot.screenFrame.width
                let scaleY = CGFloat(snapshot.image.height) / snapshot.screenFrame.height
                let pixelSize = CGSize(width: (region.width * scaleX).rounded(), height: (region.height * scaleY).rounded())
                self.finish(restorePreviousApp: false)
                self.isMirrorActive = true
                Task { @MainActor [weak self] in
                    do {
                        try await self?.liveMirror.startRegion(displayID: snapshot.displayID, region: region, pixelSize: pixelSize)
                    } catch {
                        self?.isMirrorActive = false
                        self?.showAlert(L10n.t("无法开启实时镜像", "Couldn't Start Live Mirror"), error.localizedDescription)
                    }
                }
            }
            canvas.onMirrorWindow = { [weak self, weak session] target in
                guard let self, let session, self.session === session else { return }
                self.finish(restorePreviousApp: false)
                self.isMirrorActive = true
                Task { @MainActor [weak self] in
                    do {
                        try await self?.liveMirror.startWindow(target)
                    } catch {
                        self?.isMirrorActive = false
                        self?.showAlert(L10n.t("无法开启窗口镜像", "Couldn't Start Window Mirror"), error.localizedDescription)
                    }
                }
            }
            canvas.onOutput = { [weak self, weak session] output, document, scale, region in
                guard let self, let session, self.session === session else { return }
                if let region {
                    let key = snapshot.displayUUID ?? "\(snapshot.displayID)"
                    self.preferences.recordSelection(region, for: key)
                }
                self.handle(output, document: document, scale: scale, in: session, entry: entry)
            }
            canvas.onWindow = { [weak self, weak session] target in
                Task { @MainActor in
                    guard let self, let session, self.session === session else { return }
                    do {
                        let image = try await ScreenCapture.captureWindow(target)
                        guard self.session === session else { return }
                        canvas.showWindow(image, at: target)
                    } catch {
                        guard self.session === session else { return }
                        canvas.windowFailed(L10n.t("该窗口暂时无法截取，请选择其他窗口。", "Couldn't capture this window. Please choose another."))
                    }
                }
            }
            canvas.onColorPicked = { [weak self] color, format in
                guard let self else { return }
                self.preferences.colorFormat = format
                let value = format == .hex ? color.hexString : color.rgbString
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                self.finish()
                self.showToast(L10n.t("已复制颜色 \(value)", "Copied color \(value)"))
            }
            canvas.onMeasureCopied = { [weak self] text in
                guard let self else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                self.finish()
                self.showToast(L10n.t("已复制测量结果：\(text)", "Copied measurement: \(text)"))
            }
            canvas.onModeDockOriginRatioChanged = { [weak self] ratio in
                guard let self, self.preferences.captureModeDockRememberDrag else { return }
                self.preferences.captureModeDockCustomOriginRatio = ratio
            }
            canvas.onStartWhiteboard = { [weak self, weak session] in
                guard let self, let session, self.session === session else { return }
                let screenFrame = snapshot.screenFrame
                self.finish(restorePreviousApp: true)
                if let screen = NSScreen.screens.first(where: { $0.frame == screenFrame }) ?? self.currentMouseScreen() {
                    self.whiteboard.start(on: screen)
                    self.isWhiteboardActive = true
                }
            }
            canvas.onStartDelayRegion3s = { [weak self, weak session] in
                guard let self, let session, self.session === session else { return }
                self.finish(restorePreviousApp: true)
                self.startDelayed(.region, seconds: 3)
            }
            canvas.onOpenLibrary = { [weak self, weak session] in
                guard let self, let session, self.session === session else { return }
                self.finish(restorePreviousApp: false)
                self.openLibrary(tab: .history)
            }
            canvas.onSilentOCRRegion = { [weak self, weak session] document in
                guard let self, let session, self.session === session else { return }
                self.finish(restorePreviousApp: true)
                guard let clean = try? document.renderForAnalysis() else { return }
                self.showToast(L10n.t("正在识别文字…", "Recognizing text…"))
                Task { @MainActor [weak self] in
                    let text = await Task.detached(priority: .userInitiated) {
                        (try? VisionService.analyze(clean).formattedText(mode: .standard)) ?? ""
                    }.value
                    guard let self else { return }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        self.showToast(L10n.t("选区内未识别到文字", "No text found in selection"))
                    } else {
                        self.copyTextToClipboard(trimmed)
                        self.showToast(L10n.t("已静默识别并复制 \(trimmed.count) 字", "Copied \(trimmed.count) characters via Silent OCR"))
                    }
                }
            }
            canvas.onOpenSettings = { [weak self, weak session] in
                guard let self, let session, self.session === session else { return }
                self.finish(restorePreviousApp: false)
                self.showSettings()
            }
            canvas.resolveToolColor = { [weak self] tool in
                self?.preferences.preferredColor(for: tool) ?? tool.defaultColor
            }
            canvas.onToolColorChanged = { [weak self] tool, color in
                self?.preferences.setPreferredColor(color, for: tool)
            }
            canvas.toolbarState.color = preferences.preferredColor(for: canvas.toolbarState.tool)

            // Multi-display & cross-screen drag coordination
            canvas.onGlobalSelectionChanged = { [weak session] globalRect in
                guard let session else { return }
                for other in session.entries where other.canvas !== canvas {
                    other.canvas.setExternalGlobalSelection(globalRect)
                }
            }
            canvas.onGlobalSelectionFinished = { [weak self, weak session] globalRect, isOCR, isSilentOCR in
                guard let self, let session, self.session === session else { return false }
                for other in session.entries {
                    other.canvas.setExternalGlobalSelection(nil)
                }
                let hitCount = session.entries.reduce(0) { count, item in
                    let intersection = item.snapshot.screenFrame.intersection(globalRect)
                    return count + ((intersection.width >= 2 && intersection.height >= 2) ? 1 : 0)
                }
                guard hitCount >= 2 else { return false }
                self.completeCrossScreenCapture(globalRect: globalRect, isOCR: isOCR, isSilentOCR: isSilentOCR, in: session)
                return true
            }
            canvas.onSingleScreenEditingBegan = { [weak session] in
                guard let session else { return }
                for other in session.entries where other.canvas !== canvas {
                    other.canvas.setExternalGlobalSelection(nil)
                }
                session.makeKey(entry: entry)
            }
            canvas.onModeSynced = { [weak session] action in
                guard let session else { return }
                for other in session.entries where other.canvas !== canvas {
                    other.canvas.applySyncedMode(action)
                }
            }
        }
    }

    private func completeCrossScreenCapture(globalRect: CGRect, isOCR: Bool, isSilentOCR: Bool, in session: CaptureSession) {
        let slices = session.entries.map {
            MultiDisplayCompositor.DisplaySlice(
                screenFrame: $0.snapshot.screenFrame,
                scaleFactor: $0.snapshot.scaleFactor,
                image: $0.snapshot.image
            )
        }
        guard let composed = try? MultiDisplayCompositor.compose(displays: slices, globalSelection: globalRect) else {
            session.canvas.show(L10n.t("跨屏区域未能拼接，请重新拖选。", "Couldn't stitch cross-display area. Please drag again."))
            return
        }

        let appName = session.previousApp?.localizedName
        let appVersion = session.previousApp?.bundleURL
            .flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }

        if isSilentOCR {
            finish(restorePreviousApp: true)
            showToast(L10n.t("正在跨屏静默识别文字…", "Recognizing text across displays…"))
            let targetImage = composed.image
            Task { @MainActor [weak self] in
                let text = await Task.detached(priority: .userInitiated) {
                    (try? VisionService.analyze(targetImage).formattedText(mode: .standard)) ?? ""
                }.value
                guard let self else { return }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    self.showToast(L10n.t("跨屏选区内未识别到文字", "No text found in cross-display selection"))
                } else {
                    self.copyTextToClipboard(trimmed)
                    self.showToast(L10n.t("已跨屏静默识别并复制 \(trimmed.count) 字", "Copied \(trimmed.count) characters across displays"))
                }
            }
            return
        }

        if isOCR {
            finish(restorePreviousApp: false)
            ocrPanel.presentForImage(composed.image)
            return
        }

        let doc = ImageDocument(
            sourceImage: composed.image,
            sourceScale: composed.scaleFactor,
            sourceAppName: appName,
            sourceAppVersion: appVersion
        )
        try? copyImageToClipboard(composed.image)
        let recorded = recordCaptureAsset(composed.image, kind: .screenshot, appName: appName)
        finish(restorePreviousApp: false)
        openEditor(
            document: doc,
            title: L10n.t("拾屏 · 跨屏拼接（\(composed.displayCount) 屏 · \(composed.image.width) × \(composed.image.height) px）", "Capture Air · Cross-Display (\(composed.displayCount) displays · \(composed.image.width) × \(composed.image.height) px)"),
            sourceAssetID: recorded.asset?.id
        )
        showToast(L10n.t("已跨 \(composed.displayCount) 屏拼接并复制 · 已在编辑器打开", "Stitched \(composed.displayCount) displays, copied & opened in Editor"))
    }

    private func startScroll(in session: CaptureSession, entry: CaptureSession.DisplayEntry, region: CGRect) {
        guard scrolling == nil else { return }
        let snapshot = entry.snapshot
        let screenFrame = snapshot.screenFrame
        let scaleX = CGFloat(snapshot.image.width) / screenFrame.width
        let scaleY = CGFloat(snapshot.image.height) / screenFrame.height
        let pixels = CGRect(x: region.minX * scaleX, y: region.minY * scaleY,
                            width: region.width * scaleX, height: region.height * scaleY).integral
        let aligned = CGRect(x: pixels.minX / scaleX, y: pixels.minY / scaleY,
                             width: pixels.width / scaleX, height: pixels.height / scaleY)
        let visible = NSScreen.screens.first(where: { $0.frame == screenFrame })?.visibleFrame ?? screenFrame
        do {
            let capture = try ScrollingCapture(
                displayID: snapshot.displayID,
                scaleFactor: snapshot.scaleFactor,
                region: aligned,
                screenFrame: screenFrame,
                visibleFrame: visible,
                pixelSize: pixels.size,
                onFinish: { [weak self] in self?.completeScroll() },
                onCancel: { [weak self] in self?.finish() }
            )
            scrolling = capture
            isScrolling = true
            session.orderOutAll()
            if NSApp.isActive { session.previousApp?.activate() }
            Task { @MainActor [weak self, weak session] in
                do {
                    try await capture.start()
                } catch {
                    guard let self, let session, self.session === session, self.scrolling === capture else { return }
                    capture.cancel()
                    self.scrolling = nil
                    self.isScrolling = false
                    entry.canvas.show(L10n.t("无法开始长截图。\(error.localizedDescription)", "Couldn't start scrolling capture. \(error.localizedDescription)"))
                    session.present()
                }
            }
        } catch {
            entry.canvas.show(L10n.t("无法准备长截图。\(error.localizedDescription)", "Couldn't prepare scrolling capture. \(error.localizedDescription)"))
        }
    }

    private func completeScroll() {
        guard let scrolling, let current = session, !scrolling.state.isFinishing else { return }
        let appName = current.previousApp?.localizedName
        let appVersion = current.previousApp?.bundleURL
            .flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }
        let scale = scrolling.scaleFactor
        Task { @MainActor [weak self, weak current] in
            guard let self, let current, self.session === current, self.scrolling === scrolling else { return }
            do {
                let image = try await scrolling.result()
                guard self.session === current, self.scrolling === scrolling else { return }
                self.scrolling = nil
                self.isScrolling = false
                self.finish(restorePreviousApp: false)
                // Hand stitched long image directly to the scrollable Image Editor
                // so tall captures remain 1:1 readable and annotations scale accurately.
                let doc = ImageDocument(
                    sourceImage: image,
                    sourceScale: scale,
                    sourceAppName: appName,
                    sourceAppVersion: appVersion
                )
                let recorded = self.recordCaptureAsset(image, kind: .scrolling, appName: appName)
                self.openEditor(
                    document: doc,
                    title: L10n.t("拾屏 · 滚动长截图（\(image.width) × \(image.height) px）", "Capture Air · Scrolling Capture (\(image.width) × \(image.height) px)"),
                    sourceAssetID: recorded.asset?.id
                )
            } catch {
                // Progress panel retains accepted segments so user can retry or undo.
            }
        }
    }

    // MARK: - Output Handlers

    private func presentRecordingSetup(
        snapshot: ScreenCapture.Snapshot,
        region: CGRect,
        format: RecordingFormat,
        previousApp: NSRunningApplication?
    ) {
        let scaleX = CGFloat(snapshot.image.width) / snapshot.screenFrame.width
        let scaleY = CGFloat(snapshot.image.height) / snapshot.screenFrame.height
        let pixels = CGRect(
            x: region.minX * scaleX, y: region.minY * scaleY,
            width: region.width * scaleX, height: region.height * scaleY
        ).integral
        let aligned = CGRect(
            x: pixels.minX / scaleX, y: pixels.minY / scaleY,
            width: pixels.width / scaleX, height: pixels.height / scaleY
        )

        recordSetupWindow?.close()
        let summary = L10n.t("选区 \(Int(pixels.width)) × \(Int(pixels.height)) px", "Area \(Int(pixels.width)) × \(Int(pixels.height)) px")
        let initialOptions = RecordingOptions(
            format: format,
            quality: RecordingQuality(rawValue: preferences.recordQualityRaw) ?? .hd1080p,
            captureSystemAudio: format == .mp4 ? preferences.recordSystemAudio : false,
            captureMicrophone: format == .mp4 ? preferences.recordMicrophone : false,
            microphoneDeviceID: preferences.recordMicrophoneDeviceID,
            showClickRipple: preferences.recordShowClickRipple,
            showMouseTrail: preferences.recordShowMouseTrail,
            showKeystrokes: preferences.recordShowKeystrokes,
            showWebcam: preferences.recordShowWebcam,
            hideDesktopIcons: preferences.recordHideDesktopIcons,
            countdownSeconds: preferences.recordCountdownSeconds
        )
        let setupView = RecordingSetupView(
            options: initialOptions,
            targetSummary: summary,
            onStart: { [weak self] chosen in
                guard let self else { return }
                if chosen.format == .mp4 {
                    self.preferences.recordQualityRaw = chosen.quality.rawValue
                    self.preferences.recordSystemAudio = chosen.captureSystemAudio
                    self.preferences.recordMicrophone = chosen.captureMicrophone
                    self.preferences.recordMicrophoneDeviceID = chosen.microphoneDeviceID
                }
                self.preferences.recordShowClickRipple = chosen.showClickRipple
                self.preferences.recordShowMouseTrail = chosen.showMouseTrail
                self.preferences.recordShowKeystrokes = chosen.showKeystrokes
                self.preferences.recordShowWebcam = chosen.showWebcam
                self.preferences.recordHideDesktopIcons = chosen.hideDesktopIcons
                self.preferences.recordCountdownSeconds = chosen.countdownSeconds
                self.recordSetupWindow?.close()
                self.recordSetupWindow = nil
                self.launchRecording(
                    snapshot: snapshot,
                    region: aligned,
                    pixelSize: pixels.size,
                    options: chosen,
                    previousApp: previousApp,
                    targetWindowID: nil,
                    overrideAppName: nil
                )
            },
            onCancel: { [weak self] in
                self?.recordSetupWindow?.close()
                self?.recordSetupWindow = nil
            }
        )
        let win = NSWindow(contentViewController: NSHostingController(rootView: setupView))
        win.title = format == .gif ? L10n.t("录制 GIF 设置", "GIF Recording Setup") : L10n.t("屏幕录制设置", "Screen Recording Setup")
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        AirTheme.styleWindow(win, unifiedToolbar: false, level: AirTheme.WindowPriority.popup)
        win.center()
        recordSetupWindow = win
        AirTheme.presentWindow(win, level: AirTheme.WindowPriority.popup)
    }

    private func presentWindowRecordingSetup(
        snapshot: ScreenCapture.Snapshot,
        target: WindowTarget,
        format: RecordingFormat,
        previousApp: NSRunningApplication?
    ) {
        let scale = max(1, snapshot.scaleFactor)
        let rawSize = target.window.frame.size
        let pixelSize = CGSize(
            width: max(64, (rawSize.width * scale).rounded()),
            height: max(64, (rawSize.height * scale).rounded())
        )

        recordSetupWindow?.close()
        let summary = L10n.t("窗口「\(target.name)」· \(Int(pixelSize.width)) × \(Int(pixelSize.height)) px（隔离弹窗）", "Window \"\(target.name)\" · \(Int(pixelSize.width)) × \(Int(pixelSize.height)) px (Isolated)")
        let initialOptions = RecordingOptions(
            format: format,
            quality: RecordingQuality(rawValue: preferences.recordQualityRaw) ?? .hd1080p,
            captureSystemAudio: format == .mp4 ? preferences.recordSystemAudio : false,
            captureMicrophone: format == .mp4 ? preferences.recordMicrophone : false,
            microphoneDeviceID: preferences.recordMicrophoneDeviceID,
            showClickRipple: false,
            showMouseTrail: false,
            hideDesktopIcons: preferences.recordHideDesktopIcons,
            countdownSeconds: preferences.recordCountdownSeconds
        )
        let setupView = RecordingSetupView(
            options: initialOptions,
            targetSummary: summary,
            onStart: { [weak self] chosen in
                guard let self else { return }
                if chosen.format == .mp4 {
                    self.preferences.recordQualityRaw = chosen.quality.rawValue
                    self.preferences.recordSystemAudio = chosen.captureSystemAudio
                    self.preferences.recordMicrophone = chosen.captureMicrophone
                    self.preferences.recordMicrophoneDeviceID = chosen.microphoneDeviceID
                }
                self.preferences.recordHideDesktopIcons = chosen.hideDesktopIcons
                self.preferences.recordCountdownSeconds = chosen.countdownSeconds
                self.recordSetupWindow?.close()
                self.recordSetupWindow = nil
                self.launchRecording(
                    snapshot: snapshot,
                    region: target.rect,
                    pixelSize: pixelSize,
                    options: chosen,
                    previousApp: previousApp,
                    targetWindowID: target.window.windowID,
                    overrideAppName: target.appName
                )
            },
            onCancel: { [weak self] in
                self?.recordSetupWindow?.close()
                self?.recordSetupWindow = nil
            }
        )
        let win = NSWindow(contentViewController: NSHostingController(rootView: setupView))
        win.title = format == .gif ? L10n.t("录制指定窗口 (GIF)", "Record Window (GIF)") : L10n.t("录制指定窗口 (MP4)", "Record Window (MP4)")
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        AirTheme.styleWindow(win, unifiedToolbar: false, level: AirTheme.WindowPriority.popup)
        win.center()
        recordSetupWindow = win
        AirTheme.presentWindow(win, level: AirTheme.WindowPriority.popup)
    }

    private func launchRecording(
        snapshot: ScreenCapture.Snapshot,
        region: CGRect,
        pixelSize: CGSize,
        options: RecordingOptions,
        previousApp: NSRunningApplication?,
        targetWindowID: CGWindowID? = nil,
        overrideAppName: String? = nil
    ) {
        guard !isRecording && !isCapturing else { return }
        let visible = NSScreen.screens.first(where: { $0.frame == snapshot.screenFrame })?.visibleFrame ?? snapshot.screenFrame
        let sourceApp = overrideAppName ?? previousApp?.localizedName
        let beginNow: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if options.hideDesktopIcons {
                self.desktopIcons.beginRecordingHide()
            }
            do {
                let rec = try ScreenRecorder(
                    displayID: snapshot.displayID,
                    region: region,
                    screenFrame: snapshot.screenFrame,
                    visibleFrame: visible,
                    pixelSize: pixelSize,
                    options: options,
                    sourceAppName: sourceApp,
                    targetWindowID: targetWindowID
                )
                rec.onSnapshot = { [weak self] img in
                    guard let self else { return }
                    try? self.copyImageToClipboard(img)
                    _ = self.recordCaptureAsset(img, kind: .screenshot, appName: sourceApp)
                    self.showToast(L10n.t("已截取当前录制帧并复制到剪贴板", "Recording frame copied to clipboard"))
                }
                rec.onAudioStateChanged = { [weak self] in
                    self?.syncRecordingAudioFlags()
                }
                rec.onCancelled = { [weak self] in
                    self?.desktopIcons.endRecordingHide()
                    self?.recorder = nil
                    self?.isRecording = false
                    self?.isRecordingMP4 = false
                    self?.isRecordingPaused = false
                    self?.isRecordingSystemAudioOn = false
                    self?.isRecordingMicrophoneOn = false
                    self?.isRecordingMouseTrailOn = false
                }
                rec.onFinished = { [weak self] media in
                    guard let self else { return }
                    self.desktopIcons.endRecordingHide()
                    self.recorder = nil
                    self.isRecording = false
                    self.isRecordingMP4 = false
                    self.isRecordingPaused = false
                    self.isRecordingSystemAudioOn = false
                    self.isRecordingMicrophoneOn = false
                    self.isRecordingMouseTrailOn = false
                    let autoCollectedAssetID = self.autoCollectRecordedMediaIntoActiveKit(media)
                    var trackedVideoAssetID = autoCollectedAssetID
                    self.recordingStudio.open(media: media) { [weak self] url, w, h, dur, thumb, app in
                        guard let self, let store = self.libraryStore else { return }
                        let title = ImageDocument.formatFilename(template: L10n.t("拾屏录屏-{date}-{time}", "CaptureAir-Rec-{date}-{time}"), appName: app)
                        if let asset = try? store.recordVideoAsset(
                            sourceURL: url, title: title, width: w, height: h,
                            durationSeconds: dur, sourceApp: app, thumbnailImage: thumb
                        ) {
                            if let kit = self.activeProjectKit {
                                _ = try? store.addAssetToProjectKit(
                                    kitID: kit.id, assetID: asset.id, replacingAssetID: trackedVideoAssetID
                                )
                                trackedVideoAssetID = asset.id
                                self.refreshProjectKitState()
                            }
                        }
                        self.libraryWindow?.reloadIfVisible()
                    }
                }
                self.recorder = rec
                self.isRecording = true
                self.isRecordingMP4 = options.format == .mp4
                self.isRecordingPaused = false
                self.syncRecordingAudioFlags()
                previousApp?.activate()
                Task { @MainActor [weak self] in
                    do {
                        try await rec.start()
                        self?.syncRecordingAudioFlags()
                    } catch {
                        rec.cancel()
                        self?.desktopIcons.endRecordingHide()
                        self?.recorder = nil
                        self?.isRecording = false
                        self?.isRecordingMP4 = false
                        self?.isRecordingSystemAudioOn = false
                        self?.isRecordingMicrophoneOn = false
                        self?.showAlert(L10n.t("无法开始录制", "Couldn't Start Recording"), error.localizedDescription)
                    }
                }
            } catch {
                self.desktopIcons.endRecordingHide()
                self.showAlert(L10n.t("无法初始化录制", "Couldn't Initialize Recording"), error.localizedDescription)
            }
        }

        if options.countdownSeconds > 0 {
            countdownSeconds = options.countdownSeconds
            countdownTask = Task { @MainActor [weak self] in
                guard let self else { return }
                for rem in stride(from: options.countdownSeconds, through: 1, by: -1) {
                    self.countdownSeconds = rem
                    self.showCountdownHUD(seconds: rem)
                    try? await Task.sleep(for: .seconds(1))
                    if Task.isCancelled { return }
                }
                self.dismissCountdownHUD()
                self.countdownSeconds = nil
                self.countdownTask = nil
                beginNow()
            }
        } else {
            beginNow()
        }
    }

    private func handle(_ output: CaptureOutput, document: ImageDocument, scale: ExportScale, in session: CaptureSession, entry: CaptureSession.DisplayEntry) {
        do {
            switch output {
            case .copy:
                let rendered = try document.renderComposite(scale: scale)
                let png = try ImageDocument.pngData(rendered)
                try copyPNGToClipboard(png)
                finish()
                completeScreenshot(
                    rendered, png: png, document: document, alsoSave: preferences.copyAlsoSaves,
                    subtitle: L10n.t("已复制 · 拖动可发送", "Copied · Drag to share")
                )

            case .quickSave:
                let rendered = try document.renderComposite(scale: preferences.saveScale)
                let png = try ImageDocument.pngData(rendered)
                if let url = try? ScreenshotOutput.save(
                    png, in: preferences.quickSaveDirectoryURL,
                    baseName: ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: document.sourceAppName),
                    extension: "png"
                ) {
                    finish()
                    completeScreenshot(
                        rendered, png: png, document: document, savedURL: url,
                        subtitle: L10n.t("已保存 · 拖动可发送", "Saved · Drag to share")
                    )
                } else {
                    entry.canvas.show(L10n.t("无法写入预设目录，请改用另存为。", "Couldn't write to the default folder. Use Save As instead."))
                }

            case .saveAs:
                let rendered = try document.renderComposite(scale: preferences.saveScale)
                showSavePanel(
                    for: try ImageDocument.pngData(rendered),
                    image: rendered,
                    document: document,
                    appName: document.sourceAppName,
                    in: session,
                    entry: entry
                )

            case .pin:
                let rendered = try document.renderComposite(scale: .original2x)
                let point = NSEvent.mouseLocation
                _ = recordCaptureAsset(
                    rendered,
                    kind: .screenshot,
                    appName: document.sourceAppName,
                    editableDocument: document
                )
                finish()
                pins.addPin(image: rendered, scale: document.sourceScale, near: point)

            case .openEditor:
                let draftAssetID: UUID?
                if activeProjectKit != nil, let rendered = try? document.renderComposite(scale: .original2x) {
                    draftAssetID = recordCaptureAsset(
                        rendered,
                        kind: .screenshot,
                        appName: document.sourceAppName,
                        editableDocument: document
                    ).asset?.id
                } else {
                    draftAssetID = nil
                }
                finish(restorePreviousApp: false)
                openEditor(document: document, sourceAssetID: draftAssetID)

            case .recognizeText:
                let clean = try document.renderForAnalysis()
                finish(restorePreviousApp: false)
                ocrPanel.presentForImage(clean)

            case .sendToAI:
                let clean = try document.renderForAnalysis()
                finish(restorePreviousApp: false)
                aiPanel.present(image: clean)

            case .runSuperAction:
                finish(restorePreviousApp: false)
                superActions.present(with: document)

            case .copyTempPath:
                let rendered = try document.renderComposite(scale: scale)
                let png = try ImageDocument.pngData(rendered)
                let file = FileManager.default.temporaryDirectory
                    .appending(path: "capture-air-\(Int(Date().timeIntervalSince1970)).png")
                try png.write(to: file, options: .atomic)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.path, forType: .string)
                finish()
                showToast(L10n.t("已复制临时文件路径", "Copied temporary file path"))

            case .copyMarkdown:
                let rendered = try document.renderComposite(scale: preferences.saveScale)
                if let url = quickSaveImage(rendered, format: .png, appName: document.sourceAppName) {
                    let md = "![\(url.deletingPathExtension().lastPathComponent)](\(url.path))"
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(md, forType: .string)
                    finish()
                    showToast(L10n.t("已保存并复制 Markdown 引用", "Saved & copied Markdown link"))
                }
            }
        } catch {
            entry.canvas.show(error.localizedDescription)
        }
    }

    func openEditor(document: ImageDocument, title: String = L10n.t("拾屏 · 图片编辑器", "Capture Air · Image Editor"), sourceAssetID: UUID? = nil) {
        var trackedKitAssetID = sourceAssetID
        var lastPersistedVersion = -1
        weak var editorModelRef: ImageEditorModel?

        let persistEditedOutput: (CGImage) -> Void = { [weak self] img in
            guard let self else { return }
            let latestDoc = editorModelRef?.document ?? document
            let shouldRecordKit = self.activeProjectKit != nil
            let shouldRecordEditableHistory = self.preferences.historyEnabled
                && (latestDoc.hasNonDestructiveEdits || latestDoc.state.cropRect != document.state.cropRect)
                && latestDoc.version != lastPersistedVersion
            guard shouldRecordKit || shouldRecordEditableHistory else { return }
            let result = self.recordCaptureAsset(
                img,
                kind: .screenshot,
                appName: latestDoc.sourceAppName,
                replacingKitAssetID: trackedKitAssetID,
                editableDocument: latestDoc
            )
            if let newID = result.asset?.id {
                trackedKitAssetID = newID
                lastPersistedVersion = latestDoc.version
            }
        }
        let model = ImageEditorModel(
            document: document,
            defaultScale: preferences.copyScale,
            onCopyImage: { [weak self] img in
                try? self?.copyImageToClipboard(img)
                persistEditedOutput(img)
            },
            onPinImage: { [weak self] img, scale in
                self?.pins.addPin(image: img, scale: scale, near: NSEvent.mouseLocation)
            },
            onQuickSave: { [weak self] img, format, appName in
                let url = self?.quickSaveImage(img, format: format, appName: appName)
                if url != nil { persistEditedOutput(img) }
                return url
            },
            onRecognize: { [weak self] img in
                self?.ocrPanel.presentForImage(img)
            },
            onSendToAI: { [weak self] img in
                self?.aiPanel.present(image: img)
            },
            onOpenSuperActions: { [weak self] doc in
                self?.superActions.present(with: doc)
            },
            onSetBaseline: { [weak self] baseline in
                self?.diffBaseline = baseline
            },
            getBaseline: { [weak self] in
                self?.diffBaseline
            },
            resolveToolColor: { [weak self] tool in
                self?.preferences.preferredColor(for: tool) ?? tool.defaultColor
            },
            onToolColorChanged: { [weak self] tool, color in
                self?.preferences.setPreferredColor(color, for: tool)
            },
            onDidExportImage: { img in
                persistEditedOutput(img)
            }
        )
        editorModelRef = model
        editorManager.open(model: model, title: title)
    }

    private func copyImageToClipboard(_ image: CGImage) throws {
        try copyPNGToClipboard(ImageDocument.pngData(image))
    }

    private func copyPNGToClipboard(_ png: Data) throws {
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        guard clipboard.writeObjects([item]) else { throw CaptureError.unableToCopy }
        clipboardMonitor?.ignoreCurrentChangeCount()
    }

    private func copyTextToClipboard(_ text: String) {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data([1]), forType: ClipboardMonitor.internalMarkerType)
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        clipboard.writeObjects([item])
        clipboardMonitor?.ignoreCurrentChangeCount()
    }

    private func recordCaptureAsset(
        _ image: CGImage,
        kind: AssetKind,
        appName: String?,
        replacingKitAssetID: UUID? = nil,
        editableDocument: ImageDocument? = nil
    ) -> (asset: LibraryAsset?, kitItem: ProjectKitItem?) {
        guard (preferences.historyEnabled || activeProjectKit != nil), let store = libraryStore else {
            return (nil, nil)
        }
        let title = ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: appName)
        let kit = activeProjectKit
        guard let result = try? ScreenshotOutput.archive(
            image, kind: kind, title: title, appName: appName, document: editableDocument,
            store: store, kitID: kit?.id, replacingKitAssetID: replacingKitAssetID
        ) else {
            return (nil, nil)
        }
        if kit != nil {
            refreshProjectKitState()
        }
        libraryWindow?.reloadIfVisible()
        return (result.asset, result.kitItem)
    }

    private func completeScreenshot(
        _ image: CGImage, png: Data, document: ImageDocument?, savedURL: URL? = nil,
        alsoSave: Bool = false, subtitle: String? = nil
    ) {
        let store = libraryStore
        let kit = activeProjectKit
        let shouldArchive = preferences.historyEnabled || kit != nil
        let showOverlay = preferences.quickOverlayEnabled && subtitle != nil
        let directory = alsoSave ? preferences.quickSaveDirectoryURL : nil
        let appName = document?.sourceAppName
        let title = ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: appName)

        guard shouldArchive || showOverlay || directory != nil else {
            if let subtitle { showToast("\(subtitle)（\(image.width) × \(image.height) px）") }
            return
        }

        screenshotArchiveQueue.async { [weak self] in
            var archive: ScreenshotOutput.Archive?
            var warning: String?
            var outputURL = savedURL
            if let directory {
                do {
                    outputURL = try ScreenshotOutput.save(png, in: directory, baseName: title, extension: "png")
                } catch {
                    warning = L10n.t("已复制截图，自动保存失败。", "Screenshot copied, but automatic saving failed.")
                }
            }
            if shouldArchive, let store {
                do {
                    archive = try ScreenshotOutput.archive(
                        image, kind: .screenshot, title: title, appName: appName,
                        document: document, png: png, store: store, kitID: kit?.id
                    )
                } catch {
                    warning = L10n.t("成品已交付，写入截图历史失败。", "Screenshot delivered, but saving to History failed.")
                }
            }

            if showOverlay, outputURL == nil {
                if let asset = archive?.asset, let store, FileManager.default.fileExists(atPath: store.assetURL(for: asset).path) {
                    outputURL = store.assetURL(for: asset)
                } else {
                    let url = FileManager.default.temporaryDirectory.appending(path: "capture-air-drag-\(UUID()).png")
                    if (try? png.write(to: url, options: .atomic)) != nil { outputURL = url }
                }
            }
            let result = archive
            let dragURL = outputURL
            let status = warning ?? archive?.warning
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if result != nil {
                    if kit != nil { self.refreshProjectKitState() }
                    self.libraryWindow?.reloadIfVisible()
                }
                if showOverlay, let subtitle, let dragURL, let document {
                    self.presentQuickOverlayIfEnabled(
                        image: image, document: document, dragURL: dragURL,
                        asset: result?.asset, kit: kit, kitItem: result?.kitItem, subtitle: subtitle
                    )
                } else if let subtitle, status == nil {
                    self.showToast("\(subtitle)（\(image.width) × \(image.height) px）")
                }
                if let status { self.showToast(status) }
            }
        }
    }

    private func autoCollectRecordedMediaIntoActiveKit(_ media: RecordedMedia) -> UUID? {
        guard let kit = activeProjectKit, let store = libraryStore else { return nil }
        switch media.payload {
        case .mp4(let url, let duration, let width, let height, _, _):
            let title = ImageDocument.formatFilename(template: L10n.t("拾屏录屏-{date}-{time}", "CaptureAir-Rec-{date}-{time}"), appName: media.sourceAppName)
            guard let asset = try? store.recordVideoAsset(
                sourceURL: url, title: title, width: width, height: height,
                durationSeconds: duration, sourceApp: media.sourceAppName, thumbnailImage: media.thumbnail
            ) else { return nil }
            _ = try? store.addAssetToProjectKit(kitID: kit.id, assetID: asset.id)
            refreshProjectKitState()
            libraryWindow?.reloadIfVisible()
            showToast(L10n.t("录屏已自动归入「\(kit.name)」", "Recording added to \"\(kit.name)\""))
            return asset.id

        case .gif(let frames, let width, let height):
            guard !frames.isEmpty else { return nil }
            let kitID = kit.id
            let kitName = kit.name
            let appName = media.sourceAppName
            let thumb = media.thumbnail
            let title = ImageDocument.formatFilename(template: L10n.t("拾屏动图-{date}-{time}", "CaptureAir-GIF-{date}-{time}"), appName: appName)
            Task.detached(priority: .utility) { [weak self] in
                let tmp = FileManager.default.temporaryDirectory.appending(path: "capture-air-kit-\(UUID().uuidString).gif")
                defer { try? FileManager.default.removeItem(at: tmp) }
                do {
                    try MediaExporter.exportGIF(frames: frames, maxLongEdge: 960, loopCount: 0, to: tmp)
                    let asset = try store.recordVideoAsset(
                        sourceURL: tmp, title: title, width: width, height: height,
                        durationSeconds: Double(frames.count) / 10.0, sourceApp: appName, thumbnailImage: thumb
                    )
                    try store.addAssetToProjectKit(kitID: kitID, assetID: asset.id)
                } catch { return }
                await MainActor.run { [weak self] in
                    self?.refreshProjectKitState()
                    self?.libraryWindow?.reloadIfVisible()
                    self?.showToast(L10n.t("GIF 已自动归入「\(kitName)」", "GIF added to \"\(kitName)\""))
                }
            }
            return nil
        }
    }

    func flushScreenshotArchive() {
        screenshotArchiveQueue.sync {}
    }

    private func presentQuickOverlayIfEnabled(
        image: CGImage,
        document: ImageDocument,
        dragURL: URL,
        asset: LibraryAsset?,
        kit: ProjectKit?,
        kitItem: ProjectKitItem? = nil,
        subtitle: String
    ) {
        guard preferences.quickOverlayEnabled else {
            showToast(L10n.t("\(subtitle)（\(image.width) × \(image.height) px）", "\(subtitle) (\(image.width) × \(image.height) px)"))
            return
        }
        let kitContext: QuickOverlayKitContext? = {
            guard let kit, let kitItem, let store = libraryStore else { return nil }
            let position = max(1, kitItem.sortOrder)
            return QuickOverlayKitContext(
                kitName: kit.name,
                position: position,
                onSaveLabel: { [weak self] newLabel in
                    try? store.updateProjectKitItem(id: kitItem.id, label: newLabel, note: kitItem.note)
                    self?.libraryWindow?.reloadIfVisible()
                    var updatedItem = kitItem
                    updatedItem.label = newLabel
                    return ProjectKitExporter.formatFilename(kit: kit, item: updatedItem, position: position)
                }
            )
        }()

        quickOverlay.present(
            image: image,
            fileURL: dragURL,
            subtitle: subtitle,
            kitContext: kitContext,
            onEdit: { [weak self] in self?.openEditor(document: document, sourceAssetID: asset?.id) },
            onPin: { [weak self] in self?.pins.addPin(image: image, scale: document.sourceScale, near: NSEvent.mouseLocation) },
            onStash: { [weak self] in
                guard let self, let store = self.libraryStore else { return }
                let targetAsset = asset ?? (try? store.recordImageAsset(
                    image: image, kind: .screenshot,
                    title: ImageDocument.formatFilename(template: self.preferences.filenameTemplate, appName: document.sourceAppName),
                    sourceApp: document.sourceAppName
                ))
                if let targetAsset {
                    _ = try? store.stashAsset(targetAsset)
                    self.libraryWindow?.reloadIfVisible()
                    self.showToast(L10n.t("已收纳到晾衣架", "Added to Stash"))
                }
            },
            onOCR: { [weak self] in
                self?.ocrPanel.presentForImage(image) { text in
                    if let asset, let store = self?.libraryStore {
                        try? store.updateAssetOCR(id: asset.id, text: text)
                        self?.libraryWindow?.reloadIfVisible()
                    }
                }
            }
        )
    }

    @discardableResult
    private func quickSaveImage(_ image: CGImage, format: ExportFormat, appName: String?) -> URL? {
        guard let data = try? ImageDocument.encode(image, format: format) else { return nil }
        return try? ScreenshotOutput.save(
            data, in: preferences.quickSaveDirectoryURL,
            baseName: ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: appName),
            extension: format.fileExtension
        )
    }

    private func showSavePanel(for png: Data, image: CGImage, document: ImageDocument? = nil, appName: String?, in session: CaptureSession, entry: CaptureSession.DisplayEntry) {
        guard session.savePanel == nil else { return }
        let panel = NSSavePanel()
        panel.title = L10n.t("保存截图", "Save Screenshot")
        panel.nameFieldStringValue = ImageDocument.formatFilename(template: preferences.filenameTemplate, appName: appName)
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        session.savePanel = panel
        session.orderOutAll()
        AirTheme.presentDialog(panel) { [weak self, weak session] result in
            guard let self, let session, self.session === session else { return }
            defer { session.savePanel = nil }

            if result == .OK, let url = panel.url {
                do {
                    try png.write(to: url, options: .atomic)
                    session.savePanel = nil
                    self.finish()
                    self.completeScreenshot(image, png: png, document: document, savedURL: url)
                    self.showToast(L10n.t("已保存到 \(url.lastPathComponent)", "Saved to \(url.lastPathComponent)"))
                    return
                } catch {
                    entry.canvas.show(L10n.t("保存失败。\(error.localizedDescription)", "Save failed. \(error.localizedDescription)"))
                }
            }
            session.present()
        }
    }

    private func finish(restorePreviousApp: Bool = true) {
        let current = session
        session = nil
        scrolling?.cancel()
        scrolling = nil
        isScrolling = false
        isCapturing = false
        current?.savePanel?.cancel(nil)
        current?.orderOutAll()
        ImageDocument.clearEffectCache()
        if restorePreviousApp && NSApp.isActive {
            current?.previousApp?.activate()
        }
    }

    // MARK: - HUDs & Permissions

    private func showCountdownHUD(seconds: Int) {
        let screen = currentMouseScreen() ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let size = CGSize(width: 224, height: 56)
        let rect = CGRect(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 44, width: size.width, height: size.height)

        let panel = countdownPanel ?? {
            let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.level = AirTheme.WindowPriority.hud
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            countdownPanel = p
            return p
        }()
        panel.setFrame(rect, display: true)
        panel.contentView = NSHostingView(rootView:
            AirFloatingChrome(cornerRadius: 24, padding: 10) {
                HStack(spacing: 10) {
                    AirLiveDot(color: AirTheme.glacialBlue, pulsing: true)
                    Text(L10n.t("\(seconds) 秒后截图…", "Capturing in \(seconds)s…"))
                        .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                }
                .padding(.horizontal, 8)
            }
        )
        panel.orderFrontRegardless()
    }

    private func dismissCountdownHUD() {
        countdownPanel?.orderOut(nil)
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        let screen = currentMouseScreen() ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let view = NSHostingView(rootView:
            AirFloatingChrome(cornerRadius: 22, padding: 9) {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AirTheme.glacialBlue)
                        .font(.system(size: 13))
                    Text(message)
                        .font(.system(size: 12.5, weight: .medium))
                }
                .padding(.horizontal, 8)
            }
        )
        let size = view.fittingSize
        let rect = CGRect(x: visible.midX - size.width / 2, y: visible.minY + 64, width: size.width, height: size.height)
        let panel = toastPanel ?? {
            let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.level = AirTheme.WindowPriority.hud
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            toastPanel = p
            return p
        }()
        panel.setFrame(rect, display: true)
        panel.contentView = view
        panel.orderFrontRegardless()

        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard let self, !Task.isCancelled else { return }
            self.toastPanel?.orderOut(nil)
        }
    }

    private func currentMouseScreen() -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
    }

    private func displayKey(for screen: NSScreen) -> String? {
        guard let id = ScreenCapture.displayID(for: screen) else { return nil }
        return ScreenCapture.displayUUID(for: id) ?? "\(id)"
    }

    private func checkPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        if !requestedPermission {
            requestedPermission = true
            // Trigger the native macOS consent prompt once without stacking a duplicate modal alert.
            if CGRequestScreenCaptureAccess() { return true }
            showToast(L10n.t("请在系统弹窗中允许「拾屏」屏幕录制权限", "Allow Screen Recording for Capture Air in the system prompt"))
            return false
        }
        let alert = NSAlert()
        alert.messageText = L10n.t("拾屏需要屏幕录制权限", "Capture Air Needs Screen Recording Access")
        alert.informativeText = L10n.t("请在系统设置的「隐私与安全性」中允许拾屏录制屏幕。授权后重新发起截图，若系统提示退出，请重新打开拾屏。", "Enable Capture Air in System Settings > Privacy & Security > Screen Recording, then relaunch if macOS prompts you.")
        alert.addButton(withTitle: L10n.t("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.t("稍后", "Later"))
        if AirTheme.runAlert(alert) == .alertFirstButtonReturn { openPermissionSettings() }
        return false
    }

    private func showAlert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L10n.t("好", "OK"))
        AirTheme.runAlert(alert)
    }
}
