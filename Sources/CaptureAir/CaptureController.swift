import AppKit
import CaptureAirCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class CaptureController: NSObject {
    let preferences = AppPreferences()
    let shortcuts = Shortcuts()
    let pins = PinManager()
    let ocrPanel = OCRPanelController()
    let whiteboard = PresentationWhiteboard()
    let liveMirror = LiveMirrorSession()
    let aiPanel = AIPanelController()
    let superActions = SuperActionsWindowController()
    let onboarding = OnboardingWindowController()
    let desktopIcons = DesktopIconManager()
    let feedback = CaptureFeedback()
    @ObservationIgnored private(set) lazy var recording = RecordingCaptureWorkflow(
        preferences: preferences, desktopIcons: desktopIcons, feedback: feedback
    )

    private let scrolling = ScrollingCaptureWorkflow()

    @ObservationIgnored private lazy var pasteboard = CapturePasteboard(clipboardMonitor: clipboardMonitor)
    @ObservationIgnored private lazy var archive = CaptureAssetArchive(
        store: libraryStore, preferences: preferences, feedback: feedback,
        currentKit: { [weak self] in self?.activeProjectKit },
        onKitChanged: { [weak self] in self?.refreshProjectKitState() },
        onArchiveChanged: { [weak self] in self?.libraryWindow?.reloadIfVisible() }
    )
    @ObservationIgnored private lazy var editor = CaptureEditorDelivery(
        preferences: preferences, archive: archive, pasteboard: pasteboard, pins: pins,
        ocrPanel: ocrPanel, aiPanel: aiPanel, superActions: superActions
    )
    @ObservationIgnored private lazy var delivery = CaptureOutputDelivery(
        preferences: preferences, archive: archive, pasteboard: pasteboard, pins: pins,
        ocrPanel: ocrPanel, editor: editor, aiPanel: aiPanel, superActions: superActions, feedback: feedback
    )
    @ObservationIgnored let libraryStore: LibraryStore?
    @ObservationIgnored let clipboardMonitor: ClipboardMonitor?
    @ObservationIgnored private var libraryWindow: LibraryWindowController?
    @ObservationIgnored private var clipboardFloating: ClipboardFloatingController?

    private(set) var isCapturing = false
    private(set) var isWhiteboardActive = false
    private(set) var isMirrorActive = false
    var isScrolling: Bool { scrolling.isActive }
    private(set) var activeProjectKit: ProjectKit?
    private(set) var recentProjectKits: [ProjectKit] = []

    @ObservationIgnored private var session: CaptureSession?
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var settingsWindow: NSWindow?
    @ObservationIgnored private var requestedPermission = false

    override init() {
        let store = try? LibraryStore(reconcileOnInit: false)
        self.libraryStore = store
        self.clipboardMonitor = store.map { ClipboardMonitor(store: $0) }
        super.init()
        recording.canStart = { [weak self] in self?.isCapturing == false }
        recording.onError = { [weak self] title, message in self?.showAlert(title, message) }
        recording.onFinished = { [weak self] media in self?.delivery.presentRecording(media) }
        recording.onSnapshot = { [weak self] image, sourceApp in
            guard let self else { return }
            try? pasteboard.copyImageToClipboard(image)
            _ = archive.recordCaptureAsset(image, kind: .screenshot, appName: sourceApp)
            showToast(L10n.t("已截取当前录制帧并复制到剪贴板", "Recording frame copied to clipboard"))
        }

        if let store {
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .seconds(1.5))
                store.reconcileStorage()
            }
        }

        if let store, let monitor = clipboardMonitor {
            monitor.skipSensitiveTypes = preferences.skipSensitiveClipboard
            let vm = LibraryViewModel(store: store, preferences: preferences, clipboardMonitor: monitor)
            vm.onCopyImage = { [weak self] img in try? self?.pasteboard.copyImageToClipboard(img) }
            vm.onCopyText = { [weak self] text in self?.pasteboard.copyTextToClipboard(text) }
            vm.onOpenEditor = { [weak self] img, scale, app in
                self?.editor.openEditor(document: ImageDocument(sourceImage: img, sourceScale: scale, sourceAppName: app))
            }
            vm.onOpenEditableDocument = { [weak self] doc, assetID in
                self?.editor.openEditor(document: doc, title: L10n.t("拾屏 · 复改标注", "Capture Air · Re-edit Annotations"), sourceAssetID: assetID)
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
            floating.model.onCopyImage = { [weak self] img in try? self?.pasteboard.copyImageToClipboard(img) }
            floating.model.onCopyText = { [weak self] text in self?.pasteboard.copyTextToClipboard(text) }
            floating.model.onOpenEditor = { [weak self] img, scale, app in
                self?.editor.openEditor(document: ImageDocument(sourceImage: img, sourceScale: scale, sourceAppName: app))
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
            self?.editor.openEditor(document: ImageDocument(sourceImage: image, sourceScale: scale))
        }
        pins.onRecognize = { [weak self] image in
            self?.ocrPanel.presentForImage(image)
        }

        whiteboard.onSnapshot = { [weak self] image, scale in
            guard let self else { return }
            let wbName = L10n.t("演示画板", "Whiteboard")
            let recorded = self.archive.recordCaptureAsset(image, kind: .screenshot, appName: wbName)
            self.editor.openEditor(
                document: ImageDocument(sourceImage: image, sourceScale: scale, sourceAppName: wbName),
                sourceAssetID: recorded.asset?.id
            )
        }
        whiteboard.onClosed = { [weak self] in
            self?.isWhiteboardActive = false
        }

        liveMirror.onSnapshot = { [weak self] image in
            guard let self else { return }
            try? self.pasteboard.copyImageToClipboard(image)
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
            copyImage: { [weak self] img in try self?.pasteboard.copyImageToClipboard(img) },
            copyText: { [weak self] text in self?.pasteboard.copyTextToClipboard(text) },
            saveImage: { [weak self] img, app in
                guard let self, let url = self.editor.quickSaveImage(img, format: .png, appName: app) else {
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
        guard !isCapturing && !(isContinuousMode && (recording.isActive || isMirrorActive)) else { return }
        if recording.isActive && !isContinuousMode { return }
        cancelDelay()
        guard let screen = NSScreen.captureMouseScreen else { return }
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

            let reusedRecording = initialSelection != nil && (mode == .recordRegion || mode == .recordGIF)
            if mode == .recordFullScreen || reusedRecording {
                do {
                    let snapshot = try await ScreenCapture.snapshot(on: screen, includeWindows: false)
                    try Task.checkCancellation()
                    let screenBounds = CGRect(origin: .zero, size: snapshot.screenFrame.size)
                    let region = initialSelection?.intersection(screenBounds) ?? screenBounds
                    isCapturing = false
                    request = nil
                    guard region.width >= 64, region.height >= 64 else {
                        showToast(L10n.t("上次选区已超出显示范围或小于 64 × 64 点，请重新框选。", "The last area is outside the display or smaller than 64 × 64 pt. Select a new area."))
                        return
                    }
                    recording.presentRegionSetup(snapshot: snapshot, region: region, format: mode == .recordGIF ? .gif : .mp4, previousApp: previousApp)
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
        feedback.startCountdown(seconds: seconds) { [weak self] in self?.start(mode) }
    }

    func cancelDelay() { feedback.cancelCountdown() }

    func startReuseLastSelection() {
        startUsingLastSelection(.region)
    }

    func recordLastSelection(format: RecordingFormat) {
        startUsingLastSelection(format == .gif ? .recordGIF : .recordRegion)
    }

    private func startUsingLastSelection(_ mode: CaptureMode) {
        guard let screen = NSScreen.captureMouseScreen,
              let rect = lastSelection(on: screen) else {
            showToast(L10n.t("当前显示器暂无上次选区记录", "No previous area saved for this display"))
            return
        }
        start(mode, initialSelection: rect)
    }

    func canReuseLastSelection(forRecording: Bool = false) -> Bool {
        guard let screen = NSScreen.captureMouseScreen, let rect = lastSelection(on: screen) else { return false }
        let minimum: CGFloat = forRecording ? 64 : 6
        return rect.width >= minimum && rect.height >= minimum
    }

    private func lastSelection(on screen: NSScreen) -> CGRect? {
        guard let key = displayKey(for: screen) else { return nil }
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        return preferences.lastSelection(for: key)?.intersection(bounds)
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
                self.editor.openEditor(document: doc, title: "\(L10n.appName) · \(url.lastPathComponent)")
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
        if scrolling.hasFrames {
            completeScroll()
        } else if recording.isActive {
            recording.stopAndDeliver()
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
            pins.addPin(image: cg, scale: NSScreen.captureMouseScreen?.backingScaleFactor ?? 2.0, near: NSEvent.mouseLocation)
            showToast(L10n.t("已将剪贴板图片置顶为贴图", "Pinned image from clipboard"))
            return
        }
        if let tiff = pb.data(forType: .tiff),
           let ns = NSImage(data: tiff),
           let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            pins.addPin(image: cg, scale: NSScreen.captureMouseScreen?.backingScaleFactor ?? 2.0, near: NSEvent.mouseLocation)
            showToast(L10n.t("已将剪贴板图片置顶为贴图", "Pinned image from clipboard"))
            return
        }
        if let store = libraryStore,
           let latestImgEntry = (try? store.fetchClipboardEntries(limit: 30))?.first(where: { $0.kind == .image }),
           let url = store.clipboardFileURL(for: latestImgEntry),
           let cg = try? ImageDocument.loadNormalizedImage(from: url) {
            pins.addPin(image: cg, scale: NSScreen.captureMouseScreen?.backingScaleFactor ?? 2.0, near: NSEvent.mouseLocation)
            showToast(L10n.t("已将最近剪贴板图片置顶为贴图", "Pinned recent clipboard image"))
            return
        }
        showToast(L10n.t("剪贴板中暂无可置顶的图片", "No image found in clipboard to pin"))
    }

    func handleWhiteboardHotkey() {
        if isWhiteboardActive {
            whiteboard.toggleClickThrough()
        } else if let screen = NSScreen.captureMouseScreen {
            whiteboard.start(on: screen)
            isWhiteboardActive = true
        }
    }

    func toggleWhiteboard() {
        if isWhiteboardActive {
            whiteboard.stop()
            isWhiteboardActive = false
        } else if let screen = NSScreen.captureMouseScreen {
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
        session.onCrossDisplaySelection = { [weak self, weak session] globalRect, isOCR, isSilentOCR in
            guard let self, let session, self.session === session else { return false }
            completeCrossScreenCapture(globalRect: globalRect, isOCR: isOCR, isSilentOCR: isSilentOCR, in: session)
            return true
        }
        for entry in session.entries {
            let canvas = entry.canvas
            let snapshot = entry.snapshot

            canvas.onCancel = { [weak self] in self?.finish() }
            canvas.onScrollRegion = { [weak self, weak session, weak entry] region in
                guard let self, let session, let entry, self.session === session else { return }
                self.scrolling.start(
                    in: session, entry: entry, region: region,
                    onFinish: { [weak self] in self?.completeScroll() },
                    onCancel: { [weak self] in self?.finish() }
                )
            }
            canvas.onRecordRegion = { [weak self, weak session] region, format in
                guard let self, let session, self.session === session else { return }
                let previousApp = session.previousApp
                let key = ScreenCapture.displayUUID(for: snapshot.displayID) ?? "\(snapshot.displayID)"
                self.preferences.recordSelection(region, for: key)
                self.finish(restorePreviousApp: false)
                self.recording.presentRegionSetup(snapshot: snapshot, region: region, format: format, previousApp: previousApp)
            }
            canvas.onRecordWindow = { [weak self, weak session] target, format in
                guard let self, let session, self.session === session else { return }
                let previousApp = session.previousApp
                self.finish(restorePreviousApp: false)
                self.recording.presentWindowSetup(snapshot: snapshot, target: target, format: format, previousApp: previousApp)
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
            canvas.onOutput = { [weak self, weak session, weak entry] output, document, scale, region in
                guard let self, let session, let entry, self.session === session else { return }
                if let region {
                    let key = snapshot.displayUUID ?? "\(snapshot.displayID)"
                    self.preferences.recordSelection(region, for: key)
                }
                self.delivery.handle(
                    output, document: document, scale: scale, in: session, entry: entry,
                    isCurrent: { [weak self] in self?.session === $0 },
                    finish: { [weak self] in self?.finish(restorePreviousApp: $0) }
                )
            }
            canvas.onWindow = { [weak self, weak session, weak canvas] target in
                Task { @MainActor in
                    guard let self, let session, let canvas, self.session === session else { return }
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
                if let screen = NSScreen.screens.first(where: { $0.frame == screenFrame }) ?? NSScreen.captureMouseScreen {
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
                        self.pasteboard.copyTextToClipboard(trimmed)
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
                    self.pasteboard.copyTextToClipboard(trimmed)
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
        try? pasteboard.copyImageToClipboard(composed.image)
        let recorded = archive.recordCaptureAsset(composed.image, kind: .screenshot, appName: appName)
        finish(restorePreviousApp: false)
        editor.openEditor(
            document: doc,
            title: L10n.t("拾屏 · 跨屏拼接（\(composed.displayCount) 屏 · \(composed.image.width) × \(composed.image.height) px）", "Capture Air · Cross-Display (\(composed.displayCount) displays · \(composed.image.width) × \(composed.image.height) px)"),
            sourceAssetID: recorded.asset?.id
        )
        showToast(L10n.t("已跨 \(composed.displayCount) 屏拼接并复制 · 已在编辑器打开", "Stitched \(composed.displayCount) displays, copied & opened in Editor"))
    }

    private func completeScroll() {
        guard let current = session else { return }
        let appName = current.previousApp?.localizedName
        let appVersion = current.previousApp?.bundleURL
            .flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }
        scrolling.complete { [weak self, weak current] image, scale in
            guard let self, let current, self.session === current else { return }
            finish(restorePreviousApp: false)
            let doc = ImageDocument(
                sourceImage: image, sourceScale: scale,
                sourceAppName: appName, sourceAppVersion: appVersion
            )
            let recorded = archive.recordCaptureAsset(image, kind: .scrolling, appName: appName)
            editor.openEditor(
                document: doc,
                title: L10n.t("拾屏 · 滚动长截图（\(image.width) × \(image.height) px）", "Capture Air · Scrolling Capture (\(image.width) × \(image.height) px)"),
                sourceAssetID: recorded.asset?.id
            )
        }
    }

    func flushScreenshotArchive() {
        delivery.flushScreenshotArchive()
    }

    private func finish(restorePreviousApp: Bool = true) {
        let current = session
        session = nil
        scrolling.cancel()
        isCapturing = false
        current?.savePanel?.cancel(nil)
        current?.orderOutAll()
        ImageDocument.clearEffectCache()
        if restorePreviousApp && NSApp.isActive {
            current?.previousApp?.activate()
        }
    }

    // MARK: - Permissions

    func showToast(_ message: String) { feedback.showToast(message) }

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
