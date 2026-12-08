import AppKit
import CaptureAirCore
import SwiftUI

@MainActor
final class CaptureCanvas: NSView, NSTextFieldDelegate {
    private enum Stage {
        case selecting
        case choosingWindow
        case loadingWindow
        case editing
        case colorPicking
        case measuring
    }

    private enum HandleKind: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private enum Drag {
        case select(CGPoint)
        case move(CGPoint, CGRect)
        case moveLayer(startPixel: CGPoint, original: AnnotationLayer)
        case resizeLayer(handle: AnnotationLayer.ControlHandle, original: AnnotationLayer)
        case resize(handle: HandleKind, original: CGRect)
        case mark(startPixel: CGPoint, points: [CGPoint])
        case measure(start: CGPoint, end: CGPoint)
    }

    let toolbarState = ToolbarState()
    let modeDockState = CaptureModeDockState()
    var onCancel: (() -> Void)?
    var onOutput: ((CaptureOutput, ImageDocument, ExportScale, CGRect?) -> Void)?
    var onWindow: ((WindowTarget) -> Void)?
    var onScrollRegion: ((CGRect) -> Void)?
    var onRecordRegion: ((CGRect, RecordingFormat) -> Void)?
    var onRecordWindow: ((WindowTarget, RecordingFormat) -> Void)?
    var onMirrorRegion: ((CGRect) -> Void)?
    var onMirrorWindow: ((WindowTarget) -> Void)?
    var onColorPicked: ((SampledColor, ColorCopyFormat) -> Void)?
    var onMeasureCopied: ((String) -> Void)?
    var onStartWhiteboard: (() -> Void)?
    var onStartDelayRegion3s: (() -> Void)?
    var onSilentOCRRegion: ((ImageDocument) -> Void)?
    var onOpenLibrary: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onModeDockOriginRatioChanged: ((CGPoint) -> Void)?
    var resolveToolColor: ((AnnotationTool) -> AnnotationColor)?
    var onToolColorChanged: ((AnnotationTool, AnnotationColor) -> Void)?
    var onGlobalSelectionChanged: ((CGRect?) -> Void)?
    var onGlobalSelectionFinished: ((CGRect, Bool, Bool) -> Bool)?
    var onSingleScreenEditingBegan: (() -> Void)?
    var onModeSynced: ((QuickCaptureSwitchAction) -> Void)?

    private var toolbarHosting: NSHostingView<CaptureToolbar>?

    private let screenFrame: CGRect
    private var globalDragStart: CGPoint?
    private var externalGlobalSelection: CGRect?

    private var selectsScrollRegion: Bool
    private var recordRegionFormat: RecordingFormat?
    private var recordWindowFormat: RecordingFormat?
    private var selectsMirrorRegion: Bool
    private var selectsMirrorWindow: Bool
    private var selectsOCRRegion = false
    private var selectsSilentOCRRegion = false
    private let desktopImage: NSImage
    private let targets: [WindowTarget]
    private var stage: Stage
    private var document: ImageDocument
    private var sourceViewRect: CGRect
    private var capturedWindowImage: NSImage?
    private var selection: CGRect?
    private var hoveredWindow: WindowTarget?
    private var previewLayer: AnnotationLayer?
    private var selectedLayerID: UUID?
    private var pendingSuggestions: [RedactionSuggestion] = []
    private var drag: Drag?
    private var tracking: NSTrackingArea?
    private var textField: NSTextField?
    private var textPixelOrigin: CGPoint?
    private var editingTextLayerID: UUID?
    private var editingTextLayerIsCallout = false
    private var editingTextLayerFontSize: CGFloat?
    private var editingTextLayerColor: AnnotationColor?
    private var message: String?
    private var mousePosition: CGPoint?
    private var colorFormat: ColorCopyFormat
    private let topSafeInset: CGFloat
    private let showModeDock: Bool
    private let modeDockPosition: CaptureModeDockPosition
    private var measureStart: CGPoint?
    private var measureEnd: CGPoint?
    private var modeDockCustomOrigin: CGPoint?
    private var toolbarCustomOrigin: CGPoint?
    private var toolbar: NSVisualEffectView?
    private var modeDock: NSVisualEffectView?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var editingText: Bool { textField != nil }

    private var scaleX: CGFloat { CGFloat(document.sourceImage.width) / max(1, sourceViewRect.width) }
    private var scaleY: CGFloat { CGFloat(document.sourceImage.height) / max(1, sourceViewRect.height) }
    private var modeDockTopY: CGFloat { max(14, topSafeInset + 10) }
    private var topBadgeY: CGFloat {
        if let modeDock, modeDock.frame.minY < max(120, topSafeInset + 90) {
            return modeDock.frame.maxY + 12
        }
        return max(16, topSafeInset + 12)
    }

    init(
        snapshot: ScreenCapture.Snapshot,
        mode: CaptureMode,
        sourceAppName: String?,
        sourceAppVersion: String?,
        defaultScale: ExportScale,
        colorFormat: ColorCopyFormat,
        initialSelection: CGRect? = nil,
        showModeDock: Bool = true,
        modeDockPosition: CaptureModeDockPosition = .topCenter,
        visibleModeDockTabs: [QuickCaptureTab] = QuickCaptureTab.allCases,
        initialModeDockOriginRatio: CGPoint? = nil,
        activeProjectKitBadge: String? = nil
    ) {
        let frame = CGRect(origin: .zero, size: snapshot.screenFrame.size)
        self.screenFrame = snapshot.screenFrame
        self.desktopImage = NSImage(cgImage: snapshot.image, size: frame.size)
        self.sourceViewRect = frame
        self.document = ImageDocument(
            sourceImage: snapshot.image,
            sourceScale: snapshot.scaleFactor,
            sourceAppName: sourceAppName,
            sourceAppVersion: sourceAppVersion
        )
        self.targets = snapshot.windows
        self.selectsScrollRegion = mode == .scrolling
        self.recordRegionFormat = switch mode {
        case .recordRegion: .mp4
        case .recordGIF: .gif
        default: nil
        }
        self.recordWindowFormat = switch mode {
        case .recordWindow: .mp4
        case .recordWindowGIF: .gif
        default: nil
        }
        self.selectsMirrorRegion = mode == .mirrorRegion
        self.selectsMirrorWindow = mode == .mirrorWindow
        self.selectsSilentOCRRegion = mode == .silentOCR
        self.colorFormat = colorFormat
        self.topSafeInset = snapshot.topSafeInset
        self.showModeDock = showModeDock
        self.modeDockPosition = modeDockPosition
        if let ratio = initialModeDockOriginRatio {
            self.modeDockCustomOrigin = CGPoint(x: ratio.x * frame.width, y: ratio.y * frame.height)
        }

        switch mode {
        case .region:
            if let initial = initialSelection?.intersection(frame), initial.width >= 6, initial.height >= 6 {
                stage = .editing
                selection = initial
            } else {
                stage = .selecting
            }
        case .scrolling, .silentOCR, .recordRegion, .recordGIF, .mirrorRegion:
            stage = .selecting
        case .window, .mirrorWindow, .recordWindow, .recordWindowGIF:
            stage = .choosingWindow
        case .fullScreen, .recordFullScreen:
            stage = .editing
            selection = frame
        case .colorPicker:
            stage = .colorPicking
        case .measure:
            stage = .measuring
        }

        super.init(frame: frame)
        toolbarState.exportScale = defaultScale
        modeDockState.visibleTabs = visibleModeDockTabs
        modeDockState.activeProjectKitBadge = activeProjectKitBadge
        syncModeDockState(for: mode)
        setAccessibilityLabel(L10n.t("截图选区", "Capture Area"))
        wantsLayer = true
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    // MARK: - Coordinate Conversion (View Points <-> Source Image Pixels)

    private func toPixel(_ viewPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: (viewPoint.x - sourceViewRect.minX) * scaleX,
            y: (viewPoint.y - sourceViewRect.minY) * scaleY
        )
    }

    private func toPixel(_ viewRect: CGRect) -> CGRect {
        let bounded = viewRect.intersection(sourceViewRect)
        guard !bounded.isEmpty else { return .zero }
        let full = document.fullBounds
        return CGRect(
            x: (bounded.minX - sourceViewRect.minX) * scaleX,
            y: (bounded.minY - sourceViewRect.minY) * scaleY,
            width: bounded.width * scaleX,
            height: bounded.height * scaleY
        ).integral.intersection(full)
    }

    private func toView(_ pixelRect: CGRect) -> CGRect {
        CGRect(
            x: sourceViewRect.minX + pixelRect.minX / scaleX,
            y: sourceViewRect.minY + pixelRect.minY / scaleY,
            width: pixelRect.width / scaleX,
            height: pixelRect.height / scaleY
        )
    }

    // MARK: - Tracking & Cursors

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let pt = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        mousePosition = pt
        updateHoveredWindow(at: pt)
        needsDisplay = true
    }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch stage {
        case .selecting, .colorPicking, .measuring: cursor = .crosshair
        case .choosingWindow: cursor = .pointingHand
        case .loadingWindow: cursor = .arrow
        case .editing:
            cursor = switch toolbarState.tool {
            case .move: .openHand
            case .text: .iBeam
            default: .crosshair
            }
        }
        addCursorRect(bounds, cursor: cursor)
        if stage == .editing, let selection {
            for (_, center) in handlePoints(of: selection) {
                let handle = CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)
                addCursorRect(handle.intersection(bounds), cursor: .crosshair)
            }
        }
        if let toolbar, !toolbar.isHidden { addCursorRect(toolbar.frame, cursor: .arrow) }
        if let modeDock { addCursorRect(modeDock.frame, cursor: .arrow) }
    }

    override func layout() {
        super.layout()
        positionToolbar()
        positionModeDock()
    }

    private var allowsCrossScreenDrag: Bool {
        !selectsScrollRegion && recordRegionFormat == nil && !selectsMirrorRegion && !selectsMirrorWindow
    }

    /// Receives a live cross-screen selection rectangle in AppKit global coordinates from a sibling display.
    func setExternalGlobalSelection(_ globalRect: CGRect?) {
        guard let globalRect else {
            if externalGlobalSelection != nil {
                externalGlobalSelection = nil
                needsDisplay = true
            }
            return
        }
        let inter = screenFrame.intersection(globalRect.standardized)
        if inter.isNull || inter.width < 1 || inter.height < 1 {
            if externalGlobalSelection != nil {
                externalGlobalSelection = nil
                needsDisplay = true
            }
            return
        }
        // Convert AppKit global bottom-left rect into this canvas's flipped top-left coordinates.
        externalGlobalSelection = CGRect(
            x: inter.minX - screenFrame.minX,
            y: screenFrame.maxY - inter.maxY,
            width: inter.width,
            height: inter.height
        )
        needsDisplay = true
    }

    /// Synchronizes capture mode initiated from the dock on another connected display.
    func applySyncedMode(_ action: QuickCaptureSwitchAction) {
        switchMode(action, broadcast: false)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        desktopImage.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        if stage == .colorPicking {
            drawColorPickerOverlay(in: context)
            return
        }
        if stage == .measuring {
            drawMeasureOverlay(in: context)
            return
        }

        let outline = stage == .choosingWindow || stage == .loadingWindow ? hoveredWindow?.rect : (selection ?? externalGlobalSelection)
        let mask = CGMutablePath()
        mask.addRect(bounds)
        if let outline { mask.addRect(outline) }
        context.addPath(mask)
        context.setFillColor(NSColor.black.withAlphaComponent(0.50).cgColor)
        context.fillPath(using: .evenOdd)

        if let capturedWindowImage {
            context.saveGState()
            if let selection { context.clip(to: selection) }
            drawTransparencyGrid(in: sourceViewRect, context: context)
            capturedWindowImage.draw(in: sourceViewRect, from: .zero, operation: .sourceOver, fraction: 1,
                                     respectFlipped: true, hints: nil)
            context.restoreGState()
        }

        if let outline, !outline.isEmpty {
            drawAnnotations(in: context, clipRect: outline)

            // Draw smart redaction review boxes if active.
            if !pendingSuggestions.isEmpty {
                for suggestion in pendingSuggestions {
                    let viewRect = toView(suggestion.rect)
                    context.saveGState()
                    if suggestion.selected {
                        NSColor.systemOrange.withAlphaComponent(0.32).setFill()
                        viewRect.fill()
                        NSColor.systemOrange.setStroke()
                    } else {
                        NSColor.systemGray.withAlphaComponent(0.18).setFill()
                        viewRect.fill()
                        NSColor.systemGray.setStroke()
                    }
                    let border = NSBezierPath(rect: viewRect)
                    border.lineWidth = 1.5
                    border.stroke()
                    context.restoreGState()
                }
            }

            AirTheme.selectionBlue.setStroke()
            let path = NSBezierPath(rect: outline.insetBy(dx: 0.5, dy: 0.5))
            path.lineWidth = 1.5
            path.stroke()

            if stage == .editing {
                for (_, pt) in handlePoints(of: outline) {
                    let dot = CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)
                    context.saveGState()
                    context.setShadow(offset: CGSize(width: 0, height: 1), blur: 3,
                                      color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45))
                    NSColor.white.setFill()
                    NSBezierPath(ovalIn: dot).fill()
                    context.restoreGState()
                    AirTheme.selectionBlue.setStroke()
                    let rim = NSBezierPath(ovalIn: dot.insetBy(dx: 0.5, dy: 0.5))
                    rim.lineWidth = 1.4
                    rim.stroke()
                }
            }
            if stage == .editing || stage == .selecting {
                let pixels = toPixel(outline)
                let label = "\(Int(pixels.width)) × \(Int(pixels.height)) px"
                let minTopY = max(6, topSafeInset + 6)
                let aboveY = outline.minY - 29
                let badgeY = aboveY >= minTopY ? aboveY : max(minTopY, outline.minY + 6)
                drawBadge(label, x: outline.minX, y: badgeY)
            }
        }

        // Live pixel loupe during region selection.
        if stage == .selecting, let pt = mousePosition {
            drawMagnifier(at: pt, in: context, subtitle: nil)
        }

        if !pendingSuggestions.isEmpty {
            let count = pendingSuggestions.filter(\.selected).count
            drawBadge(L10n.t("智能遮盖：发现 \(pendingSuggestions.count) 处敏感信息（已选 \(count)）· 点击框切换 · 回车应用 · Esc 取消",
                             "Smart Redact: \(pendingSuggestions.count) found (\(count) selected) · Click to toggle · Return to apply · Esc"),
                      x: bounds.midX, y: topBadgeY, centered: true)
        } else if let message {
            drawBadge(message, x: bounds.midX, y: topBadgeY, centered: true)
        } else if stage == .choosingWindow {
            let hint = hoveredWindow.map {
                selectsMirrorWindow
                    ? L10n.t("镜像「\($0.name)」  ·  Esc 取消", "Mirror \"\($0.name)\"  ·  Esc to cancel")
                    : L10n.t("截取「\($0.name)」  ·  Esc 取消", "Capture \"\($0.name)\"  ·  Esc to cancel")
            } ?? (targets.isEmpty
                ? L10n.t("此显示器上没有可截取的窗口  ·  Esc 取消", "No capturable windows on this display  ·  Esc to cancel")
                : L10n.t("单击高亮窗口  ·  Esc 取消", "Click a highlighted window  ·  Esc to cancel"))
            drawBadge(hint, x: bounds.midX, y: topBadgeY, centered: true)
        } else if stage == .selecting && drag == nil {
            let hint: String
            if selectsScrollRegion {
                hint = L10n.t("框选可滚动的内容区域  ·  Esc 取消", "Drag to select scrollable area  ·  Esc to cancel")
            } else if selectsSilentOCRRegion {
                hint = L10n.t("框选文字区域，松手直接静默识别并复制  ·  Esc 取消", "Drag over text to copy via Silent OCR  ·  Esc to cancel")
            } else if selectsOCRRegion {
                hint = L10n.t("框选要提取文字 / 二维码的区域，松手即识别  ·  Esc 取消", "Drag over text or QR code to recognize  ·  Esc to cancel")
            } else if selectsMirrorRegion {
                hint = L10n.t("框选要实时镜像的区域  ·  Esc 取消", "Drag to select area for Live Mirror  ·  Esc to cancel")
            } else if let fmt = recordRegionFormat {
                hint = fmt == .gif
                    ? L10n.t("框选 GIF 录制区域  ·  Esc 取消", "Drag to select GIF recording area  ·  Esc to cancel")
                    : L10n.t("框选视频录制区域  ·  Esc 取消", "Drag to select video recording area  ·  Esc to cancel")
            } else {
                hint = L10n.t("拖动框选区域（支持跨屏拼接）· 空格切窗口 · 1–5 快切模式", "Drag to capture (cross-display supported) · Space: Window · 1–5: Modes")
            }
            drawBadge(hint, x: bounds.midX, y: topBadgeY, centered: true)
        } else if stage == .loadingWindow {
            drawBadge(L10n.t("正在截取窗口…", "Capturing window…"), x: bounds.midX, y: topBadgeY, centered: true)
        }
    }

    private func drawAnnotations(in context: CGContext, clipRect: CGRect) {
        context.saveGState()
        context.clip(to: clipRect)

        // Transform into source-pixel coordinates (top-left origin) matching ImageDocument.renderComposite.
        context.translateBy(x: sourceViewRect.minX, y: sourceViewRect.minY)
        context.scaleBy(x: 1 / scaleX, y: 1 / scaleY)

        let allLayers = document.state.layers + (previewLayer.map { [$0] } ?? [])
        let spotlights = allLayers.compactMap { layer -> CGRect? in
            if case .spotlight(let r) = layer.shape { return r }
            return nil
        }
        if !spotlights.isEmpty {
            let clipPixel = toPixel(clipRect)
            let mask = CGMutablePath()
            mask.addRect(clipPixel)
            for rect in spotlights { mask.addRect(rect) }
            context.saveGState()
            context.addPath(mask)
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.56))
            context.fillPath(using: .evenOdd)
            context.restoreGState()
        }

        var stepCounter = 0
        for layer in allLayers {
            if case .stepNumber = layer.shape { stepCounter += 1 }
            if layer.id == editingTextLayerID { continue }
            ImageDocument.draw(layer: layer, stepIndex: stepCounter, in: context, sourceImage: document.sourceImage)
            if layer.id == selectedLayerID {
                context.saveGState()
                context.setStrokeColor(CGColor(srgbRed: 0.15, green: 0.56, blue: 1.0, alpha: 0.95))
                context.setLineWidth(max(2.0, 1.8 * document.sourceScale))
                context.setLineDash(phase: 0, lengths: [8 * document.sourceScale, 5 * document.sourceScale])
                context.stroke(layer.boundingBox.insetBy(dx: -4, dy: -4))
                context.setLineDash(phase: 0, lengths: [])
                let handleR = max(5.5, 5.0 * document.sourceScale)
                for item in layer.controlHandles {
                    let hRect = CGRect(x: item.point.x - handleR, y: item.point.y - handleR, width: handleR * 2, height: handleR * 2)
                    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                    context.fillEllipse(in: hRect)
                    context.setStrokeColor(CGColor(srgbRed: 0.08, green: 0.45, blue: 0.95, alpha: 1))
                    context.setLineWidth(max(2.0, 1.8 * document.sourceScale))
                    context.strokeEllipse(in: hRect)
                }
                context.restoreGState()
            }
        }
        context.restoreGState()
    }

    private func drawTransparencyGrid(in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.clip(to: rect)
        let tile: CGFloat = 10
        NSColor(white: 0.90, alpha: 1).setFill()
        rect.fill()
        NSColor(white: 0.80, alpha: 1).setFill()
        var y = rect.minY
        var row = 0
        while y < rect.maxY {
            var x = rect.minX + (row.isMultiple(of: 2) ? 0 : tile)
            while x < rect.maxX {
                CGRect(x: x, y: y, width: tile, height: tile).fill()
                x += tile * 2
            }
            y += tile
            row += 1
        }
        context.restoreGState()
    }

    private func drawColorPickerOverlay(in context: CGContext) {
        let pt = mousePosition ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let pixelPt = toPixel(pt)
        let sampled = document.samplePixel(at: pixelPt)
        let text: String
        if let sampled {
            let val = colorFormat == .hex ? sampled.hexString : sampled.rgbString
            text = "\(val) · (\(Int(pixelPt.x)), \(Int(pixelPt.y)))"
        } else {
            text = L10n.t("移动鼠标取色", "Move to pick color")
        }
        drawMagnifier(at: pt, in: context, subtitle: text, swatch: sampled?.nsColor)
        drawBadge(L10n.t("点击或回车复制颜色 · Tab 切换 HEX/RGB · 方向键逐像素微调 · Esc 取消",
                         "Click/Return: Copy · Tab: HEX/RGB · Arrows: Nudge 1px · Esc"),
                  x: bounds.midX, y: topBadgeY, centered: true)
    }

    private func drawMeasureOverlay(in context: CGContext) {
        if let start = measureStart, let end = measureEnd {
            let p1 = toPixel(start)
            let p2 = toPixel(end)
            let dx = abs(Int((p2.x - p1.x).rounded()))
            let dy = abs(Int((p2.y - p1.y).rounded()))
            let dist = hypot(p2.x - p1.x, p2.y - p1.y)

            // Draw bounding box + diagonal + axis projections.
            let box = CGRect(spanning: start, end)
            context.saveGState()
            NSColor.systemCyan.withAlphaComponent(0.14).setFill()
            box.fill()
            context.setStrokeColor(NSColor.systemCyan.withAlphaComponent(0.65).cgColor)
            context.setLineWidth(1)
            context.setLineDash(phase: 0, lengths: [4, 4])
            context.stroke(box)

            context.setLineDash(phase: 0, lengths: [])
            context.setStrokeColor(NSColor.systemYellow.cgColor)
            context.setLineWidth(2)
            context.move(to: start)
            context.addLine(to: end)
            context.strokePath()

            for p in [start, end] {
                NSColor.systemYellow.setFill()
                NSBezierPath(ovalIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)).fill()
            }
            context.restoreGState()

            let label = String(format: L10n.t("ΔX %d px · ΔY %d px · 距离 %.1f px", "ΔX %d px · ΔY %d px · Dist %.1f px"), dx, dy, dist)
            drawBadge(label, x: (start.x + end.x) / 2, y: max(topBadgeY, min(start.y, end.y) - 30), centered: true)
            if let pt = mousePosition {
                drawMagnifier(at: pt, in: context, subtitle: nil)
            }
            drawBadge(L10n.t("拖动测量像素距离 · ⌘C 复制数值 · Esc 取消", "Drag to measure pixels · ⌘C Copy · Esc to cancel"), x: bounds.midX, y: topBadgeY, centered: true)
            return
        }

        // Shottr-style automatic 4-way crosshair spacing to nearest UI edges when hovering.
        var summaryBadge = L10n.t("悬停自动探测边缘间距 · 拖动自定义测距 · 方向键微调 · ⌘C 复制 · Esc 取消", "Hover for edge spacing · Drag to measure · Arrows: Nudge · ⌘C Copy · Esc")
        if let pt = mousePosition {
            let pixelPt = toPixel(pt)
            if let spacing = PixelSpacingScanner.measureCrosshair(in: document.sourceImage, at: pixelPt) {
                let leftX = pt.x - CGFloat(spacing.left) / scaleX
                let rightX = pt.x + CGFloat(spacing.right) / scaleX
                let topY = pt.y - CGFloat(spacing.top) / scaleY
                let bottomY = pt.y + CGFloat(spacing.bottom) / scaleY

                let hColor = NSColor(srgbRed: 1.0, green: 0.34, blue: 0.30, alpha: 0.94)
                let vColor = NSColor(srgbRed: 0.14, green: 0.72, blue: 1.0, alpha: 0.94)

                context.saveGState()
                context.setLineWidth(1.5)
                // Horizontal laser + end ticks
                context.setStrokeColor(hColor.cgColor)
                context.move(to: CGPoint(x: leftX, y: pt.y))
                context.addLine(to: CGPoint(x: rightX, y: pt.y))
                context.move(to: CGPoint(x: leftX, y: pt.y - 5))
                context.addLine(to: CGPoint(x: leftX, y: pt.y + 5))
                context.move(to: CGPoint(x: rightX, y: pt.y - 5))
                context.addLine(to: CGPoint(x: rightX, y: pt.y + 5))
                context.strokePath()

                // Vertical laser + end ticks
                context.setStrokeColor(vColor.cgColor)
                context.move(to: CGPoint(x: pt.x, y: topY))
                context.addLine(to: CGPoint(x: pt.x, y: bottomY))
                context.move(to: CGPoint(x: pt.x - 5, y: topY))
                context.addLine(to: CGPoint(x: pt.x + 5, y: topY))
                context.move(to: CGPoint(x: pt.x - 5, y: bottomY))
                context.addLine(to: CGPoint(x: pt.x + 5, y: bottomY))
                context.strokePath()

                // Center anchor dot
                NSColor.white.setFill()
                NSBezierPath(ovalIn: CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6)).fill()
                context.restoreGState()

                if pt.x - leftX >= 34 {
                    drawMicroMeasurePill("\(spacing.left)", center: CGPoint(x: (pt.x + leftX) / 2, y: pt.y - 13), accent: hColor)
                }
                if rightX - pt.x >= 34 {
                    drawMicroMeasurePill("\(spacing.right)", center: CGPoint(x: (pt.x + rightX) / 2, y: pt.y - 13), accent: hColor)
                }
                if pt.y - topY >= 30 {
                    drawMicroMeasurePill("\(spacing.top)", center: CGPoint(x: pt.x + 22, y: (pt.y + topY) / 2), accent: vColor)
                }
                if bottomY - pt.y >= 30 {
                    drawMicroMeasurePill("\(spacing.bottom)", center: CGPoint(x: pt.x + 22, y: (pt.y + bottomY) / 2), accent: vColor)
                }

                summaryBadge = L10n.t("\(spacing.formattedCopyString) · 拖动测距 · ⌘C 复制 · Esc 取消", "\(spacing.formattedCopyString) · Drag to measure · ⌘C Copy · Esc")
            }
            drawMagnifier(at: pt, in: context, subtitle: nil)
        }
        drawBadge(summaryBadge, x: bounds.midX, y: topBadgeY, centered: true)
    }

    private func drawMicroMeasurePill(_ text: String, center: CGPoint, accent: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        let ns = text as NSString
        let size = ns.size(withAttributes: attrs)
        let w = size.width + 10
        let h = size.height + 4
        let rect = CGRect(
            x: max(6, min(bounds.maxX - w - 6, center.x - w / 2)),
            y: max(6, min(bounds.maxY - h - 6, center.y - h / 2)),
            width: w,
            height: h
        )
        let pill = NSBezierPath(roundedRect: rect, xRadius: h / 2, yRadius: h / 2)
        accent.withAlphaComponent(0.92).setFill()
        pill.fill()
        ns.draw(at: CGPoint(x: rect.minX + 5, y: rect.minY + 2), withAttributes: attrs)
    }

    private func drawMagnifier(at point: CGPoint, in context: CGContext, subtitle: String?, swatch: NSColor? = nil) {
        let gridSize = 11
        let cell: CGFloat = 10
        let lensSide = CGFloat(gridSize) * cell
        let footerH: CGFloat = subtitle != nil ? 26 : 18
        let totalW = lensSide + 4
        let totalH = lensSide + footerH + 4

        var originX = point.x + 20
        var originY = point.y + 20
        if originX + totalW > bounds.maxX - 8 { originX = point.x - totalW - 20 }
        if originY + totalH > bounds.maxY - 8 { originY = point.y - totalH - 20 }
        originX = max(8, originX)
        originY = max(8, originY)

        let cardRect = CGRect(x: originX, y: originY, width: totalW, height: totalH)
        let lensRect = CGRect(x: originX + 2, y: originY + 2, width: lensSide, height: lensSide)

        context.saveGState()
        NSColor(srgbRed: 0.08, green: 0.11, blue: 0.17, alpha: 0.94).setFill()
        NSBezierPath(roundedRect: cardRect, xRadius: 8, yRadius: 8).fill()

        let px = toPixel(point)
        let half = gridSize / 2
        let srcRect = CGRect(
            x: max(0, min(CGFloat(document.sourceImage.width - gridSize), floor(px.x) - CGFloat(half))),
            y: max(0, min(CGFloat(document.sourceImage.height - gridSize), floor(px.y) - CGFloat(half))),
            width: CGFloat(gridSize),
            height: CGFloat(gridSize)
        )
        if let patch = document.sourceImage.cropping(to: srcRect) {
            context.saveGState()
            let clipPath = CGPath(roundedRect: lensRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
            context.addPath(clipPath)
            context.clip()
            context.interpolationQuality = .none
            context.translateBy(x: lensRect.minX, y: lensRect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(patch, in: CGRect(origin: .zero, size: lensRect.size))
            context.restoreGState()
        }

        // Center pixel crosshair box.
        let centerRect = CGRect(
            x: lensRect.minX + CGFloat(half) * cell,
            y: lensRect.minY + CGFloat(half) * cell,
            width: cell, height: cell
        )
        NSColor.systemCyan.setStroke()
        let ch = NSBezierPath(rect: centerRect)
        ch.lineWidth = 1.5
        ch.stroke()

        let footerText = subtitle ?? "\(Int(px.x)), \(Int(px.y)) px"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        var textX = originX + 6
        let textY = lensRect.maxY + 4
        if let swatch {
            swatch.setFill()
            let sw = CGRect(x: textX, y: textY + 2, width: 10, height: 10)
            NSBezierPath(roundedRect: sw, xRadius: 2, yRadius: 2).fill()
            textX += 14
        }
        (String(footerText.prefix(24)) as NSString).draw(at: CGPoint(x: textX, y: textY), withAttributes: attrs)
        context.restoreGState()
    }

    // MARK: - Mouse & Keyboard Events

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        mousePosition = pt
        updateHoveredWindow(at: pt)
        if stage == .selecting || stage == .colorPicking || stage == .measuring {
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        updateHoveredWindow(at: CGPoint(x: -1, y: -1))
    }

    override func mouseDown(with event: NSEvent) {
        if window?.isKeyWindow == false {
            window?.makeKey()
            window?.makeFirstResponder(self)
        }
        let point = convert(event.locationInWindow, from: nil)
        mousePosition = point
        message = nil

        if stage == .colorPicking {
            if let sampled = document.samplePixel(at: toPixel(point)) {
                onColorPicked?(sampled, colorFormat)
            }
            return
        }

        if stage == .measuring {
            measureStart = point
            measureEnd = point
            drag = .measure(start: point, end: point)
            needsDisplay = true
            return
        }

        // Toggle smart redaction suggestion boxes if reviewing them.
        if !pendingSuggestions.isEmpty {
            if let idx = pendingSuggestions.firstIndex(where: { toView($0.rect).contains(point) }) {
                pendingSuggestions[idx].selected.toggle()
                needsDisplay = true
                return
            }
        }

        switch stage {
        case .selecting:
            drag = .select(point)
            globalDragStart = allowsCrossScreenDrag ? NSEvent.mouseLocation : nil
            selection = CGRect(origin: point, size: .zero)
        case .choosingWindow:
            updateHoveredWindow(at: point)
            guard let hoveredWindow else { return }
            if let fmt = recordWindowFormat {
                onRecordWindow?(hoveredWindow, fmt)
            } else if selectsMirrorWindow {
                onMirrorWindow?(hoveredWindow)
            } else {
                stage = .loadingWindow
                onWindow?(hoveredWindow)
            }
        case .loadingWindow, .colorPicking, .measuring:
            break
        case .editing:
            if finishText(commit: true) { return }
            guard let selection else { return }

            if let resize = resizeDrag(at: point, selection: selection) {
                drag = resize
            } else if selection.contains(point) {
                let px = toPixel(point)
                let hitTolerance = 14 * document.sourceScale

                // First: check control handles on the currently selected layer (in ANY tool!)
                if let selID = selectedLayerID,
                   let selected = document.state.layers.first(where: { $0.id == selID }),
                   let handle = selected.hitTestHandle(px, tolerance: hitTolerance) {
                    drag = .resizeLayer(handle: handle, original: selected)
                    refresh()
                    return
                }

                let hitLayer = document.topmostLayer(at: px, tolerance: hitTolerance)

                // Double-clicking any existing text / callout layer edits it in place in ANY tool!
                if event.clickCount == 2, let hitLayer, isEditableTextLayer(hitLayer) {
                    beginEditingExistingTextLayer(hitLayer)
                    refresh()
                    return
                }
                if event.clickCount == 2, toolbarState.tool == .move, hitLayer == nil {
                    perform(.output(.copy))
                    return
                }

                // Direct layer drag without switching tools:
                // - in .move tool: click any layer
                // - in ANY drawing tool: hold Option (⌥) + click any layer, OR drag the currently selected layer
                let wantsDirectLayerDrag = toolbarState.tool == .move
                    || event.modifierFlags.contains(.option)
                    || (hitLayer != nil && hitLayer?.id == selectedLayerID)

                if wantsDirectLayerDrag, let hitLayer {
                    selectedLayerID = hitLayer.id
                    toolbarState.hasSelectedLayer = true
                    toolbarState.selectedRedactionStyle = hitLayer.redactionStyle
                    toolbarState.color = hitLayer.color
                    if let handle = hitLayer.hitTestHandle(px, tolerance: hitTolerance) {
                        drag = .resizeLayer(handle: handle, original: hitLayer)
                    } else {
                        drag = .moveLayer(startPixel: px, original: hitLayer)
                    }
                    refresh()
                    return
                }

                toolbarState.selectedRedactionStyle = nil
                switch toolbarState.tool {
                case .move:
                    selectedLayerID = nil
                    toolbarState.hasSelectedLayer = false
                    drag = .move(point, selection)
                case .text, .callout:
                    selectedLayerID = nil
                    toolbarState.hasSelectedLayer = false
                    beginText(at: point)
                case .stepNumber:
                    selectedLayerID = nil
                    toolbarState.hasSelectedLayer = false
                    let layer = AnnotationLayer(
                        shape: .stepNumber(px),
                        color: toolbarState.color,
                        strokeWidth: currentPixelStrokeWidth
                    )
                    document.appendLayer(layer)
                case .stamp:
                    selectedLayerID = nil
                    toolbarState.hasSelectedLayer = false
                    let layer = AnnotationLayer(
                        shape: .stamp(kind: toolbarState.stampKind, center: px),
                        color: toolbarState.color,
                        strokeWidth: currentPixelStrokeWidth
                    )
                    document.appendLayer(layer)
                default:
                    selectedLayerID = nil
                    toolbarState.hasSelectedLayer = false
                    drag = .mark(startPixel: px, points: [px])
                }
            }
        }
        refresh()
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        mousePosition = pt
        // Recover seamlessly if the user pressed the mouse button a few milliseconds
        // before the capture overlay finished appearing on screen.
        if drag == nil, stage == .selecting, modeDock?.frame.contains(pt) != true {
            if window?.isKeyWindow == false {
                window?.makeKey()
                window?.makeFirstResponder(self)
            }
            drag = .select(pt)
            globalDragStart = allowsCrossScreenDrag ? NSEvent.mouseLocation : nil
            selection = CGRect(origin: pt, size: .zero)
            refresh()
            return
        }
        updateDrag(to: pt)
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        let pt = convert(event.locationInWindow, from: nil)
        mousePosition = pt
        updateDrag(to: pt)
        let pendingGlobalStart = globalDragStart
        globalDragStart = nil
        switch drag {
        case .select:
            if allowsCrossScreenDrag, let gStart = pendingGlobalStart {
                let globalRect = CGRect(spanning: gStart, NSEvent.mouseLocation)
                onGlobalSelectionChanged?(nil)
                if globalRect.width >= 6, globalRect.height >= 6,
                   onGlobalSelectionFinished?(globalRect, selectsOCRRegion, selectsSilentOCRRegion) == true {
                    self.drag = nil
                    return
                }
            }
            if let selection, selection.width >= 6, selection.height >= 6 {
                onSingleScreenEditingBegan?()
                if selectsScrollRegion {
                    self.selection = nil
                    if selection.width >= 48, selection.height >= 64 {
                        onScrollRegion?(selection)
                    } else {
                        show(L10n.t("请选择至少 48 × 64 点的滚动区域。", "Select a scrollable area of at least 48 × 64 pt."))
                    }
                } else if selectsSilentOCRRegion {
                    var exportDoc = document
                    exportDoc.setCropRect(toPixel(selection))
                    onSilentOCRRegion?(exportDoc)
                } else if selectsOCRRegion {
                    var exportDoc = document
                    exportDoc.setCropRect(toPixel(selection))
                    onOutput?(.recognizeText, exportDoc, .original2x, nil)
                } else if selectsMirrorRegion {
                    self.selection = nil
                    if selection.width >= 48, selection.height >= 48 {
                        onMirrorRegion?(selection)
                    } else {
                        show(L10n.t("请选择至少 48 × 48 点的镜像区域。", "Select a mirror area of at least 48 × 48 pt."))
                    }
                } else if let fmt = recordRegionFormat {
                    self.selection = nil
                    if selection.width >= 64, selection.height >= 64 {
                        onRecordRegion?(selection, fmt)
                    } else {
                        show(L10n.t("请选择至少 64 × 64 点的录制区域。", "Select a recording area of at least 64 × 64 pt."))
                    }
                } else {
                    stage = .editing
                }
            } else {
                selection = nil
            }
        case .mark:
            if let previewLayer {
                document.appendLayer(previewLayer)
            }
        case .move, .moveLayer, .resizeLayer, .resize, .measure:
            break
        }

        self.drag = nil
        previewLayer = nil
        refresh()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            if !pendingSuggestions.isEmpty {
                pendingSuggestions.removeAll()
                needsDisplay = true
                return
            }
            if stage == .editing, !editingText, selectedLayerID != nil {
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
                refresh()
                return
            }
            cancelOperation(nil)
            return
        }

        // Space toggles Region <-> Window seamlessly while choosing capture area.
        if event.keyCode == 49, !editingText, drag == nil {
            if stage == .selecting && !selectsScrollRegion && !selectsOCRRegion && !selectsSilentOCRRegion && !selectsMirrorRegion && recordRegionFormat == nil {
                switchMode(.window)
                return
            } else if stage == .choosingWindow && !selectsMirrorWindow && recordWindowFormat == nil {
                switchMode(.tab(.region))
                return
            }
        }

        if (event.keyCode == 51 || event.keyCode == 117), stage == .editing, !editingText {
            if let selID = selectedLayerID {
                document.removeLayer(id: selID)
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
                refresh()
                return
            }
            // No layer selected: Backspace quickly clears selection to re-draw without exiting capture.
            selection = nil
            stage = .selecting
            toolbarCustomOrigin = nil
            refresh()
            return
        }

        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if !pendingSuggestions.isEmpty {
                commitPendingSuggestions()
                return
            }
            if stage == .colorPicking, let pt = mousePosition,
               let sampled = document.samplePixel(at: toPixel(pt)) {
                onColorPicked?(sampled, colorFormat)
                return
            }
            if stage == .editing, !editingText {
                perform(.output(.copy))
                return
            }
        }

        if event.keyCode == 48 && stage == .colorPicking { // Tab toggles HEX/RGB
            colorFormat = colorFormat == .hex ? .rgb : .hex
            needsDisplay = true
            return
        }

        // Digits 1–5 quickly switch capture mode when not typing text.
        if !editingText, drag == nil,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let chars = event.charactersIgnoringModifiers {
            switch chars {
            case "1": switchMode(.tab(.region)); return
            case "2": switchMode(.tab(.scrolling)); return
            case "3": switchMode(.tab(.recordMP4)); return
            case "4": switchMode(.tab(.recordGIF)); return
            case "5": switchMode(.tab(.ocr)); return
            default: break
            }
        }

        // Physical arrow keys nudge 1px in color picker or move selection in editing mode.
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        if [123, 124, 125, 126].contains(event.keyCode) {
            let dx: CGFloat = event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0
            let dy: CGFloat = event.keyCode == 126 ? -step : event.keyCode == 125 ? step : 0
            if stage == .colorPicking || (stage == .measuring && measureStart == nil) {
                let current = mousePosition ?? CGPoint(x: bounds.midX, y: bounds.midY)
                mousePosition = bounds.clampedPoint(CGPoint(x: current.x + dx / scaleX, y: current.y + dy / scaleY))
                needsDisplay = true
                return
            }
            if stage == .editing, !editingText {
                if let selID = selectedLayerID,
                   let layer = document.state.layers.first(where: { $0.id == selID }) {
                    document.updateLayer(layer.translated(dx: dx * scaleX, dy: dy * scaleY))
                    refresh()
                    return
                }
                if let selection {
                    if event.modifierFlags.contains(.option) {
                        let nextW = max(12, min(sourceViewRect.maxX - selection.minX, selection.width + dx))
                        let nextH = max(12, min(sourceViewRect.maxY - selection.minY, selection.height + dy))
                        self.selection = CGRect(x: selection.minX, y: selection.minY, width: nextW, height: nextH)
                    } else {
                        self.selection = moved(selection, dx: dx, dy: dy)
                    }
                    refresh()
                    return
                }
            }
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if !pendingSuggestions.isEmpty {
            pendingSuggestions.removeAll()
            needsDisplay = true
            return
        }
        if !finishText(commit: false) { onCancel?() }
    }

    func handleCommand(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()

        if stage == .measuring, mods == .command, key == "c" {
            if let start = measureStart, let end = measureEnd {
                let p1 = toPixel(start)
                let p2 = toPixel(end)
                let dx = abs(Int((p2.x - p1.x).rounded()))
                let dy = abs(Int((p2.y - p1.y).rounded()))
                let dist = hypot(p2.x - p1.x, p2.y - p1.y)
                onMeasureCopied?(String(format: L10n.t("ΔX: %d px, ΔY: %d px, 距离: %.1f px", "ΔX: %d px, ΔY: %d px, Dist: %.1f px"), dx, dy, dist))
                return true
            }
            if let pt = mousePosition,
               let spacing = PixelSpacingScanner.measureCrosshair(in: document.sourceImage, at: toPixel(pt)) {
                onMeasureCopied?(spacing.formattedCopyString)
                return true
            }
        }

        guard stage == .editing, !editingText else { return false }
        if mods == .command {
            switch key {
            case "z": perform(.undo)
            case "c": perform(.output(.copy))
            case "s": perform(.output(.quickSave))
            case "e": perform(.output(.openEditor))
            case "o": perform(.output(.recognizeText))
            default: return false
            }
            return true
        }
        if mods == [.command, .shift] {
            switch key {
            case "z": perform(.redo)
            case "s": perform(.output(.saveAs))
            default: return false
            }
            return true
        }
        return false
    }

    func showWindow(_ image: CGImage, at target: WindowTarget) {
        guard stage == .loadingWindow else { return }
        let nominal = target.window.frame.size
        guard nominal.width > 0, nominal.height > 0 else {
            windowFailed(L10n.t("该窗口已不可用，请选择其他窗口。", "This window is no longer available. Choose another window."))
            return
        }
        let maxWidth = max(1, bounds.width - 24)
        let maxHeight = max(1, bounds.height - 82)
        let fit = min(1, maxWidth / nominal.width, maxHeight / nominal.height)
        let size = CGSize(width: nominal.width * fit, height: nominal.height * fit)
        let rect = CGRect(
            x: min(max(target.rect.minX, 12), bounds.maxX - size.width - 12),
            y: min(max(target.rect.minY, 25), bounds.maxY - size.height - 47),
            width: size.width, height: size.height
        )
        capturedWindowImage = NSImage(cgImage: image, size: size)
        sourceViewRect = rect
        let scale = max(1, CGFloat(image.width) / max(1, nominal.width))
        document = ImageDocument(
            sourceImage: image,
            sourceScale: scale,
            sourceAppName: target.appName
        )
        selection = rect
        hoveredWindow = nil
        stage = .editing
        refresh()
    }

    func windowFailed(_ message: String) {
        stage = .choosingWindow
        show(message)
    }

    func show(_ message: String) {
        self.message = message
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(insertNewline(_:)) { return finishText(commit: true) }
        if selector == #selector(cancelOperation(_:)) { return finishText(commit: false) }
        return false
    }

    // MARK: - Drag & Tool Logic

    private var currentPixelStrokeWidth: CGFloat {
        toolbarState.stroke.points * document.sourceScale
    }

    private var currentPixelFontSize: CGFloat {
        toolbarState.fontSize.points * document.sourceScale
    }

    private func updateHoveredWindow(at point: CGPoint) {
        guard stage == .choosingWindow else { return }
        let next = targets.first { $0.rect.contains(point) }
        if next?.window.windowID != hoveredWindow?.window.windowID {
            hoveredWindow = next
            message = nil
            needsDisplay = true
        }
    }

    private func updateDrag(to point: CGPoint) {
        guard let drag else { return }
        let bounded = sourceViewRect.clampedPoint(point)
        switch drag {
        case .select(let start):
            if allowsCrossScreenDrag, let gStart = globalDragStart {
                let globalRect = CGRect(spanning: gStart, NSEvent.mouseLocation)
                let inter = screenFrame.intersection(globalRect)
                if !inter.isNull && inter.width >= 1 && inter.height >= 1 {
                    selection = CGRect(
                        x: inter.minX - screenFrame.minX,
                        y: screenFrame.maxY - inter.maxY,
                        width: inter.width,
                        height: inter.height
                    )
                } else {
                    selection = CGRect(spanning: start, bounded)
                }
                onGlobalSelectionChanged?(globalRect)
            } else {
                selection = CGRect(spanning: start, bounded)
            }
        case .move(let start, let rect):
            selection = moved(rect, dx: point.x - start.x, dy: point.y - start.y)
        case .moveLayer(let startPixel, let original):
            let endPixel = toPixel(bounded)
            let movedLayer = original.translated(dx: endPixel.x - startPixel.x, dy: endPixel.y - startPixel.y)
            document.updateLayer(movedLayer)
        case .resizeLayer(let handle, let original):
            let targetPixel = toPixel(bounded)
            let shiftHeld = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            let updated = original.resized(handle: handle, to: targetPixel, shiftSnap: shiftHeld)
            document.updateLayer(updated)
        case .resize(let handle, let orig):
            selection = resized(orig, handle: handle, to: bounded)
        case .measure(let start, _):
            measureStart = start
            measureEnd = bounded
            self.drag = .measure(start: start, end: bounded)
        case .mark(let startPixel, var points):
            guard let selection else { return }
            let clampedView = selection.clampedPoint(point)
            let endPixel = toPixel(clampedView)
            let shiftHeld = NSEvent.modifierFlags.contains(.shift)
            let rectPixel: CGRect = {
                if shiftHeld && (toolbarState.tool == .rectangle || toolbarState.tool == .ellipse) {
                    let dx = endPixel.x - startPixel.x
                    let dy = endPixel.y - startPixel.y
                    let side = max(abs(dx), abs(dy))
                    let target = CGPoint(x: startPixel.x + (dx >= 0 ? side : -side), y: startPixel.y + (dy >= 0 ? side : -side))
                    return CGRect(spanning: startPixel, target)
                }
                return CGRect(spanning: startPixel, endPixel)
            }()
            let snappedEnd: CGPoint = {
                guard shiftHeld && (toolbarState.tool == .line || toolbarState.tool == .arrow) else { return endPixel }
                let dx = endPixel.x - startPixel.x
                let dy = endPixel.y - startPixel.y
                let dist = hypot(dx, dy)
                let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
                return CGPoint(x: startPixel.x + cos(angle) * dist, y: startPixel.y + sin(angle) * dist)
            }()
            let shape: AnnotationLayer.Shape?
            switch toolbarState.tool {
            case .arrow:
                shape = hypot(snappedEnd.x - startPixel.x, snappedEnd.y - startPixel.y) >= 6 ? .arrow(start: startPixel, tip: snappedEnd) : nil
            case .line:
                shape = hypot(snappedEnd.x - startPixel.x, snappedEnd.y - startPixel.y) >= 6 ? .line(start: startPixel, end: snappedEnd) : nil
            case .rectangle:
                shape = rectPixel.width >= 4 && rectPixel.height >= 4 ? .rectangle(rectPixel) : nil
            case .ellipse:
                shape = rectPixel.width >= 4 && rectPixel.height >= 4 ? .ellipse(rectPixel) : nil
            case .spotlight:
                shape = rectPixel.width >= 8 && rectPixel.height >= 8 ? .spotlight(rectPixel) : nil
            case .loupe:
                let radius = hypot(endPixel.x - startPixel.x, endPixel.y - startPixel.y)
                shape = radius >= 18 * document.sourceScale
                    ? .loupe(center: startPixel, radius: radius, magnification: 2.0) : nil
            case .solidRedact:
                shape = rectPixel.width >= 4 && rectPixel.height >= 4 ? .solidRedact(rectPixel) : nil
            case .blur:
                shape = rectPixel.width >= 4 && rectPixel.height >= 4
                    ? .blur(rect: rectPixel, radius: max(10, 9 * document.sourceScale)) : nil
            case .mosaic:
                shape = rectPixel.width >= 4 && rectPixel.height >= 4
                    ? .mosaic(rect: rectPixel, blockSize: max(12, 11 * document.sourceScale)) : nil
            case .brush:
                if let last = points.last, hypot(endPixel.x - last.x, endPixel.y - last.y) >= 2 {
                    points.append(endPixel)
                    self.drag = .mark(startPixel: startPixel, points: points)
                }
                shape = points.count >= 2 ? .brush(points) : nil
            case .highlighter:
                if let last = points.last, hypot(endPixel.x - last.x, endPixel.y - last.y) >= 2 {
                    points.append(endPixel)
                    self.drag = .mark(startPixel: startPixel, points: points)
                }
                shape = points.count >= 2 ? .highlighter(points) : nil
            case .move, .text, .callout, .stepNumber, .stamp:
                shape = nil
            }
            previewLayer = shape.map {
                AnnotationLayer(shape: $0, color: toolbarState.color, strokeWidth: currentPixelStrokeWidth)
            }
        }
        refresh()
    }

    private func moved(_ rect: CGRect, dx: CGFloat, dy: CGFloat) -> CGRect {
        CGRect(
            x: min(max(sourceViewRect.minX, rect.minX + dx), sourceViewRect.maxX - rect.width),
            y: min(max(sourceViewRect.minY, rect.minY + dy), sourceViewRect.maxY - rect.height),
            width: rect.width, height: rect.height
        )
    }

    private func resized(_ orig: CGRect, handle: HandleKind, to point: CGPoint) -> CGRect {
        let minSide: CGFloat = 8
        var minX = orig.minX, maxX = orig.maxX, minY = orig.minY, maxY = orig.maxY
        switch handle {
        case .topLeft:     minX = min(point.x, maxX - minSide); minY = min(point.y, maxY - minSide)
        case .top:         minY = min(point.y, maxY - minSide)
        case .topRight:    maxX = max(point.x, minX + minSide); minY = min(point.y, maxY - minSide)
        case .right:       maxX = max(point.x, minX + minSide)
        case .bottomRight: maxX = max(point.x, minX + minSide); maxY = max(point.y, minY + minSide)
        case .bottom:      maxY = max(point.y, minY + minSide)
        case .bottomLeft:  minX = min(point.x, maxX - minSide); maxY = max(point.y, minY + minSide)
        case .left:        minX = min(point.x, maxX - minSide)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).intersection(sourceViewRect)
    }

    private func handlePoints(of rect: CGRect) -> [(HandleKind, CGPoint)] {
        [
            (.topLeft, CGPoint(x: rect.minX, y: rect.minY)),
            (.top, CGPoint(x: rect.midX, y: rect.minY)),
            (.topRight, CGPoint(x: rect.maxX, y: rect.minY)),
            (.right, CGPoint(x: rect.maxX, y: rect.midY)),
            (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY)),
            (.bottom, CGPoint(x: rect.midX, y: rect.maxY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY)),
            (.left, CGPoint(x: rect.minX, y: rect.midY))
        ]
    }

    private func resizeDrag(at point: CGPoint, selection: CGRect) -> Drag? {
        guard let hit = handlePoints(of: selection).first(where: { hypot(point.x - $0.1.x, point.y - $0.1.y) <= 8 }) else {
            return nil
        }
        return .resize(handle: hit.0, original: selection)
    }

    private func isEditableTextLayer(_ layer: AnnotationLayer) -> Bool {
        switch layer.shape {
        case .text, .callout: return true
        default: return false
        }
    }

    private func beginEditingExistingTextLayer(_ layer: AnnotationLayer) {
        let initialText: String
        let pixelOrigin: CGPoint
        let pixelFontSize: CGFloat
        let isCallout: Bool
        switch layer.shape {
        case .text(let content, let origin, let fontSize):
            initialText = content
            pixelOrigin = origin
            pixelFontSize = fontSize
            isCallout = false
        case .callout(let content, let origin, let fontSize):
            initialText = content
            pixelOrigin = origin
            pixelFontSize = fontSize
            isCallout = true
        default:
            return
        }
        selectedLayerID = layer.id
        toolbarState.hasSelectedLayer = true
        toolbarState.color = layer.color
        editingTextLayerID = layer.id
        editingTextLayerIsCallout = isCallout
        editingTextLayerFontSize = pixelFontSize
        editingTextLayerColor = layer.color

        let viewPoint = CGPoint(
            x: sourceViewRect.minX + pixelOrigin.x / scaleX,
            y: sourceViewRect.minY + pixelOrigin.y / scaleY
        )
        presentTextField(
            at: viewPoint,
            pixelOrigin: pixelOrigin,
            initialText: initialText,
            isCallout: isCallout,
            color: layer.color,
            pixelFontSize: pixelFontSize
        )
    }

    private func beginText(at point: CGPoint) {
        editingTextLayerID = nil
        editingTextLayerIsCallout = toolbarState.tool == .callout
        editingTextLayerFontSize = nil
        editingTextLayerColor = nil
        let clampedPoint = CGPoint(
            x: min(max(8, point.x), bounds.maxX - 128),
            y: min(max(8, point.y), bounds.maxY - 36)
        )
        presentTextField(
            at: clampedPoint,
            pixelOrigin: toPixel(clampedPoint),
            initialText: "",
            isCallout: toolbarState.tool == .callout,
            color: toolbarState.color,
            pixelFontSize: currentPixelFontSize
        )
    }

    private func presentTextField(
        at viewPoint: CGPoint,
        pixelOrigin: CGPoint,
        initialText: String,
        isCallout: Bool,
        color: AnnotationColor,
        pixelFontSize: CGFloat
    ) {
        let displayFontSize = max(12, pixelFontSize / scaleY)
        let fieldHeight = max(28, ceil(displayFontSize * 1.45))
        let fieldWidth = min(300, max(140, bounds.width - viewPoint.x - 12))
        let clampedOrigin = CGPoint(
            x: min(max(8, viewPoint.x), bounds.maxX - fieldWidth - 8),
            y: min(max(8, viewPoint.y), bounds.maxY - fieldHeight - 8)
        )
        let field = NSTextField(frame: CGRect(origin: clampedOrigin, size: CGSize(width: fieldWidth, height: fieldHeight)))
        field.stringValue = initialText
        field.placeholderString = isCallout ? L10n.t("输入批注标签，回车确认", "Enter callout, press Return") : L10n.t("输入文字，回车确认", "Enter text, press Return")
        field.font = .systemFont(ofSize: displayFontSize, weight: .semibold)
        if isCallout {
            field.textColor = (color == .white || color == .yellow) ? .black : .white
            field.backgroundColor = color.nsColor
        } else {
            field.textColor = color.nsColor
            field.backgroundColor = NSColor.black.withAlphaComponent(0.35)
        }
        field.drawsBackground = true
        field.isBezeled = false
        field.focusRingType = .none
        field.delegate = self
        field.usesSingleLineMode = true
        field.setAccessibilityLabel(L10n.t("标注文字", "Annotation Text"))
        textField = field
        textPixelOrigin = editingTextLayerID != nil ? pixelOrigin : toPixel(clampedOrigin)
        addSubview(field, positioned: .above, relativeTo: toolbar)
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    @discardableResult
    private func finishText(commit: Bool) -> Bool {
        guard let field = textField, let origin = textPixelOrigin else { return false }
        let value = (field.currentEditor()?.string ?? field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        let existingID = editingTextLayerID
        let isCallout = editingTextLayerIsCallout
        let preservedFont = editingTextLayerFontSize ?? currentPixelFontSize
        let preservedColor = editingTextLayerColor ?? toolbarState.color
        textField = nil
        textPixelOrigin = nil
        editingTextLayerID = nil
        editingTextLayerFontSize = nil
        editingTextLayerColor = nil
        window?.makeFirstResponder(self)
        field.removeFromSuperview()

        if commit {
            if let existingID {
                if value.isEmpty {
                    document.removeLayer(id: existingID)
                    selectedLayerID = nil
                    toolbarState.hasSelectedLayer = false
                } else if var existing = document.state.layers.first(where: { $0.id == existingID }) {
                    existing.shape = isCallout
                        ? .callout(content: value, origin: origin, fontSize: preservedFont)
                        : .text(content: value, origin: origin, fontSize: preservedFont)
                    existing.color = preservedColor
                    document.updateLayer(existing)
                }
            } else if !value.isEmpty {
                let shape: AnnotationLayer.Shape = isCallout
                    ? .callout(content: value, origin: origin, fontSize: preservedFont)
                    : .text(content: value, origin: origin, fontSize: preservedFont)
                let layer = AnnotationLayer(
                    shape: shape,
                    color: toolbarState.color,
                    strokeWidth: currentPixelStrokeWidth
                )
                document.appendLayer(layer)
            }
        }
        refresh()
        return true
    }

    private func runSmartRedaction() {
        guard !toolbarState.isAnalyzing, let selection else { return }
        toolbarState.isAnalyzing = true
        let cropPixels = toPixel(selection)
        var snapshotDoc = document
        snapshotDoc.setCropRect(cropPixels)
        guard let rendered = try? snapshotDoc.renderForAnalysis() else {
            toolbarState.isAnalyzing = false
            show(L10n.t("无法分析当前区域。", "Couldn't analyze the selected area."))
            return
        }
        show(L10n.t("正在本地检测敏感信息…", "Detecting sensitive info on-device…"))
        Task.detached(priority: .userInitiated) {
            let result = try? VisionService.analyze(rendered)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.toolbarState.isAnalyzing = false
                let found = (result?.suggestions ?? []).map { item -> RedactionSuggestion in
                    var shifted = item
                    // Convert crop-relative pixel coordinates back to full source-image pixel coordinates.
                    shifted = RedactionSuggestion(
                        id: item.id, kind: item.kind, preview: item.preview,
                        rect: item.rect.offsetBy(dx: cropPixels.minX, dy: cropPixels.minY),
                        selected: true
                    )
                    return shifted
                }
                if found.isEmpty {
                    self.show(L10n.t("未检测到邮箱、手机号或密钥。", "No emails, phone numbers, or keys detected."))
                } else {
                    self.pendingSuggestions = found
                    self.message = nil
                    self.needsDisplay = true
                }
            }
        }
    }

    private func commitPendingSuggestions() {
        let chosen = pendingSuggestions.filter(\.selected)
        pendingSuggestions.removeAll()
        if !chosen.isEmpty {
            document.mutate { state in
                for item in chosen {
                    state.layers.append(AnnotationLayer(shape: .solidRedact(item.rect), color: .black, strokeWidth: 4))
                }
            }
            show(L10n.t("已遮盖 \(chosen.count) 处敏感信息。", "Redacted \(chosen.count) sensitive item(s)."))
        }
        refresh()
    }

    private func perform(_ action: ToolbarAction) {
        guard stage == .editing else { return }
        if case .cancel = action {
            cancelOperation(nil)
            return
        }
        if !pendingSuggestions.isEmpty {
            commitPendingSuggestions()
        }
        finishText(commit: true)
        message = nil
        switch action {
        case .tool(let tool):
            toolbarState.tool = tool
            if tool != .move {
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
            }
            if tool.supportsColor {
                toolbarState.color = resolveToolColor?(tool) ?? tool.defaultColor
            }
        case .color(let color):
            toolbarState.color = color
            if toolbarState.tool.supportsColor {
                onToolColorChanged?(toolbarState.tool, color)
            }
            if let selID = selectedLayerID,
               var layer = document.state.layers.first(where: { $0.id == selID }) {
                layer.color = color
                document.updateLayer(layer)
            }
        case .stroke(let preset):
            toolbarState.stroke = preset
            if let selID = selectedLayerID,
               var layer = document.state.layers.first(where: { $0.id == selID }) {
                layer.strokeWidth = currentPixelStrokeWidth
                document.updateLayer(layer)
            }
        case .fontSize(let preset):
            toolbarState.fontSize = preset
        case .stampKind(let kind):
            toolbarState.stampKind = kind
        case .redactionStyle(let style):
            if let selID = selectedLayerID,
               let layer = document.state.layers.first(where: { $0.id == selID }) {
                let updated = layer.withRedactionStyle(style, sourceScale: document.sourceScale)
                document.updateLayer(updated)
                toolbarState.selectedRedactionStyle = updated.redactionStyle
            }
        case .deleteSelectedLayer:
            if let selID = selectedLayerID {
                document.removeLayer(id: selID)
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
                toolbarState.selectedRedactionStyle = nil
            }
        case .exportScale(let scale):
            toolbarState.exportScale = scale
        case .undo:
            document.undo()
        case .redo:
            document.redo()
        case .smartRedact:
            runSmartRedaction()
        case .output(let output):
            guard let selection else {
                show(CaptureError.unableToRender.localizedDescription)
                return
            }
            var exportDoc = document
            exportDoc.setCropRect(toPixel(selection))
            let regionForMemory = capturedWindowImage == nil ? selection : nil
            onOutput?(output, exportDoc, toolbarState.exportScale, regionForMemory)
        case .cancel:
            break
        }
        refresh()
    }

    private func makeToolbar() -> NSVisualEffectView {
        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .withinWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 14
        background.layer?.masksToBounds = true

        let content = NSHostingView(rootView: CaptureToolbar(
            state: toolbarState,
            onDragDelta: { [weak self] delta in self?.moveToolbar(by: delta) },
            perform: { [weak self] in self?.perform($0) }
        ))
        toolbarHosting = content
        let size = content.fittingSize
        background.setFrameSize(size)
        content.frame = CGRect(origin: .zero, size: size)
        content.autoresizingMask = [.width, .height]
        background.addSubview(content)
        return background
    }

    private func positionToolbar() {
        guard stage == .editing, let selection, let toolbar else { return }
        if let hosting = toolbarHosting {
            let fitted = hosting.fittingSize
            if abs(fitted.width - toolbar.frame.width) > 0.5 || abs(fitted.height - toolbar.frame.height) > 0.5 {
                toolbar.setFrameSize(fitted)
            }
        }
        let size = toolbar.frame.size
        let margin: CGFloat = 8
        let minTop = max(margin, topSafeInset + margin)
        let defaultX = max(margin, min(selection.maxX - size.width, bounds.maxX - size.width - margin))
        let below = selection.maxY + margin
        let above = selection.minY - size.height - 32
        let bottom = bounds.maxY - size.height - margin
        let defaultY = below <= bottom ? below : above >= minTop ? above : bottom
        let rawOrigin = toolbarCustomOrigin ?? CGPoint(x: defaultX, y: defaultY)
        let clampedX = min(max(margin, rawOrigin.x), max(margin, bounds.maxX - size.width - margin))
        let clampedY = min(max(minTop, rawOrigin.y), max(minTop, bounds.maxY - size.height - margin))
        toolbar.setFrameOrigin(CGPoint(x: clampedX, y: clampedY))
    }

    private func moveToolbar(by delta: CGSize) {
        guard let toolbar else { return }
        let current = toolbarCustomOrigin ?? toolbar.frame.origin
        toolbarCustomOrigin = CGPoint(x: current.x + delta.width, y: current.y + delta.height)
        positionToolbar()
    }

    private func makeModeDock() -> NSVisualEffectView {
        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .withinWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 15
        background.layer?.masksToBounds = true

        let content = NSHostingView(rootView: CaptureModeDock(
            state: modeDockState,
            onAction: { [weak self] action in self?.switchMode(action) },
            onDragDelta: { [weak self] delta in self?.moveModeDock(by: delta) },
            onSizeChanged: { [weak self] size in self?.resizeModeDock(to: size) }
        ))
        let size = content.fittingSize
        background.setFrameSize(size)
        content.frame = CGRect(origin: .zero, size: size)
        content.autoresizingMask = [.width, .height]
        background.addSubview(content)
        return background
    }

    private func resizeModeDock(to size: CGSize) {
        guard let modeDock, size.width > 0, size.height > 0, modeDock.frame.size != size else { return }
        modeDock.setFrameSize(size)
        positionModeDock()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func positionModeDock() {
        guard let modeDock else { return }
        let size = modeDock.frame.size
        let margin: CGFloat = 10
        let minY = max(margin, topSafeInset + 8)
        let defaultOrigin: CGPoint = switch modeDockPosition {
        case .topCenter:
            CGPoint(x: bounds.midX - size.width / 2, y: modeDockTopY)
        case .topLeft:
            CGPoint(x: margin + 8, y: modeDockTopY)
        case .topRight:
            CGPoint(x: bounds.maxX - size.width - margin - 8, y: modeDockTopY)
        case .bottomCenter:
            CGPoint(x: bounds.midX - size.width / 2, y: bounds.maxY - size.height - 28)
        }
        let rawOrigin = modeDockCustomOrigin ?? defaultOrigin
        let clampedX = min(max(margin, rawOrigin.x), max(margin, bounds.maxX - size.width - margin))
        let clampedY = min(max(minY, rawOrigin.y), max(minY, bounds.maxY - size.height - margin))
        modeDock.setFrameOrigin(CGPoint(x: clampedX, y: clampedY))
    }

    private func moveModeDock(by delta: CGSize) {
        guard let modeDock else { return }
        let current = modeDockCustomOrigin ?? modeDock.frame.origin
        modeDockCustomOrigin = CGPoint(x: current.x + delta.width, y: current.y + delta.height)
        positionModeDock()
        if bounds.width > 0 && bounds.height > 0 {
            let origin = modeDock.frame.origin
            onModeDockOriginRatioChanged?(CGPoint(x: origin.x / bounds.width, y: origin.y / bounds.height))
        }
        needsDisplay = true
    }

    private func activatePrimaryDockTab(_ tab: QuickCaptureTab) {
        if modeDockState.visibleTabs.contains(tab) {
            modeDockState.activeTab = tab
            modeDockState.secondaryLabel = nil
        } else {
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = tab.title
        }
    }

    private func syncModeDockState(for mode: CaptureMode) {
        switch mode {
        case .region:
            activatePrimaryDockTab(.region)
        case .scrolling:
            activatePrimaryDockTab(.scrolling)
        case .silentOCR:
            activatePrimaryDockTab(.ocr)
        case .recordRegion, .recordFullScreen:
            activatePrimaryDockTab(.recordMP4)
        case .recordGIF:
            activatePrimaryDockTab(.recordGIF)
        case .recordWindow:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("窗口录屏", "Rec Window")
        case .recordWindowGIF:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("窗口 GIF", "Window GIF")
        case .window:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("窗口截图", "Window")
        case .fullScreen:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("全屏截图", "Full Screen")
        case .colorPicker:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("屏幕取色", "Color Picker")
        case .measure:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("像素测量", "Ruler")
        case .mirrorRegion:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("区域镜像", "Area Mirror")
        case .mirrorWindow:
            modeDockState.activeTab = nil; modeDockState.secondaryLabel = L10n.t("窗口镜像", "Window Mirror")
        }
    }

    private func resetModeFlags() {
        selectsScrollRegion = false
        recordRegionFormat = nil
        recordWindowFormat = nil
        selectsMirrorRegion = false
        selectsMirrorWindow = false
        selectsOCRRegion = false
        selectsSilentOCRRegion = false
    }

    private func switchMode(_ action: QuickCaptureSwitchAction, broadcast: Bool = true) {
        if broadcast {
            onModeSynced?(action)
        }
        if case .cancel = action {
            cancelOperation(nil)
            return
        }
        finishText(commit: false)
        pendingSuggestions.removeAll()
        message = nil
        measureStart = nil
        measureEnd = nil
        hoveredWindow = nil

        // If user already framed a region in editing mode and switches directly to
        // scrolling / record / GIF / OCR / mirror, apply immediately to that exact selection!
        let existingSelection = (stage == .editing && capturedWindowImage == nil) ? selection : nil

        resetModeFlags()
        switch action {
        case .tab(.region):
            activatePrimaryDockTab(.region)
            if existingSelection == nil {
                selection = nil
                stage = .selecting
            }
        case .tab(.scrolling):
            activatePrimaryDockTab(.scrolling)
            if let rect = existingSelection, rect.width >= 48, rect.height >= 64 {
                onScrollRegion?(rect)
                return
            }
            selectsScrollRegion = true
            selection = nil
            stage = .selecting
        case .tab(.recordMP4):
            activatePrimaryDockTab(.recordMP4)
            if let rect = existingSelection, rect.width >= 64, rect.height >= 64 {
                onRecordRegion?(rect, .mp4)
                return
            }
            recordRegionFormat = .mp4
            selection = nil
            stage = .selecting
        case .tab(.recordGIF):
            activatePrimaryDockTab(.recordGIF)
            if let rect = existingSelection, rect.width >= 64, rect.height >= 64 {
                onRecordRegion?(rect, .gif)
                return
            }
            recordRegionFormat = .gif
            selection = nil
            stage = .selecting
        case .tab(.ocr):
            activatePrimaryDockTab(.ocr)
            if let rect = existingSelection {
                var exportDoc = document
                exportDoc.setCropRect(toPixel(rect))
                onOutput?(.recognizeText, exportDoc, .original2x, nil)
                return
            }
            selectsOCRRegion = true
            selection = nil
            stage = .selecting
        case .window:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("窗口截图", "Window")
            selection = nil
            stage = .choosingWindow
            if let pt = mousePosition { updateHoveredWindow(at: pt) }
        case .fullScreen:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("全屏截图", "Full Screen")
            capturedWindowImage = nil
            selection = bounds
            stage = .editing
        case .recordFullScreen:
            onRecordRegion?(bounds, .mp4)
            return
        case .recordWindow:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("窗口录屏", "Rec Window")
            recordWindowFormat = .mp4
            selection = nil
            stage = .choosingWindow
            if let pt = mousePosition { updateHoveredWindow(at: pt) }
        case .recordWindowGIF:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("窗口 GIF", "Window GIF")
            recordWindowFormat = .gif
            selection = nil
            stage = .choosingWindow
            if let pt = mousePosition { updateHoveredWindow(at: pt) }
        case .delayRegion3s:
            onStartDelayRegion3s?()
            return
        case .colorPicker:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("屏幕取色", "Color Picker")
            selection = nil
            stage = .colorPicking
        case .measure:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("像素测量", "Ruler")
            selection = nil
            stage = .measuring
        case .whiteboard:
            onStartWhiteboard?()
            return
        case .mirrorRegion:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("区域镜像", "Area Mirror")
            if let rect = existingSelection, rect.width >= 48, rect.height >= 48 {
                onMirrorRegion?(rect)
                return
            }
            selectsMirrorRegion = true
            selection = nil
            stage = .selecting
        case .mirrorWindow:
            modeDockState.activeTab = nil
            modeDockState.secondaryLabel = L10n.t("窗口镜像", "Window Mirror")
            selectsMirrorWindow = true
            selection = nil
            stage = .choosingWindow
            if let pt = mousePosition { updateHoveredWindow(at: pt) }
        case .openLibrary:
            onOpenLibrary?()
            return
        case .openSettings:
            onOpenSettings?()
            return
        case .cancel:
            break
        }
        refresh()
    }

    private func refresh() {
        if showModeDock, modeDock == nil {
            let view = makeModeDock()
            modeDock = view
            addSubview(view)
        }
        if stage == .editing, toolbar == nil {
            let view = makeToolbar()
            toolbar = view
            addSubview(view, positioned: .below, relativeTo: modeDock)
        }
        toolbar?.isHidden = stage != .editing
        toolbarState.canUndo = document.canUndo
        toolbarState.canRedo = document.canRedo
        modeDockState.isDimmed = drag != nil
        positionToolbar()
        positionModeDock()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func drawBadge(_ string: String, x: CGFloat, y: CGFloat, centered: Bool = false) {
        let clipped = String(string.prefix(96)) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor(srgbRed: 0.94, green: 0.96, blue: 1.0, alpha: 1)
        ]
        let size = clipped.size(withAttributes: attributes)
        let left = max(8, min(centered ? x - size.width / 2 - 10 : x, bounds.maxX - size.width - 24))
        let rect = CGRect(x: left, y: y, width: size.width + 20, height: size.height + 10)
        let pill = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        NSGraphicsContext.current?.cgContext.saveGState()
        NSGraphicsContext.current?.cgContext.setShadow(
            offset: CGSize(width: 0, height: 3), blur: 12,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.42)
        )
        AirTheme.deepHudFill.setFill()
        pill.fill()
        NSGraphicsContext.current?.cgContext.restoreGState()
        NSColor(srgbRed: 0.55, green: 0.76, blue: 1.0, alpha: 0.28).setStroke()
        pill.lineWidth = 1
        pill.stroke()
        clipped.draw(at: CGPoint(x: left + 10, y: y + 5), withAttributes: attributes)
    }
}
