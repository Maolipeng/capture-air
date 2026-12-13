import AppKit
import CaptureAirCore

@MainActor
struct CaptureCanvasRenderer {
    let bounds: CGRect
    let desktopImage: NSImage
    let capturedWindowImage: NSImage?
    let document: ImageDocument
    let geometry: CaptureSelectionGeometry
    let sourceViewRect: CGRect
    let stage: CaptureCanvasStage
    let selection: CGRect?
    let externalGlobalSelection: CGRect?
    let hoveredWindowRect: CGRect?
    let previewLayer: AnnotationLayer?
    let selectedLayerID: UUID?
    let editingTextLayerID: UUID?
    let pendingSuggestions: [RedactionSuggestion]
    let mousePosition: CGPoint?
    let measureStart: CGPoint?
    let measureEnd: CGPoint?
    let colorFormat: ColorCopyFormat
    let message: String?
    let stageHint: String?
    let topBadgeY: CGFloat
    let topSafeInset: CGFloat
    var showGuides: Bool = false
    var drag: CaptureCanvas.Drag?
    var selectionPointer: CGPoint?

    private var scaleX: CGFloat { geometry.scaleX }
    private var scaleY: CGFloat { geometry.scaleY }
    private var usesGlass: Bool { AirGlassRuntime.shared.isLiquidGlassActive }

    private func toPixel(_ point: CGPoint) -> CGPoint { geometry.toPixel(point) }
    private func toPixel(_ rect: CGRect) -> CGRect { geometry.toPixel(rect) }
    private func toView(_ rect: CGRect) -> CGRect { geometry.toView(rect) }

    func draw() {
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

        let outline = stage == .choosingWindow || stage == .loadingWindow ? hoveredWindowRect : (selection ?? externalGlobalSelection)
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

            let frame = outline.insetBy(dx: 0.5, dy: 0.5)
            let handles = stage == .editing ? geometry.handlePoints(of: outline) : []
            let activeHandle: CaptureSelectionGeometry.HandleKind? = if case .resize(let handle, _) = drag {
                handle
            } else {
                nil
            }
            if usesGlass {
                let draggedPoint: CGPoint? = switch drag {
                case .select: mousePosition
                case .resize: handles.first { $0.0 == activeHandle }?.1
                default: nil
                }
                let rimLight = AirSelectionChrome.highlight(near: draggedPoint ?? selectionPointer,
                                                            on: frame, dragging: draggedPoint != nil)
                AirSelectionChrome.drawOutline(frame, in: context, highlight: rimLight)
            } else {
                AirTheme.selectionBlue.setStroke()
                let path = NSBezierPath(rect: frame)
                path.lineWidth = 1.5
                path.stroke()
            }

            if stage == .editing {
                for (handle, pt) in handles {
                    if usesGlass {
                        AirSelectionChrome.drawHandle(at: pt, in: context, active: handle == activeHandle)
                        continue
                    }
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

        if showGuides, stage == .selecting || stage == .choosingWindow, let pt = mousePosition {
            context.saveGState()
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
            context.setLineWidth(1)
            context.setLineDash(phase: 0, lengths: [4, 3])
            context.move(to: CGPoint(x: bounds.minX, y: pt.y + 0.5)); context.addLine(to: CGPoint(x: bounds.maxX, y: pt.y + 0.5))
            context.move(to: CGPoint(x: pt.x + 0.5, y: bounds.minY)); context.addLine(to: CGPoint(x: pt.x + 0.5, y: bounds.maxY))
            context.strokePath()
            context.restoreGState()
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
        } else if let stageHint {
            drawBadge(stageHint, x: bounds.midX, y: topBadgeY, centered: true)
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
            if layer.id == selectedLayerID, !usesGlass {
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

        if usesGlass, let layer = allLayers.first(where: { $0.id == selectedLayerID && $0.id != editingTextLayerID }) {
            let activeHandle: AnnotationLayer.ControlHandle? = if case .resizeLayer(let handle, _) = drag {
                handle
            } else {
                nil
            }
            context.saveGState()
            context.clip(to: clipRect)
            let box = toView(layer.boundingBox.insetBy(dx: -4, dy: -4))
            let draggedPoint = layer.controlHandles.first(where: { $0.handle == activeHandle }).map {
                toView(CGRect(origin: $0.point, size: .zero)).origin
            }
            let rimLight = AirSelectionChrome.highlight(near: draggedPoint ?? selectionPointer,
                                                        on: box, dragging: draggedPoint != nil)
            AirSelectionChrome.drawOutline(box, in: context, dashed: true, highlight: rimLight)
            for item in layer.controlHandles {
                let point = toView(CGRect(origin: item.point, size: .zero)).origin
                AirSelectionChrome.drawHandle(at: point, in: context, active: item.handle == activeHandle)
            }
            context.restoreGState()
        }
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
        AirTheme.deepHudFill.setFill()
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
        NSColor(white: 0.94, alpha: 0.28).setStroke()
        pill.lineWidth = 1
        pill.stroke()
        clipped.draw(at: CGPoint(x: left + 10, y: y + 5), withAttributes: attributes)
    }
}
