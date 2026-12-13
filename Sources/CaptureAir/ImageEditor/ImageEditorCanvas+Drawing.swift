import AppKit
import CaptureAirCore

extension EditorDocumentView {
    private func drawTransparencyCheckerboard(in rect: CGRect, context: CGContext) {
        let tile: CGFloat = 10
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let c1 = isDark ? NSColor(white: 0.16, alpha: 1).cgColor : NSColor(white: 0.96, alpha: 1).cgColor
        let c2 = isDark ? NSColor(white: 0.21, alpha: 1).cgColor : NSColor(white: 0.88, alpha: 1).cgColor
        context.saveGState()
        context.clip(to: rect)
        context.setFillColor(c1)
        context.fill(rect)
        context.setFillColor(c2)
        var y = rect.minY
        var row = 0
        while y < rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0 : tile)
            while x < rect.maxX {
                context.fill(CGRect(x: x, y: y, width: tile, height: tile))
                x += tile * 2
            }
            y += tile
            row += 1
        }
        context.restoreGState()
    }

    func drawContent(in dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let drawRect = imageViewRect
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let needsChecker = !model.isCropping && model.document.state.beautify.enabled
            && !model.showOriginalPreview
            && model.document.state.beautify.background == .transparent

        // Subtle studio artboard shadow so white screenshots stand out cleanly from the canvas.
        context.saveGState()
        let shadowColor = NSColor.black.withAlphaComponent(isDark ? 0.50 : 0.16).cgColor
        if !drawRect.insetBy(dx: 20, dy: 20).contains(dirtyRect) {
            context.setShadow(offset: CGSize(width: 0, height: -6), blur: 20, color: shadowColor)
        }
        context.setFillColor(needsChecker ? NSColor.clear.cgColor : (isDark ? NSColor(white: 0.14, alpha: 1).cgColor : NSColor.white.cgColor))
        context.fill(drawRect)
        context.restoreGState()

        if needsChecker {
            drawTransparencyCheckerboard(in: drawRect, context: context)
        }

        let img = activeImage
        context.saveGState()
        context.translateBy(x: 0, y: drawRect.minY + drawRect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = scaleToView >= 1.5 ? .none : .high
        context.draw(img, in: drawRect)
        context.restoreGState()

        // Crisp 1px framing hairline around the screenshot.
        let frameBorder = NSBezierPath(rect: drawRect.insetBy(dx: 0.5, dy: 0.5))
        (isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.10)).setStroke()
        frameBorder.lineWidth = 1
        frameBorder.stroke()

        if let draft = model.cropDraft {
            drawCrop(draft, in: drawRect, context: context)
            return
        }
        if model.showOriginalPreview { return }

        // Draw live drag preview overlay & selection outline.
        if committedEffect != nil || livePreviewLayer != nil {
            context.saveGState()
            let crop = model.document.state.cropRect
            let pad = beautifyPaddingPixels
            let contentClip = CGRect(
                x: drawRect.minX + pad * scaleToView,
                y: drawRect.minY + pad * scaleToView,
                width: crop.width * scaleToView,
                height: crop.height * scaleToView
            )
            context.clip(to: contentClip)
            context.translateBy(
                x: drawRect.minX + (pad - crop.minX) * scaleToView,
                y: drawRect.minY + (pad - crop.minY) * scaleToView
            )
            context.scaleBy(x: scaleToView, y: scaleToView)
            let previewScale = scaleToView * (window?.backingScaleFactor ?? 1)
            if let effect = committedEffect {
                ImageDocument.draw(layer: effect, stepIndex: 0, in: context,
                                   sourceImage: model.document.sourceImage, previewScale: previewScale)
            }
            if let previewLayer = livePreviewLayer {
                ImageDocument.draw(layer: previewLayer, stepIndex: model.document.state.layers.count + 1,
                                   in: context, sourceImage: model.document.sourceImage, previewScale: previewScale)
            }
            for upper in dragForeground {
                ImageDocument.draw(layer: groupPreview[upper.id] ?? upper, stepIndex: 0, in: context,
                                   sourceImage: model.document.sourceImage, previewScale: previewScale)
            }
            context.restoreGState()
        }

        if model.selectedLayerIDs.count > 1 {
            for layer in model.selectedLayers {
                let rect = toViewRect((groupPreview[layer.id] ?? layer).boundingBox)
                if AirGlassRuntime.shared.isLiquidGlassActive {
                    AirSelectionChrome.drawOutline(rect, in: context, dashed: true)
                } else {
                    NSColor.systemBlue.setStroke()
                    NSBezierPath(rect: rect).stroke()
                }
            }
        } else if let selID = model.selectedLayerID,
           let layer = layerBeingDragged ?? model.document.state.layers.first(where: { $0.id == selID }) {
            let box = toViewRect(layer.boundingBox)
            let usesGlass = AirGlassRuntime.shared.isLiquidGlassActive
            if usesGlass {
                let draggedPoint = layer.controlHandles.first(where: { $0.handle == resizingLayerHandle }).map {
                    toViewRect(CGRect(origin: $0.point, size: .zero)).origin
                }
                let rimLight = AirSelectionChrome.highlight(near: draggedPoint ?? selectionPointer,
                                                            on: box, dragging: draggedPoint != nil)
                AirSelectionChrome.drawOutline(box, in: context, dashed: true, highlight: rimLight)
            } else {
                NSColor.systemBlue.setStroke()
                let path = NSBezierPath(rect: box)
                path.lineWidth = 1.5
                path.setLineDash([4, 3], count: 2, phase: 0)
                path.stroke()
            }

            let handleR: CGFloat = 5.0
            for item in layer.controlHandles {
                let viewPt = toViewRect(CGRect(origin: item.point, size: .zero)).origin
                if usesGlass {
                    AirSelectionChrome.drawHandle(at: viewPt, in: context, active: item.handle == resizingLayerHandle)
                    continue
                }
                let hRect = CGRect(x: viewPt.x - handleR, y: viewPt.y - handleR, width: handleR * 2, height: handleR * 2)
                let circle = NSBezierPath(ovalIn: hRect)
                NSColor.white.setFill()
                circle.fill()
                NSColor.systemBlue.setStroke()
                circle.lineWidth = 1.8
                circle.stroke()
            }
        }

        for suggestion in model.pendingSuggestions {
            let box = toViewRect(suggestion.rect)
            (suggestion.selected ? NSColor.systemOrange : NSColor.systemGray).withAlphaComponent(0.28).setFill()
            box.fill()
            (suggestion.selected ? NSColor.systemOrange : NSColor.systemGray).setStroke()
            NSBezierPath(rect: box).stroke()
        }
    }

    func cropViewRect(_ draft: CGRect, in image: CGRect) -> CGRect {
        CGRect(x: image.minX + draft.minX * image.width, y: image.minY + draft.minY * image.height,
               width: draft.width * image.width, height: draft.height * image.height)
    }

    private func drawCrop(_ draft: CGRect, in image: CGRect, context: CGContext) {
        guard !draft.isEmpty else { return }
        let frame = cropViewRect(draft, in: image)
        context.saveGState()
        defer { context.restoreGState() }
        if model.isRemovingBand {
            context.setFillColor(NSColor.systemRed.withAlphaComponent(0.25).cgColor)
            context.fill(frame)
            context.setStrokeColor(NSColor.systemRed.cgColor)
            context.setLineWidth(2)
            context.stroke(frame)
            return
        }
        context.addRect(image)
        context.addRect(frame)
        context.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
        context.fillPath(using: .evenOdd)
        let usesGlass = AirGlassRuntime.shared.isLiquidGlassActive
        if usesGlass {
            let draggedPoint = cropDrag.map { drag in
                let x: CGFloat = switch drag.horizontal {
                case .minX: frame.minX
                case .maxX: frame.maxX
                default: selectionPointer?.x ?? frame.midX
                }
                let y: CGFloat = switch drag.vertical {
                case .minY: frame.minY
                case .maxY: frame.maxY
                default: selectionPointer?.y ?? frame.midY
                }
                return CGPoint(x: x, y: y)
            }
            let rimLight = AirSelectionChrome.highlight(near: draggedPoint ?? selectionPointer,
                                                        on: frame, dragging: draggedPoint != nil)
            AirSelectionChrome.drawOutline(frame, in: context, highlight: rimLight)
        } else {
            context.setStrokeColor(NSColor.systemBlue.cgColor)
            context.setLineWidth(2)
            context.stroke(frame)
            context.setFillColor(NSColor.white.cgColor)
        }
        let xPositions: [(NSRectEdge?, CGFloat)] = [(.minX, frame.minX), (nil, frame.midX), (.maxX, frame.maxX)]
        let yPositions: [(NSRectEdge?, CGFloat)] = [(.minY, frame.minY), (nil, frame.midY), (.maxY, frame.maxY)]
        for (horizontal, x) in xPositions {
            for (vertical, y) in yPositions where horizontal != nil || vertical != nil {
                if usesGlass {
                    let active = cropDrag.map { $0.horizontal == horizontal && $0.vertical == vertical } ?? false
                    AirSelectionChrome.drawHandle(at: CGPoint(x: x, y: y), in: context, active: active)
                } else {
                    let handle = CGRect(x: x - 4, y: y - 4, width: 8, height: 8)
                    context.fill(handle)
                    context.stroke(handle)
                }
            }
        }
    }

    func beginCropDrag(at point: CGPoint, draft: CGRect) {
        let image = imageViewRect
        let frame = cropViewRect(draft, in: image)
        let tolerance: CGFloat = 10
        let nearFrame = !draft.isEmpty && frame.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        let vertical: NSRectEdge? = nearFrame && min(abs(point.y - frame.minY), abs(point.y - frame.maxY)) <= tolerance
            ? (point.y <= frame.midY ? .minY : .maxY) : nil
        if model.isRemovingBand {
            if let vertical {
                cropDrag = (nil, vertical, point, draft)
            } else if image.contains(point) {
                bandStart = (point.y - image.minY) / max(1, image.height)
                updateCropDrag(at: point)
            }
            return
        }
        guard nearFrame else { return }
        let horizontal: NSRectEdge? = min(abs(point.x - frame.minX), abs(point.x - frame.maxX)) <= tolerance
            ? (point.x <= frame.midX ? .minX : .maxX) : nil
        guard horizontal != nil || vertical != nil else { return }
        cropDrag = (horizontal, vertical, point, draft)
    }

    func updateCropDrag(at point: CGPoint) {
        let image = imageViewRect
        if let bandStart {
            let end = min(1, max(0, (point.y - image.minY) / max(1, image.height)))
            model.cropDraft = CGRect(x: 0, y: min(bandStart, end), width: 1, height: abs(end - bandStart))
            needsDisplay = true
            return
        }
        guard let drag = cropDrag else { return }
        let minWidth = min(1, 4 / CGFloat(activeImage.width))
        let minHeight = min(1, 4 / CGFloat(activeImage.height))
        let dx = (point.x - drag.origin.x) / max(1, image.width)
        let dy = (point.y - drag.origin.y) / max(1, image.height)
        var (left, right, top, bottom) = (drag.rect.minX, drag.rect.maxX, drag.rect.minY, drag.rect.maxY)
        if drag.horizontal == .minX { left = max(0, min(right - minWidth, left + dx)) }
        if drag.horizontal == .maxX { right = min(1, max(left + minWidth, right + dx)) }
        if drag.vertical == .minY { top = max(0, min(bottom - minHeight, top + dy)) }
        if drag.vertical == .maxY { bottom = min(1, max(top + minHeight, bottom + dy)) }
        model.cropDraft = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        needsDisplay = true
    }

}
