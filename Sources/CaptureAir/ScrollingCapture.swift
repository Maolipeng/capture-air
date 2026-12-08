import AppKit
import ApplicationServices
import CaptureAirCore
import ScreenCaptureKit
import SwiftUI

@MainActor
@Observable
final class ScrollControlsState {
    var progress = ScrollProgress()
    var isFinishing = false
    var isAutoScrolling = false
    var needsAccessibilityPrompt = false
    var autoScrollNotice: String? = nil
    var isCollapsed = false
}

@MainActor
final class ScrollingCapture {
    let state = ScrollControlsState()
    let displayID: CGDirectDisplayID
    let scaleFactor: CGFloat
    private let desktopRegion: CGRect
    private let collector: ScrollFrameCollector
    private let config: SCStreamConfiguration
    private var stream: SCStream?
    private let border: NSPanel
    private let controls: NSPanel
    private var started = false
    private var cancelled = false
    private var autoScrollTask: Task<Void, Never>?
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
            Task { @MainActor in status?.progress = progress }
        }

        let config = SCStreamConfiguration()
        config.sourceRect = region
        config.width = Int(pixelSize.width)
        config.height = Int(pixelSize.height)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 10)
        config.queueDepth = 3
        config.showsCursor = false
        self.config = config

        border = Self.panel(at: desktopRegion.insetBy(dx: -2, dy: -2))
        border.ignoresMouseEvents = true
        border.contentView = ScrollCaptureBorder(frame: CGRect(origin: .zero, size: border.frame.size))

        let initialSize = Self.expandedControlsSize
        controls = Self.panel(at: Self.controlsFrame(size: initialSize, around: desktopRegion, visible: visibleFrame))
        controls.isMovable = true
        controls.isMovableByWindowBackground = true
        controls.hasShadow = true

        let view = NSHostingView(rootView: ScrollControls(
            state: state,
            finish: { [weak self] in
                self?.stopAutoScroll(notice: nil)
                onFinish()
            },
            cancel: onCancel,
            undo: { [weak self, weak collector] in
                self?.stopAutoScroll(notice: nil)
                collector?.undo()
            },
            moveSeam: { [weak collector] in collector?.adjustSeam($0) },
            toggleAutoScroll: { [weak self] in self?.toggleAutoScroll() },
            toggleCollapse: { [weak self] in self?.toggleCollapsed() },
            requestAccessibility: { [weak self] in self?.requestAccessibilityPermission() }
        ))
        view.sizingOptions = []
        view.frame = CGRect(origin: .zero, size: initialSize)
        controls.contentView = view
    }

    private static let expandedControlsSize = CGSize(width: 446, height: 214)
    private static let collapsedControlsSize = CGSize(width: 280, height: 46)

    func toggleCollapsed() {
        let next = !state.isCollapsed
        state.isCollapsed = next
        AirTheme.resizeFloatingPanel(controls, to: next ? Self.collapsedControlsSize : Self.expandedControlsSize)
    }

    func start() async throws {
        guard !cancelled else { throw CancellationError() }
        // Order panels onto screen first, then build a fresh SCContentFilter so
        // Capture Air's own border and controls are guaranteed excluded from capture.
        border.orderFrontRegardless()
        controls.orderFrontRegardless()

        let filter = try await ScreenCapture.freshDisplayFilter(for: displayID)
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
        guard AXIsProcessTrusted() else {
            state.needsAccessibilityPrompt = true
            state.autoScrollNotice = L10n.t("开启「辅助功能」权限后即可自动滚动，当前仍可手动滚轮拼接", "Enable Accessibility for auto-scroll; manual scrolling still works.")
            return
        }

        state.needsAccessibilityPrompt = false
        state.isAutoScrolling = true
        state.autoScrollNotice = L10n.t("自动滚动中 · 随时点「停止」或按 Esc 暂停", "Auto-scrolling · Click Stop or press Esc to pause")

        installAutoScrollInterruptMonitor()

        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height ?? 900
        let targetCGPoint = CGPoint(
            x: desktopRegion.midX,
            y: primaryHeight - desktopRegion.midY
        )
        let stepPixels = Int32(min(max(desktopRegion.height * 0.42, 160), 420))

        autoScrollTask?.cancel()
        autoScrollTask = Task { @MainActor [weak self] in
            // Move cursor once into the captured region so wheel events target the right scroll view.
            CGWarpMouseCursorPosition(targetCGPoint)
            try? await Task.sleep(for: .milliseconds(140))

            // Wait briefly for the initial frame to be captured before sending scroll pulses.
            var waitCount = 0
            while let self, !Task.isCancelled, !self.cancelled, self.state.isAutoScrolling,
                  self.state.progress.frames == 0, waitCount < 20 {
                try? await Task.sleep(for: .milliseconds(100))
                waitCount += 1
            }

            var stagnantRounds = 0
            while let self, !Task.isCancelled, !self.cancelled,
                  self.state.isAutoScrolling, !self.state.isFinishing {
                let beforeFrames = self.state.progress.frames
                let beforeHeight = self.state.progress.height

                // Break each scroll step into 4 smooth sub-pulses so momentum pages don't overshoot.
                let pulses = 4
                let perPulse = max(Int32(28), stepPixels / Int32(pulses))
                for _ in 0..<pulses {
                    guard !Task.isCancelled, !self.cancelled, self.state.isAutoScrolling else { break }
                    Self.postPixelScroll(deltaY: -perPulse)
                    try? await Task.sleep(for: .milliseconds(42))
                }

                // Wait for page scroll animation + ScrollFrameCollector 300ms settle window.
                try? await Task.sleep(for: .milliseconds(580))
                guard !Task.isCancelled, !self.cancelled, self.state.isAutoScrolling else { break }

                if self.state.progress.frames > beforeFrames || self.state.progress.height > beforeHeight {
                    stagnantRounds = 0
                } else {
                    stagnantRounds += 1
                    if stagnantRounds >= 2 {
                        self.stopAutoScroll(notice: L10n.t("已自动滚至页面底部，点击「完成」即可合成", "Reached page bottom. Click Done to stitch."))
                        break
                    }
                }
            }
        }
    }

    private func stopAutoScroll(notice: String?) {
        autoScrollTask?.cancel()
        autoScrollTask = nil
        removeAutoScrollInterruptMonitor()
        state.isAutoScrolling = false
        if let notice {
            state.autoScrollNotice = notice
        }
    }

    private func installAutoScrollInterruptMonitor() {
        removeAutoScrollInterruptMonitor()
        autoScrollInterruptMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] _ in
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

    func result() async throws -> CGImage {
        stopAutoScroll(notice: nil)
        state.isFinishing = true
        do {
            let image = try await collector.image()
            cancel()
            return image
        } catch {
            state.isFinishing = false
            state.progress.status = L10n.t("暂时无法合成，可重试或撤回最近一段。", "Unable to stitch right now. Retry or undo the last segment.")
            throw error
        }
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        stopAutoScroll(notice: nil)
        border.orderOut(nil)
        controls.orderOut(nil)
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

    private static func controlsFrame(size: CGSize, around region: CGRect, visible: CGRect) -> CGRect {
        let gap: CGFloat = 8
        let centerX = min(max(visible.minX + gap, region.midX - size.width / 2), visible.maxX - size.width - gap)
        let centerY = min(max(visible.minY + gap, region.midY - size.height / 2), visible.maxY - size.height - gap)
        let above = region.maxY + gap
        let below = region.minY - size.height - gap
        if above + size.height <= visible.maxY { return CGRect(origin: CGPoint(x: centerX, y: above), size: size) }
        if below >= visible.minY { return CGRect(origin: CGPoint(x: centerX, y: below), size: size) }
        if region.maxX + gap + size.width <= visible.maxX {
            return CGRect(origin: CGPoint(x: region.maxX + gap, y: centerY), size: size)
        }
        if region.minX - gap - size.width >= visible.minX {
            return CGRect(origin: CGPoint(x: region.minX - gap - size.width, y: centerY), size: size)
        }
        return CGRect(origin: CGPoint(x: centerX, y: visible.maxY - size.height - gap), size: size)
    }
}

private final class ScrollCaptureBorder: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemBlue.setStroke()
        let line = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        line.lineWidth = 2
        line.stroke()
    }
}

private struct ScrollControls: View {
    let state: ScrollControlsState
    let finish: () -> Void
    let cancel: () -> Void
    let undo: () -> Void
    let moveSeam: (Int) -> Void
    let toggleAutoScroll: () -> Void
    let toggleCollapse: () -> Void
    let requestAccessibility: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if state.isCollapsed {
            collapsedBody
        } else {
            expandedBody
        }
    }

    private var collapsedBody: some View {
        AirFloatingChrome(cornerRadius: 23, padding: 7) {
            ZStack {
                AirWindowDragArea(onDoubleClick: toggleCollapse)
                HStack(spacing: 7) {
                    AirPanelDragGrip(height: 30, onDoubleClick: toggleCollapse)
                    AirLiveDot(
                        color: state.isAutoScrolling ? AirTheme.adaptiveAmber : AirTheme.glacialBlue,
                        pulsing: !state.isFinishing
                    )
                    .allowsHitTesting(false)
                    Text(state.progress.frames > 0
                         ? L10n.t("\(state.progress.frames) 段 · \(state.progress.height) px", "\(state.progress.frames) segs · \(state.progress.height) px")
                         : L10n.t("滚动长截图", "Scrolling Capture"))
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(AirTheme.floatingInk(scheme))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                    Spacer(minLength: 2)
                    AirIconButton(
                        icon: "chevron.down.circle",
                        title: L10n.t("展开长截图面板", "Expand Scrolling Panel"),
                        size: CGSize(width: 28, height: 28),
                        iconSize: 14,
                        action: toggleCollapse
                    )
                    AirPrimaryCTA(title: L10n.t("完成", "Done"), height: 28, compact: true, action: finish)
                        .disabled(state.progress.frames == 0 || state.isFinishing)
                        .opacity(state.progress.frames == 0 ? 0.45 : 1)
                }
            }
            .frame(width: 266, height: 32)
        }
        .fixedSize()
    }

    private var expandedBody: some View {
        AirFloatingChrome(cornerRadius: 14, padding: 13) {
            VStack(alignment: .leading, spacing: 9) {
                ZStack {
                    AirWindowDragArea(onDoubleClick: toggleCollapse)
                    HStack(spacing: 6) {
                        AirPanelDragGrip(height: 26, onDoubleClick: toggleCollapse)
                        AirLiveDot(
                            color: state.isAutoScrolling ? AirTheme.adaptiveAmber : AirTheme.glacialBlue,
                            pulsing: !state.isFinishing
                        )
                        .allowsHitTesting(false)
                        Text(L10n.t("滚动长截图", "Scrolling Capture"))
                            .font(AirType.panelTitle)
                            .foregroundStyle(AirTheme.floatingInk(scheme))
                            .allowsHitTesting(false)
                        Spacer()
                        if state.progress.frames > 0 {
                            Text(L10n.t("\(state.progress.frames) 段 · \(state.progress.height) px", "\(state.progress.frames) segs · \(state.progress.height) px"))
                                .font(AirType.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(AirTheme.trayFill(scheme), in: Capsule())
                                .allowsHitTesting(false)
                        }
                        Button(action: toggleAutoScroll) {
                            Label(
                                state.isAutoScrolling ? L10n.t("停止自动", "Stop Auto") : L10n.t("自动滚动", "Auto-Scroll"),
                                systemImage: state.isAutoScrolling ? "stop.circle.fill" : "play.circle.fill"
                            )
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(state.isAutoScrolling ? AirTheme.adaptiveAmber : AirTheme.glacialBlue)
                            .padding(.horizontal, 9)
                            .frame(height: 25)
                            .background(
                                (state.isAutoScrolling ? AirTheme.adaptiveAmber : AirTheme.glacialBlue)
                                    .opacity(scheme == .dark ? 0.22 : 0.13),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(AirPressButtonStyle())
                        .disabled(state.isFinishing)
                        .help(state.isAutoScrolling
                              ? L10n.t("停止自动滚动", "Stop auto-scrolling")
                              : L10n.t("自动向下滚动并拼接，滚到底部自动停止", "Auto-scroll downward and stitch; stops at page bottom"))

                        AirIconButton(
                            icon: "minus",
                            title: L10n.t("收起为迷你胶囊（可拖动）", "Collapse to Mini Pill (Draggable)"),
                            size: CGSize(width: 24, height: 24),
                            iconSize: 12,
                            action: toggleCollapse
                        )
                    }
                }
                .frame(height: 26)

                HStack(spacing: 6) {
                    let statusText = state.isFinishing
                        ? L10n.t("正在合成长图…", "Stitching long image…")
                        : (state.autoScrollNotice ?? state.progress.status)
                    Text(statusText)
                        .font(AirType.caption)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(state.needsAccessibilityPrompt ? AirTheme.adaptiveAmber : .secondary)
                    Spacer(minLength: 4)
                    if state.needsAccessibilityPrompt {
                        Button(L10n.t("去授权", "Authorize")) {
                            requestAccessibility()
                        }
                        .controlSize(.mini)
                    }
                }
                .frame(height: 18)

                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                    if let preview = state.progress.seamPreview {
                        Image(decorative: preview, scale: 2)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 58)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        Text(L10n.t("滚动拼接 2 段后在此显示实时接缝预览", "Live seam preview appears after 2 stitched segments"))
                            .font(AirType.caption)
                            .foregroundStyle(.secondary.opacity(0.80))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            state.progress.seamPreview != nil ? AirTheme.glacialBlue.opacity(0.35) : Color.primary.opacity(0.08),
                            lineWidth: 1
                        )
                )

                HStack(spacing: 6) {
                    AirIconButton(icon: "arrow.up", title: L10n.t("上移最近接缝 4 px", "Nudge Latest Seam Up 4 px"), isDisabled: !canMoveSeam(-4), size: CGSize(width: 26, height: 26)) {
                        moveSeam(-4)
                    }
                    AirIconButton(icon: "arrow.down", title: L10n.t("下移最近接缝 4 px", "Nudge Latest Seam Down 4 px"), isDisabled: !canMoveSeam(4), size: CGSize(width: 26, height: 26)) {
                        moveSeam(4)
                    }
                    Button(L10n.t("撤回一段", "Undo Last"), action: undo)
                        .controlSize(.small)
                        .disabled(!state.progress.canUndo)
                    Spacer()
                    Button(L10n.t("取消", "Cancel"), action: cancel)
                        .controlSize(.small)
                    AirPrimaryCTA(title: L10n.t("完成", "Done"), height: 28, compact: true, action: finish)
                        .disabled(state.progress.frames == 0)
                        .opacity(state.progress.frames == 0 ? 0.45 : 1)
                }
                .disabled(state.isFinishing)
            }
            .frame(width: 420)
        }
        .fixedSize()
    }

    private func canMoveSeam(_ delta: Int) -> Bool {
        guard let seam = state.progress.seam, let range = state.progress.seamRange else { return false }
        return delta < 0 ? seam > range.lowerBound : seam < range.upperBound
    }
}
