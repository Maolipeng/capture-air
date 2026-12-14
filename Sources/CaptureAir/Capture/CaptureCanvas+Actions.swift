import AppKit
import CaptureAirCore

extension CaptureCanvas {
    func completeSelection(_ rect: CGRect) {
        guard let operation = mode.purpose.areaOperation else {
            mode.stage = .editing
            return
        }
        if operation.requiresFreshSelectionAfterSubmit { selection = nil }
        guard operation.accepts(rect) else {
            if let hint = operation.minimumSizeHint { show(hint) }
            return
        }
        deliverArea(rect, for: operation)
    }

    private func deliverArea(_ rect: CGRect, for operation: CaptureAreaOperation) {
        switch operation {
        case .scroll: handlers.onScrollRegion?(rect)
        case .mirror: handlers.onMirrorRegion?(rect)
        case .record(let format): handlers.onRecordRegion?(rect, format)
        case .recognizeText, .silentOCR:
            var exportDoc = document
            exportDoc.setCropRect(toPixel(rect))
            if case .silentOCR = operation {
                handlers.onSilentOCRRegion?(exportDoc)
            } else {
                handlers.onOutput?(.recognizeText, exportDoc, .original2x, nil)
            }
        }
    }


    func handleKeyboardInput(_ input: CaptureKeyboardInput) -> Bool {
        switch input {
        case .escape:
            if !redactionReview.suggestions.isEmpty {
                redactionReview.cancel()
                needsDisplay = true
            } else if mode.stage == .editing, !editingText, selectedLayerID != nil {
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
                refresh()
            } else {
                cancelOperation(nil)
            }
        case .toggleWindowMode:
            guard !editingText, drag == nil, let action = mode.windowToggle else { return false }
            switchMode(action)
        case .delete:
            guard mode.stage == .editing, !editingText else { return false }
            if let id = selectedLayerID {
                document.removeLayer(id: id)
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
            } else {
                restoreDesktopSourceIfNeeded()
                selection = nil
                mode.stage = .selecting
                controls.resetToolbarPosition()
            }
            refresh()
        case .confirm:
            if !redactionReview.suggestions.isEmpty {
                commitPendingSuggestions()
            } else if mode.stage == .colorPicking, let point = mousePosition,
                      let sampled = document.samplePixel(at: toPixel(point)) {
                handlers.onColorPicked?(sampled, colorFormat)
            } else if mode.stage == .editing, !editingText {
                perform(.output(.copy))
            } else {
                return false
            }
        case .toggleColorFormat:
            guard mode.stage == .colorPicking else { return false }
            colorFormat = colorFormat == .hex ? .rgb : .hex
            needsDisplay = true
        case .switchTab(let tab):
            guard !editingText, drag == nil else { return false }
            switchMode(.tab(tab))
        case .nudge(let dx, let dy, let resize):
            return nudge(dx: dx, dy: dy, resize: resize)
        }
        return true
    }

    private func nudge(dx: CGFloat, dy: CGFloat, resize: Bool) -> Bool {
        if mode.stage == .colorPicking || (mode.stage == .measuring && measureStart == nil) {
            let current = mousePosition ?? CGPoint(x: bounds.midX, y: bounds.midY)
            mousePosition = bounds.clampedPoint(CGPoint(x: current.x + dx / scaleX, y: current.y + dy / scaleY))
            needsDisplay = true
            return true
        }
        guard mode.stage == .editing, !editingText else { return false }
        if let id = selectedLayerID, let layer = document.state.layers.first(where: { $0.id == id }) {
            document.updateLayer(layer.translated(dx: dx * scaleX, dy: dy * scaleY))
        } else if let selection {
            if resize {
                let width = max(12, min(sourceViewRect.maxX - selection.minX, selection.width + dx))
                let height = max(12, min(sourceViewRect.maxY - selection.minY, selection.height + dy))
                self.selection = CGRect(origin: selection.origin, size: CGSize(width: width, height: height))
            } else {
                self.selection = selectionGeometry.moved(selection, dx: dx, dy: dy)
            }
        } else {
            return false
        }
        refresh()
        return true
    }


    func handleCommand(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()

        if mode.stage == .measuring, mods == .command, key == "c" {
            if let start = measureStart, let end = measureEnd {
                let p1 = toPixel(start)
                let p2 = toPixel(end)
                let dx = abs(Int((p2.x - p1.x).rounded()))
                let dy = abs(Int((p2.y - p1.y).rounded()))
                let dist = hypot(p2.x - p1.x, p2.y - p1.y)
                handlers.onMeasureCopied?(String(format: L10n.t("ΔX: %d px, ΔY: %d px, 距离: %.1f px", "ΔX: %d px, ΔY: %d px, Dist: %.1f px"), dx, dy, dist))
                return true
            }
            if let pt = mousePosition,
               let spacing = PixelSpacingScanner.measureCrosshair(in: document.sourceImage, at: toPixel(pt)) {
                handlers.onMeasureCopied?(spacing.formattedCopyString)
                return true
            }
        }

        guard mode.stage == .editing, !editingText,
              let action = CaptureKeyboardInput.toolbarAction(for: event) else { return false }
        perform(action)
        return true
    }


    // MARK: - Drag & Tool Logic

    var currentPixelStrokeWidth: CGFloat {
        toolbarState.stroke.points * document.sourceScale
    }

    private var currentPixelFontSize: CGFloat {
        toolbarState.fontSize.points * document.sourceScale
    }

    func updateHoveredWindow(at point: CGPoint) {
        guard mode.stage == .choosingWindow else { return }
        let next = targets.first { $0.rect.contains(point) }
        if next?.window.windowID != hoveredWindow?.window.windowID {
            hoveredWindow = next
            message = nil
            needsDisplay = true
        }
    }

    func updateDrag(to point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard let drag else { return }
        let bounded = sourceViewRect.clampedPoint(point)
        switch drag {
        case .select(let start):
            let aspect = modeDockState.selectionAspect.ratio ?? (modifiers.contains(.shift) ? 1 : nil)
            if spaceMoving, let current = selection {
                // Holding Space while dragging repositions the whole selection.
                let last = lastSelectPoint ?? point
                let moved = selectionGeometry.moved(current, dx: point.x - last.x, dy: point.y - last.y)
                self.drag = .select(CGPoint(x: start.x + moved.minX - current.minX, y: start.y + moved.minY - current.minY))
                selection = moved
                lastSelectPoint = point
                if areaSelection.end() != nil { displaySync.onGlobalSelectionChanged?(nil) }
                break
            }
            lastSelectPoint = point
            if modifiers.contains(.option) {
                // Holding Option grows the selection symmetrically from its starting point.
                let center = sourceViewRect.clampedPoint(start)
                let halfWidth = min(center.x - sourceViewRect.minX, sourceViewRect.maxX - center.x)
                let halfHeight = min(center.y - sourceViewRect.minY, sourceViewRect.maxY - center.y)
                let symmetricBounds = CGRect(x: center.x - halfWidth, y: center.y - halfHeight,
                                             width: halfWidth * 2, height: halfHeight * 2)
                let quadrant = CaptureSelectionGeometry.draggedRect(from: center, to: bounded, in: symmetricBounds, aspect: aspect)
                selection = CGRect(x: center.x - quadrant.width, y: center.y - quadrant.height,
                                   width: quadrant.width * 2, height: quadrant.height * 2)
                if areaSelection.end() != nil { displaySync.onGlobalSelectionChanged?(nil) }
                break
            }
            let result = areaSelection.update(
                from: start, to: point, within: sourceViewRect, aspect: aspect,
                snap: modeDockState.selectionSnapping,
                allowsCrossScreen: mode.purpose.allowsCrossDisplay
            )
            selection = result.local
            if let global = result.global { displaySync.onGlobalSelectionChanged?(global) }
        case .move(let start, let rect):
            selection = selectionGeometry.moved(rect, dx: point.x - start.x, dy: point.y - start.y)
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
            selection = selectionGeometry.resized(orig, handle: handle, to: bounded, aspect: modeDockState.selectionAspect.ratio)
        case .measure(let start, _):
            measureStart = start
            measureEnd = bounded
            self.drag = .measure(start: start, end: bounded)
        case .mark(let startPixel, var points):
            guard let selection else { return }
            let clampedView = selection.clampedPoint(point)
            let endPixel = toPixel(clampedView)
            if toolbarState.tool == .brush || toolbarState.tool == .highlighter,
               let last = points.last, hypot(endPixel.x - last.x, endPixel.y - last.y) >= 2 {
                points.append(endPixel)
                self.drag = .mark(startPixel: startPixel, points: points)
            }
            let shape = AnnotationDrag.shape(
                for: toolbarState.tool, startPixel: startPixel, endPixel: endPixel,
                points: points, shiftHeld: NSEvent.modifierFlags.contains(.shift), sourceScale: document.sourceScale
            )
            previewLayer = shape.map {
                AnnotationLayer(shape: $0, color: toolbarState.color, strokeWidth: currentPixelStrokeWidth)
            }
        }
        refresh()
    }

    func resizeDrag(at point: CGPoint, selection: CGRect) -> Drag? {
        if let hit = selectionGeometry.handlePoints(of: selection).first(where: { hypot(point.x - $0.1.x, point.y - $0.1.y) <= 8 }) {
            return .resize(handle: hit.0, original: selection)
        }
        // Whole edges are draggable, not only the eight dots.
        let band: CGFloat = 5
        let insideX = point.x > selection.minX && point.x < selection.maxX
        let insideY = point.y > selection.minY && point.y < selection.maxY
        if insideX, abs(point.y - selection.minY) <= band { return .resize(handle: .top, original: selection) }
        if insideX, abs(point.y - selection.maxY) <= band { return .resize(handle: .bottom, original: selection) }
        if insideY, abs(point.x - selection.minX) <= band { return .resize(handle: .left, original: selection) }
        if insideY, abs(point.x - selection.maxX) <= band { return .resize(handle: .right, original: selection) }
        return nil
    }

    func beginEditingExistingTextLayer(_ text: AnnotationTextEditor.ExistingText) {
        selectedLayerID = text.id
        toolbarState.hasSelectedLayer = true
        toolbarState.color = text.color
        let viewPoint = CGPoint(
            x: sourceViewRect.minX + text.origin.x / scaleX, y: sourceViewRect.minY + text.origin.y / scaleY
        )
        beginText(at: viewPoint, existing: text)
    }

    func beginText(at point: CGPoint, existing: AnnotationTextEditor.ExistingText? = nil) {
        let viewPoint = existing == nil ? CGPoint(
            x: min(max(8, point.x), bounds.maxX - 128),
            y: min(max(8, point.y), bounds.maxY - 36)
        ) : point
        let isCallout = existing?.isCallout ?? (toolbarState.tool == .callout)
        let displayFontSize = max(12, (existing?.fontSize ?? currentPixelFontSize) / scaleY)
        let fieldHeight = max(28, ceil(displayFontSize * 1.45))
        let fieldWidth = min(300, max(140, bounds.width - viewPoint.x - 12))
        let clampedOrigin = CGPoint(
            x: min(max(8, viewPoint.x), bounds.maxX - fieldWidth - 8),
            y: min(max(8, viewPoint.y), bounds.maxY - fieldHeight - 8)
        )
        let placeholder = isCallout
            ? L10n.t("输入批注标签，回车确认", "Enter callout, press Return")
            : L10n.t("输入文字，回车确认", "Enter text, press Return")
        textEditor.begin(
            in: self, frame: CGRect(origin: clampedOrigin, size: CGSize(width: fieldWidth, height: fieldHeight)),
            fontSize: displayFontSize, pixelOrigin: existing?.origin ?? toPixel(clampedOrigin),
            isCallout: isCallout, color: toolbarState.color, existing: existing,
            placeholder: placeholder, compact: true
        ) { controls.placeTextField($0) }
    }

    @discardableResult
    func finishText(commit: Bool) -> Bool {
        guard let draft = textEditor.end(in: self) else { return false }
        if commit {
            let fontSize = currentPixelFontSize
            let strokeWidth = currentPixelStrokeWidth
            if draft.apply(to: &document, fontSize: fontSize, color: toolbarState.color, strokeWidth: strokeWidth) == .removedSelection {
                selectedLayerID = nil
                toolbarState.hasSelectedLayer = false
            }
        }
        refresh()
        return true
    }

    private func runSmartRedaction() {
        guard let selection else { return }
        redactionReview.start(
            document: document, cropPixels: toPixel(selection),
            show: { [weak self] in self?.show($0) },
            revealSuggestions: { [weak self] in
                self?.message = nil
                self?.needsDisplay = true
            }
        )
    }

    private func commitPendingSuggestions() {
        let count = redactionReview.apply(to: &document)
        if count > 0 {
            show(L10n.t("已遮盖 \(count) 处敏感信息。", "Redacted \(count) sensitive item(s)."))
        }
        refresh()
    }

    func perform(_ action: ToolbarAction) {
        guard mode.stage == .editing else { return }
        if case .cancel = action {
            cancelOperation(nil)
            return
        }
        if !redactionReview.suggestions.isEmpty {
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
                toolbarState.color = handlers.resolveToolColor?(tool) ?? tool.defaultColor
            }
        case .color(let color):
            toolbarState.color = color
            if toolbarState.tool.supportsColor {
                handlers.onToolColorChanged?(toolbarState.tool, color)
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
            handlers.onOutput?(output, exportDoc, toolbarState.exportScale, regionForMemory)
            // A completed capture has already dismissed the canvas and its cursor regions.
            guard window?.isVisible == true else { return }
        case .cancel:
            break
        }
        refresh()
    }

    func switchMode(_ action: QuickCaptureSwitchAction, originatesHere: Bool = true) {
        let change = CaptureCanvasModeChange(action)
        if !originatesHere && !change.appliesToOtherDisplays { return }
        if originatesHere && change.appliesToOtherDisplays { displaySync.onModeSynced?(action) }

        switch change {
        case .aspect(let aspect):
            modeDockState.selectionAspect = aspect
            return
        case .snapping(let enabled):
            modeDockState.selectionSnapping = enabled
            return
        case .cancel:
            cancelOperation(nil)
            return
        default:
            break
        }

        finishText(commit: false)
        redactionReview.cancel()
        message = nil
        measureStart = nil
        measureEnd = nil
        hoveredWindow = nil

        let existingSelection = mode.stage == .editing && capturedWindowImage == nil ? selection : nil
        switch change {
        case .area(let purpose, let highlight):
            showDockHighlight(highlight)
            restoreDesktopSourceIfNeeded()
            if originatesHere, let operation = purpose.areaOperation, let rect = existingSelection,
               operation.accepts(rect) {
                deliverArea(rect, for: operation)
                return
            }
            mode.purpose = purpose
            if purpose != .capture || existingSelection == nil {
                selection = nil
                mode.stage = .selecting
            }
        case .workspace(let next):
            restoreDesktopSourceIfNeeded()
            mode = CaptureCanvasMode(next)
            selection = mode.initialSelection(for: nil, in: bounds)
            modeDockState.showMode(for: next)
            if let mousePosition { updateHoveredWindow(at: mousePosition) }
        case .command(let command):
            deliverModeCommand(command)
            return
        case .aspect, .snapping, .cancel:
            break
        }
        refresh()
    }

    private func showDockHighlight(_ highlight: CaptureCanvasModeChange.DockHighlight) {
        switch highlight {
        case .tab(let tab): modeDockState.activatePrimaryTab(tab)
        case .mode(let mode): modeDockState.showMode(for: mode)
        }
    }

    private func deliverModeCommand(_ command: CaptureCanvasModeChange.Command) {
        switch command {
        case .recordFullScreen: handlers.onRecordRegion?(bounds, .mp4)
        case .delayRegion3s: handlers.onStartDelayRegion3s?()
        case .whiteboard: handlers.onStartWhiteboard?()
        case .openLibrary: handlers.onOpenLibrary?()
        case .openSettings: handlers.onOpenSettings?()
        }
    }

    func restoreDesktopSourceIfNeeded() {
        guard capturedWindowImage != nil else { return }
        capturedWindowImage = nil
        sourceViewRect = bounds
        document = desktopDocument
        selectedLayerID = nil
        toolbarState.hasSelectedLayer = false
        toolbarState.selectedRedactionStyle = nil
        previewLayer = nil
    }

    func refresh() {
        controls.update(
            isEditing: mode.stage == .editing, selection: selection,
            canUndo: document.canUndo, canRedo: document.canRedo, dragging: drag != nil
        )
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }
}
