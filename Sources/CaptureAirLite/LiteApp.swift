import AppKit
import AVFoundation
import CaptureAirCore
import Carbon
import os
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

enum Action: Int {
    case area = 1, window, full, scroll, ocr, record, recordWindow, recordFull
    case finishScroll, finishPartial, cancelScroll, stopRecord, saveImages, systemAudio, microphone, showMovies, quit, toggleScrollPreview, reviewImages

    var title: String {
        switch self {
        case .area: L10n.t("区域截图", "Capture Area")
        case .window: L10n.t("窗口截图", "Capture Window")
        case .full: L10n.t("全屏截图", "Capture Display")
        case .scroll: L10n.t("滚动长截图", "Scrolling Capture")
        case .ocr: L10n.t("文字识别并复制", "Copy Text with OCR")
        case .record: L10n.t("录制区域", "Record Area")
        case .recordWindow: L10n.t("录制窗口", "Record Window")
        case .recordFull: L10n.t("录制全屏", "Record Display")
        case .finishScroll: L10n.t("完成长截图", "Finish Scrolling Capture")
        case .finishPartial: L10n.t("仅保留已拼接部分", "Keep Stitched Portion")
        case .cancelScroll: L10n.t("取消长截图", "Cancel Scrolling Capture")
        case .stopRecord: L10n.t("停止录屏", "Stop Recording")
        case .saveImages: L10n.t("截图时选择保存位置", "Ask Where to Save Screenshots")
        case .systemAudio: L10n.t("录制系统声音", "Record System Audio")
        case .microphone: L10n.t("录制麦克风", "Record Microphone")
        case .showMovies: L10n.t("打开录屏文件夹", "Open Recordings Folder")
        case .toggleScrollPreview: L10n.t("显示长图预览", "Show Long Capture Preview")
        case .reviewImages: L10n.t("截图后打开编辑", "Review After Capture")
        case .quit: L10n.t("退出拾屏 Lite", "Quit Capture Air Lite")
        }
    }

    var isRecording: Bool { [.record, .recordWindow, .recordFull].contains(self) }
    var isWindow: Bool { self == .window || self == .recordWindow }
}

@main
@MainActor
final class LiteApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let signposts = OSSignposter(subsystem: "com.captureair.lite", category: "Interaction")
    private let defaults = UserDefaults.standard
    private var statusItem: NSStatusItem!
    private var hotkeys: Hotkeys?
    private var selection: SelectionPanel?
    private var scrolling: LongCapture?
    private var scrollID: UUID?
    private var progress: ScrollProgress?
    private var previewState: LongPreviewState?
    private var scrollPlacement: ScrollPanelPlacement?
    private var scrollPreviewWindow: ResultWindow?
    private var resultWindows: [ResultWindow] = []
    private var reviewsImages: Bool { defaults.object(forKey: "reviewImages") as? Bool ?? true }
    private var stopRecording: (() async -> Void)?
    private var busy = false
    private var requestedScreenAccess = false
    private static let shortcuts: [(Action, Int, String)] = [
        (.area, kVK_ANSI_A, "A"), (.window, kVK_ANSI_W, "W"), (.full, kVK_ANSI_F, "F"),
        (.scroll, kVK_ANSI_L, "L"), (.ocr, kVK_ANSI_O, "O"), (.record, kVK_ANSI_R, "R")
    ]

    static func main() {
        let app = NSApplication.shared
        let delegate = LiteApp()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        refreshStatus()
        hotkeys = Hotkeys(bindings: Self.shortcuts.map { ($0.0.rawValue, $0.1) }) { [weak self] raw in
            guard let self, let action = Action(rawValue: raw) else { return }
            switch action {
            case .record where self.stopRecording != nil: self.perform(.stopRecord)
            case .scroll where self.scrolling != nil: self.perform(.finishScroll)
            default: self.perform(action)
            }
        }
        signposts.emitEvent("Ready")
    }

    func applicationWillTerminate(_ notification: Notification) { hotkeys?.stop() }
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if let selection { selection.close(); self.selection = nil; busy = false }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if stopRecording != nil {
            if !busy { perform(.stopRecord) }
            return .terminateCancel
        }
        return .terminateNow
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if stopRecording != nil {
            add(.stopRecord, to: menu, shortcut: .record)
        } else if scrolling != nil {
            if let progress {
                let status = NSMenuItem(title: progress.status, action: nil, keyEquivalent: "")
                menu.addItem(status)
            }
            if let progress, progress.frames > 0 {
                add(.finishScroll, to: menu, shortcut: .scroll)
                if [.overlapLost, .interrupted, .limit, .storageFailure].contains(progress.phase) {
                    add(.finishPartial, to: menu)
                }
            }
            add(.toggleScrollPreview, to: menu, checked: scrollPreviewWindow != nil)
            add(.cancelScroll, to: menu)
        } else {
            for action in [Action.area, .window, .full, .scroll, .ocr] { add(action, to: menu) }
            menu.addItem(.separator())
            for action in [Action.record, .recordWindow, .recordFull] { add(action, to: menu) }
            menu.addItem(.separator())
            add(.reviewImages, to: menu, checked: reviewsImages)
            add(.saveImages, to: menu, checked: defaults.bool(forKey: "saveImages"))
            if #available(macOS 15, *) {
                add(.systemAudio, to: menu, checked: defaults.bool(forKey: "systemAudio"))
                add(.microphone, to: menu, checked: defaults.bool(forKey: "microphone"))
            }
            add(.showMovies, to: menu)
        }
        menu.addItem(.separator())
        add(.quit, to: menu)
    }

    private func add(_ action: Action, to menu: NSMenu, shortcut: Action? = nil, checked: Bool = false) {
        let registered = hotkeys?.registeredIDs.contains((shortcut ?? action).rawValue) == true
        let key = registered ? Self.shortcuts.first { $0.0 == (shortcut ?? action) }?.2.lowercased() ?? "" : ""
        let item = NSMenuItem(title: action.title, action: #selector(choose(_:)), keyEquivalent: key)
        item.keyEquivalentModifierMask = [.control, .option]
        item.target = self
        item.tag = action.rawValue
        item.state = checked ? .on : .off
        menu.addItem(item)
    }

    @objc private func choose(_ item: NSMenuItem) {
        if let action = Action(rawValue: item.tag) { perform(action) }
    }

    private func perform(_ action: Action) {
        if action == .quit { NSApp.terminate(nil); return }
        guard !busy else { return }

        switch action {
        case .stopRecord:
            guard let stopRecording else { return }
            busy = true
            Task { await stopRecording() }
        case .finishScroll, .finishPartial, .cancelScroll:
            guard let scrolling, action == .cancelScroll || (progress?.frames ?? 0) > 0 else { return }
            busy = true
            previewState?.isFinishing = true
            Task {
                defer {
                    previewState?.isFinishing = false
                    busy = false
                }
                do {
                    if action == .cancelScroll {
                        await scrolling.cancel()
                        clearScroll()
                    } else {
                        let image = try await scrolling.finish(allowPartial: action == .finishPartial)
                        clearScroll()
                        try await handleCapturedImage(image)
                    }
                } catch ScrollFrameCollector.FinishError.tailNotCaptured {
                    let alert = NSAlert()
                    alert.messageText = L10n.t("长图还有未拼接的内容", "Some content has not been stitched")
                    alert.informativeText = L10n.t("回到已拼接的边缘继续滚动，或从菜单保留已拼接部分。",
                                                   "Scroll back to a stitched edge, or keep the stitched portion from the menu.")
                    NSApp.activate()
                    alert.runModal()
                } catch {
                    show(error.localizedDescription)
                }
            }
        case .toggleScrollPreview:
            if let scrollPreviewWindow { scrollPreviewWindow.close() }
            else if let scrollPlacement { showLongPreview(at: scrollPlacement.previewOnRequest) }
        case .reviewImages:
            defaults.set(!reviewsImages, forKey: "reviewImages")
        case .saveImages, .systemAudio, .microphone:
            let key = action == .saveImages ? "saveImages" : action == .systemAudio ? "systemAudio" : "microphone"
            defaults.set(!defaults.bool(forKey: key), forKey: key)
        case .showMovies:
            do {
                let folder = URL.moviesDirectory.appending(path: "Capture Air Lite", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(folder)
            } catch { show(error.localizedDescription) }
        default:
            guard scrolling == nil, stopRecording == nil else { return }
            if action.isRecording {
                guard #available(macOS 15, *) else {
                    show(L10n.t("Lite 录屏需要 macOS 15 或更新版本。", "Lite recording requires macOS 15 or later."))
                    return
                }
            }
            guard ensureScreenAccess() else { return }
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
            busy = true
            let timing = signposts.beginInterval("Invoke to selection")
            Task { await begin(action, screen: screen, timing: timing) }
        }
    }

    private func ensureScreenAccess() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        if !requestedScreenAccess {
            requestedScreenAccess = true
            // TCC can display its own prompt after this call returns.
            return CGRequestScreenCaptureAccess()
        }
        let alert = NSAlert()
        alert.messageText = L10n.t("拾屏 Lite 需要屏幕录制权限", "Capture Air Lite Needs Screen Recording Access")
        alert.informativeText = L10n.t("在「隐私与安全性」中允许拾屏 Lite 录制屏幕。若系统提示退出，请重新打开应用。",
                                      "Allow screen recording for Capture Air Lite in Privacy & Security. Reopen the app if macOS asks you to quit.")
        alert.addButton(withTitle: L10n.t("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.t("稍后", "Later"))
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        return false
    }

    private func begin(_ action: Action, screen: NSScreen, timing: OSSignpostIntervalState,
                       cached: ScreenCapture.Snapshot? = nil, from panel: SelectionPanel? = nil) async {
        let snapshot: ScreenCapture.Snapshot?
        do {
            switch action {
            case .area, .ocr, .full:
                if let cached { snapshot = cached }
                else { snapshot = try await ScreenCapture.snapshot(on: screen, includeWindows: false, includeCursor: false) }
            case .window, .recordWindow:
                if let cached, !cached.windows.isEmpty { snapshot = cached }
                else { snapshot = try await ScreenCapture.snapshot(on: screen, includeWindows: true, includeCursor: false) }
            default:
                snapshot = nil
            }
        } catch {
            signposts.endInterval("Invoke to selection", timing)
            if let panel, panel !== selection { return }
            closeSelection()
            busy = false
            show(error.localizedDescription)
            return
        }
        if let panel, panel !== selection {
            signposts.endInterval("Invoke to selection", timing)
            return
        }
        let wholeScreen = CGRect(origin: .zero, size: screen.frame.size)
        if action == .full || action == .recordFull {
            closeSelection()
            signposts.endInterval("Invoke to selection", timing)
            await complete(action, screen: screen, snapshot: snapshot, area: wholeScreen, window: nil)
            return
        }
        if action.isWindow, snapshot?.windows.isEmpty == true {
            signposts.endInterval("Invoke to selection", timing)
            closeSelection()
            busy = false
            show(L10n.t("这个显示器上没有可捕获的窗口。", "There are no capturable windows on this display."))
            return
        }

        let instruction = action.isWindow
            ? L10n.t("点击窗口 · Esc 取消", "Click a window · Esc to cancel")
            : L10n.t("拖动选区 · Esc 取消", "Drag an area · Esc to cancel")
        let current = panel ?? SelectionPanel(screen: screen)
        selection = current
        current.configure(action: action, image: snapshot?.image, windows: snapshot?.windows,
                          hint: instruction) { [weak self, weak current] next in
            guard let self, let current, self.selection === current else { return }
            current.prepareModeChange()
            let timing = self.signposts.beginInterval("Invoke to selection")
            Task { await self.begin(next, screen: screen, timing: timing, cached: snapshot ?? cached, from: current) }
        } complete: { [weak self] area, window in
            guard let self else { return }
            self.closeSelection()
            Task { await self.complete(action, screen: screen, snapshot: snapshot, area: area, window: window) }
        } cancel: { [weak self] in
            self?.closeSelection()
            self?.busy = false
        }
        signposts.endInterval("Invoke to selection", timing)
    }

    private func closeSelection() {
        selection?.close()
        selection = nil
    }

    private func complete(_ action: Action, screen: NSScreen, snapshot: ScreenCapture.Snapshot?,
                          area: CGRect, window: WindowTarget?) async {
        let timing = signposts.beginInterval("Selection to result")
        defer {
            signposts.endInterval("Selection to result", timing)
            busy = false
        }
        do {
            if action == .scroll {
                guard area.width >= 64, area.height >= 64 else { throw LiteError.smallArea }
                let id = UUID()
                scrollID = id
                previewState = LongPreviewState()
                let desktopArea = CGRect(x: screen.frame.minX + area.minX, y: screen.frame.maxY - area.maxY,
                                         width: area.width, height: area.height)
                scrollPlacement = ScrollPanelPlacement(selection: desktopArea, visibleFrame: screen.visibleFrame)
                do {
                    scrolling = try await LongCapture(screen: screen, area: area) { [weak self] progress in
                        Task { @MainActor in
                            guard let self, self.scrollID == id else { return }
                            let changed = self.progress?.frames != progress.frames
                            self.progress = progress
                            self.previewState?.progress = progress
                            if changed { self.refreshStatus() }
                        }
                    }
                } catch {
                    clearScroll()
                    throw error
                }
                refreshStatus()
                if let frame = scrollPlacement?.preview { showLongPreview(at: frame) }
            } else if action.isRecording {
                if #available(macOS 15, *) { try await startRecord(action, screen: screen, area: area, window: window) }
            } else {
                let image: CGImage
                if let window {
                    image = try await ScreenCapture.captureWindow(window, includeCursor: false)
                } else if let snapshot {
                    image = action == .full ? snapshot.image
                        : try Delivery.crop(snapshot.image, area: area, screenSize: snapshot.screenFrame.size)
                } else { throw CaptureError.unableToRender }

                if action == .ocr {
                    let text = try await Delivery.text(image)
                    guard !text.isEmpty else { throw LiteError.noText }
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    guard pasteboard.setString(text, forType: .string) else { throw LiteError.clipboard }
                } else {
                    try await handleCapturedImage(image)
                }
                pulse()
            }
        } catch { show(error.localizedDescription) }
    }

    private func handleCapturedImage(_ image: CGImage) async throws {
        if reviewsImages {
            showResult(title: L10n.t("编辑截图", "Review Screenshot"),
                       content: ImageReview(image: image) { [weak self] image, save in
                           try await self?.deliver(image, save: save)
                       })
        } else {
            try await deliver(image, save: defaults.bool(forKey: "saveImages"))
        }
    }

    private func showResult(title: String, content: some View) {
        let window = ResultWindow(title: title, size: CGSize(width: 700, height: 520), content: content) { [weak self] window in
            self?.resultWindows.removeAll { $0 === window }
        }
        resultWindows.append(window)
    }

    private func deliver(_ image: CGImage, save: Bool) async throws {
        let png = try await Delivery.png(image)
        if save {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "Capture Air Lite.png"
            NSApp.activate()
            if await panel.begin() == .OK, let url = panel.url {
                try await Task.detached(priority: .userInitiated) { try png.write(to: url, options: .atomic) }.value
            }
        } else {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setData(png, forType: .png) else { throw LiteError.clipboard }
        }
    }

    @available(macOS 15, *)
    private func startRecord(_ action: Action, screen: NSScreen, area: CGRect, window: WindowTarget?) async throws {
        guard action != .record || (area.width >= 64 && area.height >= 64) else { throw LiteError.smallArea }
        var microphone = defaults.bool(forKey: "microphone")
        if microphone {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                microphone = await AVCaptureDevice.requestAccess(for: .audio)
            } else {
                microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            }
            guard microphone else { throw LiteError.microphone }
        }
        let filter: SCContentFilter
        if let window {
            filter = try await ScreenCapture.freshWindowFilter(for: window.window.windowID)
        } else {
            guard let id = ScreenCapture.displayID(for: screen) else { throw CaptureError.displayUnavailable }
            filter = try await ScreenCapture.freshDisplayFilter(for: id)
        }
        let recorder = try Recording(filter: filter, area: action == .record ? area : nil,
                                     systemAudio: defaults.bool(forKey: "systemAudio"), microphone: microphone) { [weak self] result in
            guard let self else { return }
            self.stopRecording = nil
            self.busy = false
            self.refreshStatus()
            switch result {
            case .success(let url):
                self.showResult(title: L10n.t("录屏预览", "Review Recording"), content: RecordingReview(url: url))
                self.pulse()
            case .failure(let error): self.show(error.localizedDescription)
            }
        }
        stopRecording = { await recorder.stop() }
        refreshStatus()
        await recorder.start()
    }

    private func showLongPreview(at frame: CGRect) {
        guard let previewState, scrolling != nil, scrollPreviewWindow == nil else { return }
        let content = LongPreview(state: previewState,
                                  onFinish: { [weak self] in self?.perform(.finishScroll) },
                                  onPartial: { [weak self] in self?.perform(.finishPartial) },
                                  onUndo: { [weak self] in self?.scrolling?.undo() },
                                  onCancel: { [weak self] in self?.perform(.cancelScroll) })
        let window = ResultWindow(title: L10n.t("长图预览", "Long Capture Preview"), focused: false,
                                  size: frame.size, content: content) { [weak self] _ in self?.scrollPreviewWindow = nil }
        window.minSize = CGSize(width: 180, height: 155)
        window.level = .floating
        window.setFrame(frame, display: false)
        scrollPreviewWindow = window
        window.orderFrontRegardless()
    }

    private func clearScroll() {
        scrollPreviewWindow?.close()
        previewState = nil
        scrollPlacement = nil
        scrolling = nil
        scrollID = nil
        progress = nil
        refreshStatus()
    }

    private func refreshStatus(symbol: String? = nil) {
        guard let button = statusItem?.button else { return }
        let icon = symbol ?? (stopRecording != nil ? "record.circle.fill" : scrolling != nil ? "scroll" : "viewfinder")
        button.image = NSImage(systemSymbolName: icon, accessibilityDescription: "Capture Air Lite")
        if scrolling != nil {
            let count = progress?.frames ?? 0
            button.title = count > 0 ? L10n.t("滚动 · \(count)", "Scroll · \(count)") : L10n.t("等待首帧", "Waiting")
            button.imagePosition = .imageLeading
            button.toolTip = L10n.t("滚动页面后，点击这里完成长截图", "Scroll the page, then click here to finish")
        } else {
            button.title = ""
            button.imagePosition = .imageOnly
            button.toolTip = stopRecording != nil ? Action.stopRecord.title : "Capture Air Lite"
        }
    }

    private func pulse() {
        refreshStatus(symbol: "checkmark.circle")
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            self?.refreshStatus()
        }
    }

    private func show(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Capture Air Lite"
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }
}

private enum LiteError: LocalizedError {
    case smallArea, noText, clipboard, microphone

    var errorDescription: String? {
        switch self {
        case .smallArea: L10n.t("请框选至少 64 × 64 点的区域。", "Select an area of at least 64 × 64 points.")
        case .noText: L10n.t("选区内没有识别到文字。", "No text was recognized in the selection.")
        case .clipboard: L10n.t("无法写入剪贴板。", "Could not write to the clipboard.")
        case .microphone: L10n.t("请授予麦克风权限，或关闭录制麦克风后重试。", "Allow microphone access or disable microphone recording and retry.")
        }
    }
}
