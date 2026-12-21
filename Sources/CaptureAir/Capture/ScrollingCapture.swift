import AppKit
import ApplicationServices
import CaptureAirCore
import ScreenCaptureKit
import SwiftUI

@MainActor
final class ScrollingCapture {
    private static let autoScrollEventMarker: Int64 = 0x434149525343
    private static let excludeFloatingKey = "scrollExcludeFloatingOverlays"
    private static let removeScrollbarsKey = "scrollRemoveScrollbars"
    private static let suppressStationaryKey = "scrollSuppressStationaryOverlays"
    private static let sidebarHandlingKey = "scrollSidebarHandling"
    private static let trimStickyFooterKey = "scrollTrimStickyFooter"
    let state = ScrollControlsState()
    let displayID: CGDirectDisplayID
    let scaleFactor: CGFloat
    private let desktopRegion: CGRect
    private let collector: ScrollFrameCollector
    private let config: SCStreamConfiguration
    private var stream: SCStream?
    private let border: NSPanel
    private let controls: NSPanel
    private let preview: NSPanel
    private var started = false
    private var cancelled = false
    private var autoScrollTask: Task<Void, Never>?
    private var stitchingTask: Task<ScrollFrameCollector.RenderOutput, Error>?
    private var stitchID: UUID?
    private var autoScrollInterruptMonitor: Any?

    init(
        displayID: CGDirectDisplayID, scaleFactor: CGFloat, region: CGRect, screenFrame: CGRect,
        visibleFrame: CGRect, pixelSize: CGSize,
        onFinish: @escaping () -> Void, onCancel: @escaping () -> Void
    ) throws {
        self.displayID = displayID
        self.scaleFactor = scaleFactor
        let desktopRegion = CGRect(
            x: screenFrame.minX + region.minX,
            y: screenFrame.maxY - region.maxY,
            width: region.width, height: region.height
        )
        self.desktopRegion = desktopRegion

        let status = state
        collector = try ScrollFrameCollector { [weak status] progress in
            DispatchQueue.main.async {
                guard let status else { return }
                if progress.phase == .ready, status.progress.phase != .ready {
                    status.finishAcceptedOnly = false
                    if !status.isAutoScrolling, !status.needsAccessibilityPrompt {
                        status.autoScrollNotice = nil
                    }
                }
                status.progress = progress
            }
        }

        let config = SCStreamConfiguration()
        config.sourceRect = region
        config.width = Int(pixelSize.width)
        config.height = Int(pixelSize.height)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 24)
        config.queueDepth = 6
        config.showsCursor = false
        self.config = config

        border = Self.panel(at: desktopRegion.insetBy(dx: -2, dy: -2))
        border.ignoresMouseEvents = true
        border.contentView = ScrollCaptureBorder(frame: CGRect(origin: .zero, size: border.frame.size))

        let placement = ScrollPanelPlacement(selection: desktopRegion, visibleFrame: visibleFrame)
        controls = Self.panel(at: placement.controls)
        preview = Self.panel(at: placement.previewOnRequest)
        state.showsPreview = placement.preview != nil
        let defaults = UserDefaults.standard
        state.excludeFloatingOverlays = defaults.object(forKey: Self.excludeFloatingKey) as? Bool ?? true
        let removeScrollbars = defaults.object(forKey: Self.removeScrollbarsKey) as? Bool ?? true
        let suppressStationary = defaults.bool(forKey: Self.suppressStationaryKey)
        let sidebarHandling = defaults.string(forKey: Self.sidebarHandlingKey)
            .flatMap(ScrollSidebarHandling.init(rawValue:)) ?? .freeze
        let trimStickyFooter = defaults.bool(forKey: Self.trimStickyFooterKey)
        state.cleanupOptions = ScrollCleanupOptions(
            removeScrollbars: removeScrollbars,
            suppressStationaryOverlays: suppressStationary,
            sidebarHandling: sidebarHandling,
            trimStickyFooter: trimStickyFooter
        )
        controls.isMovable = true
        preview.isMovable = true
        controls.hasShadow = true
        preview.hasShadow = true

        let toolbar = NSHostingView(rootView: ScrollCaptureToolbar(
            state: state, size: placement.controls.size,
            finish: onFinish,
            cancel: onCancel,
            cancelStitch: { [weak self] in self?.cancelStitch() },
            undo: { [weak self, weak collector] in
                self?.stopAutoScroll(notice: nil)
                collector?.undo()
            },
            toggleAutoScroll: { [weak self] in self?.toggleAutoScroll() },
            togglePreview: { [weak self] in self?.togglePreview() },
            toggleExcludeFloatingOverlays: { [weak self] in self?.toggleExcludeFloatingOverlays() },
            updateCleanupOptions: { [weak self] options, notice in self?.updateCleanupOptions(options, notice: notice) },
            requestAccessibility: { [weak self] in self?.requestAccessibilityPermission() }
        ))
        toolbar.sizingOptions = []
        toolbar.frame = CGRect(origin: .zero, size: placement.controls.size)
        controls.contentView = toolbar

        let previewContent = NSHostingView(rootView: ScrollPreviewPanel(
            state: state, size: placement.previewOnRequest.size,
            close: { [weak self] in self?.togglePreview() },
            moveSeam: { [weak collector] in collector?.adjustSeam($0) },
            setSeam: { [weak collector] in collector?.setSeam($0, for: $1) },
            undo: { [weak self, weak collector] in
                self?.stopAutoScroll(notice: nil)
                collector?.undo()
            },
            setSeamPreviewEnabled: { [weak self, weak collector] enabled in
                if enabled { self?.stopAutoScroll(notice: nil) }
                collector?.setSeamPreviewEnabled(enabled)
            }
        ))
        previewContent.sizingOptions = []
        previewContent.frame = CGRect(origin: .zero, size: placement.previewOnRequest.size)
        preview.contentView = previewContent
    }

    private func togglePreview() {
        state.showsPreview.toggle()
        if state.showsPreview {
            preview.orderFrontRegardless()
            controls.orderFrontRegardless()
            if state.excludeFloatingOverlays {
                refreshContentFilter()
            }
        } else {
            preview.orderOut(nil)
        }
    }

    private func toggleExcludeFloatingOverlays() {
        guard !state.isFinishing else { return }
        state.excludeFloatingOverlays.toggle()
        UserDefaults.standard.set(state.excludeFloatingOverlays, forKey: Self.excludeFloatingKey)
        state.autoScrollNotice = state.excludeFloatingOverlays
            ? L10n.t("已开启「忽略桌面浮窗」（不影响取证）", "Ignore desktop overlays: On")
            : L10n.t("已关闭「忽略桌面浮窗」，将包含上方浮窗", "Ignore desktop overlays: Off")
        refreshContentFilter()
    }

    private func updateCleanupOptions(_ options: ScrollCleanupOptions, notice: String) {
        guard !state.isFinishing else { return }
        state.cleanupOptions = options
        let defaults = UserDefaults.standard
        defaults.set(options.removeScrollbars, forKey: Self.removeScrollbarsKey)
        defaults.set(options.suppressStationaryOverlays, forKey: Self.suppressStationaryKey)
        defaults.set(options.sidebarHandling.rawValue, forKey: Self.sidebarHandlingKey)
        defaults.set(options.trimStickyFooter, forKey: Self.trimStickyFooterKey)
        state.autoScrollNotice = notice
    }

    private func refreshContentFilter() {
        guard started, !cancelled, let stream else { return }
        let displayID = self.displayID
        let excludeFloating = state.excludeFloatingOverlays
        Task { @MainActor [weak self] in
            guard let self, !self.cancelled, self.stream === stream else { return }
            if let filter = try? await ScreenCapture.freshScrollDisplayFilter(
                for: displayID,
                excludeFloatingOverlays: excludeFloating
            ) {
                try? await stream.updateContentFilter(filter)
            }
        }
    }

    func start() async throws {
        guard !cancelled else { throw CancellationError() }
        // Order panels onto screen first, then build a fresh SCContentFilter so
        // Capture Air's own border and controls are guaranteed excluded from capture.
        border.orderFrontRegardless()
        if state.showsPreview { preview.orderFrontRegardless() }
        controls.orderFrontRegardless()

        let filter = try await ScreenCapture.freshScrollDisplayFilter(
            for: displayID,
            excludeFloatingOverlays: state.excludeFloatingOverlays
        )
        if cancelled { throw CancellationError() }

        let stream = SCStream(filter: filter, configuration: config, delegate: collector)
        self.stream = stream
        try stream.addStreamOutput(collector, type: .screen, sampleHandlerQueue: collector.queue)
        try await stream.startCapture()
        if cancelled {
            try? await stream.stopCapture()
            throw CancellationError()
        }
        started = true
    }

    func toggleAutoScroll() {
        if state.isAutoScrolling {
            stopAutoScroll(notice: L10n.t("已停止自动滚动，可继续手动滚动或点「完成」", "Auto-scroll stopped. Scroll manually or click Done."))
        } else {
            startAutoScroll()
        }
    }

    private func startAutoScroll() {
        guard !cancelled, !state.isFinishing else { return }
        guard !state.progress.phase.blocksAutoScroll else {
            state.autoScrollNotice = nil
            return
        }
        guard AXIsProcessTrusted() else {
            state.needsAccessibilityPrompt = true
            state.autoScrollNotice = L10n.t("开启「辅助功能」权限后即可自动滚动，当前仍可手动滚轮拼接", "Enable Accessibility for auto-scroll; manual scrolling still works.")
            return
        }

        state.needsAccessibilityPrompt = false
        state.isAutoScrolling = true
        state.autoScrollNotice = nil

        installAutoScrollInterruptMonitor()

        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height ?? 900
        let positions = [(0.5, 0.5), (0.5, 0.25), (0.5, 0.75), (0.25, 0.5), (0.75, 0.5)]
        let target = positions.map { x, y in
            CGPoint(x: desktopRegion.minX + desktopRegion.width * x, y: desktopRegion.minY + desktopRegion.height * y)
        }.first { !controls.frame.contains($0) && (!preview.isVisible || !preview.frame.contains($0)) }
        guard let target else {
            stopAutoScroll(notice: L10n.t("请先将浮窗拖出选区，再开启自动滚动。", "Move the controls outside the selection to auto-scroll."))
            return
        }
        let targetCGPoint = CGPoint(x: target.x, y: primaryHeight - target.y)
        let scrollsUp = state.progress.latestEdge == .top
        collector.setLockedEdge(scrollsUp ? .top : .bottom)
        var stepController = ScrollAutoStepController(viewportPoints: desktopRegion.height)

        autoScrollTask?.cancel()
        autoScrollTask = Task { @MainActor [weak self] in
            guard await self?.waitForReadyFrame() == true else { return }
            // Move cursor once into the captured region so wheel events target the right scroll view.
            CGWarpMouseCursorPosition(targetCGPoint)
            try? await Task.sleep(for: .milliseconds(140))

            var unchangedSteps = 0
            while let self, !Task.isCancelled, !self.cancelled,
                  self.state.isAutoScrolling, !self.state.isFinishing {
                guard await self.waitForReadyFrame() else { return }
                let beforeFrames = self.state.progress.frames
                let beforeHeight = self.state.progress.height
                let stepPixels = stepController.currentStep

                // Break each scroll step into 4 smooth sub-pulses so momentum pages don't overshoot.
                let pulses = 4
                let perPulse = max(Int32(1), stepPixels / Int32(pulses))
                for _ in 0..<pulses {
                    guard !Task.isCancelled, !self.cancelled, self.state.isAutoScrolling,
                          !self.state.progress.phase.blocksAutoScroll else { break }
                    Self.postPixelScroll(deltaY: scrollsUp ? perPulse : -perPulse)
                    try? await Task.sleep(for: .milliseconds(42))
                }

                guard let advanced = await self.waitForAutoStep(after: beforeFrames) else { return }
                if advanced {
                    unchangedSteps = 0
                    let actualShift = self.state.progress.height - beforeHeight
                    stepController.recordAdvance(
                        actualShiftPixels: actualShift,
                        viewportPixels: self.state.progress.viewportHeight
                    )
                } else {
                    unchangedSteps += 1
                    if unchangedSteps >= 2 {
                        self.stopAutoScroll(notice: scrollsUp
                            ? L10n.t("画面没有继续移动，可能已到顶。可以完成或手动继续。", "The page stopped moving. It may be the top. Finish or continue manually.")
                            : L10n.t("画面没有继续移动，可能已到底。可以完成或手动继续。", "The page stopped moving. It may be the end. Finish or continue manually."))
                        return
                    }
                }
            }
        }
    }

    private func waitForReadyFrame() async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while !Task.isCancelled, !cancelled, state.isAutoScrolling {
            switch state.progress.phase {
            case .ready: return state.progress.frames > 0
            case .withinCapture, .overlapLost, .limit, .storageFailure, .interrupted:
                stopAutoScroll(notice: nil)
                return false
            case .waiting, .settling:
                guard clock.now < deadline else {
                    stopAutoScroll(notice: L10n.t("还没有稳定画面，等页面加载后可重试。", "No stable frame yet. Retry after the page loads."))
                    return false
                }
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
        return false
    }

    /// The collector can update the preview before marking the page settled.
    /// Wait for both an accepted frame and the end of that motion.
    private func waitForAutoStep(after frames: Int) async -> Bool? {
        let clock = ContinuousClock()
        let quietDeadline = clock.now + .milliseconds(900)
        let settleDeadline = clock.now + .seconds(3)
        while !Task.isCancelled, !cancelled, state.isAutoScrolling {
            switch state.progress.phase {
            case .ready where state.progress.frames > frames: return true
            case .ready where clock.now >= quietDeadline: return false
            case .withinCapture, .overlapLost, .limit, .storageFailure, .interrupted:
                stopAutoScroll(notice: nil)
                return nil
            default: break
            }
            if clock.now >= settleDeadline {
                stopAutoScroll(notice: L10n.t("页面仍在变化，等加载完成后可继续。", "The page is still changing. Continue once it settles."))
                return nil
            }
            try? await Task.sleep(for: .milliseconds(60))
        }
        return nil
    }

    private func stopAutoScroll(notice: String?) {
        autoScrollTask?.cancel()
        autoScrollTask = nil
        collector.setLockedEdge(nil)
        removeAutoScrollInterruptMonitor()
        state.isAutoScrolling = false
        state.autoScrollNotice = notice
    }

    private func installAutoScrollInterruptMonitor() {
        removeAutoScrollInterruptMonitor()
        let marker = Self.autoScrollEventMarker
        autoScrollInterruptMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]) { [weak self] event in
            if event.type == .scrollWheel, event.cgEvent?.getIntegerValueField(.eventSourceUserData) == marker { return }
            Task { @MainActor [weak self] in
                guard let self, self.state.isAutoScrolling else { return }
                self.stopAutoScroll(notice: L10n.t("检测到手动操作，已自动暂停滚动", "Manual input detected. Auto-scroll paused."))
            }
        }
    }

    private func removeAutoScrollInterruptMonitor() {
        if let autoScrollInterruptMonitor {
            NSEvent.removeMonitor(autoScrollInterruptMonitor)
        }
        autoScrollInterruptMonitor = nil
    }

    private static func postPixelScroll(deltaY: Int32) {
        guard let src = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(
                scrollWheelEvent2Source: src,
                units: .pixel,
                wheelCount: 1,
                wheel1: deltaY,
                wheel2: 0,
                wheel3: 0
              ) else { return }
        event.setIntegerValueField(.eventSourceUserData, value: autoScrollEventMarker)
        event.post(tap: .cghidEventTap)
    }

    private func requestAccessibilityPermission() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let opts = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func result() async throws -> ScrollFrameCollector.RenderOutput {
        guard !cancelled, !state.isFinishing else { throw CancellationError() }
        stopAutoScroll(notice: nil)
        state.isFinishing = true
        let id = UUID()
        stitchID = id
        let allowPartial = state.finishAcceptedOnly
        let cleanupOptions = state.cleanupOptions
        let task = Task { [weak self, collector] in
            // Let the last screen frame settle before joining the captured segments.
            try await Task.sleep(for: .milliseconds(350))
            return try await collector.image(
                allowPartial: allowPartial,
                cleanupOptions: cleanupOptions
            ) { [weak self] fraction in
                Task { @MainActor in
                    guard let self, self.stitchID == id, !self.state.isCancellingStitch else { return }
                    self.state.stitchingProgress = max(self.state.stitchingProgress ?? 0, fraction)
                }
            }
        }
        stitchingTask = task
        defer {
            state.isFinishing = false
            state.isCancellingStitch = false
            state.stitchingProgress = nil
            stitchID = nil
            stitchingTask = nil
        }
        do {
            let output = try await task.value
            guard !cancelled, !state.isCancellingStitch else { throw CancellationError() }
            cancel()
            return output
        } catch is CancellationError {
            state.canRetryStitch = true
            state.autoScrollNotice = L10n.t("已取消拼接，采集段已保留。", "Stitch cancelled. Captured segments kept.")
            throw CancellationError()
        } catch ScrollFrameCollector.FinishError.tailNotCaptured {
            state.finishAcceptedOnly = true
            state.autoScrollNotice = L10n.t("尾段未能拼接。可回滚重试，或仅完成已拼接部分。", "The tail couldn't be stitched. Scroll back to retry, or finish the captured portion.")
            throw ScrollFrameCollector.FinishError.tailNotCaptured
        } catch {
            state.canRetryStitch = true
            state.progress.status = L10n.t("暂时无法合成，可重试或撤回最近一段。", "Unable to stitch right now. Retry or undo the last segment.")
            throw error
        }
    }

    private func cancelStitch() {
        guard state.isFinishing else { return }
        state.isCancellingStitch = true
        stitchingTask?.cancel()
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        stitchingTask?.cancel()
        stopAutoScroll(notice: nil)
        border.orderOut(nil)
        controls.orderOut(nil)
        preview.orderOut(nil)
        collector.stopAccepting()
        if started, let stream {
            self.stream = nil
            Task { [stream, collector] in
                try? await stream.stopCapture()
                try? stream.removeStreamOutput(collector, type: .screen)
            }
        }
    }

    private static func panel(at rect: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }

}

private final class ScrollCaptureBorder: NSView {
    override func draw(_ dirtyRect: NSRect) {
        if AirGlassRuntime.shared.isLiquidGlassActive, let context = NSGraphicsContext.current?.cgContext {
            AirSelectionChrome.drawOutline(bounds.insetBy(dx: 1.5, dy: 1.5), in: context, isFlipped: isFlipped)
            return
        }
        NSColor.systemBlue.setStroke()
        let line = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        line.lineWidth = 2
        line.stroke()
    }
}
