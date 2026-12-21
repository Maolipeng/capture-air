import CaptureAirCore
import CoreGraphics
import XCTest

final class ImagingTests: XCTestCase {
    @MainActor
    func testLiveRedactionsCoverSelectionWhenEffectPixelsAreUnavailable() throws {
        let rect = CGRect(x: 14, y: 12, width: 20, height: 20)
        for shape: AnnotationLayer.Shape in [.blur(rect: rect, radius: 12), .mosaic(rect: rect, blockSize: 12)] {
            let image = makeTestImage(width: 56, height: 48, color: (1, 1, 1)) { context in
                ImageDocument.draw(layer: AnnotationLayer(shape: shape, color: .white), stepIndex: 0,
                                   in: context, sourceImage: nil, previewScale: 0.5)
            }
            XCTAssertLessThan(try sampleRGB(in: image, x: 24, y: 24).r, 10)
            XCTAssertGreaterThan(try sampleRGB(in: image, x: 3, y: 3).r, 240)
        }
    }

    func testContinuousInspectorAndLayerEditsUndoOnceAndCancelKeepsRedo() {
        var document = ImageDocument(sourceImage: makeTestImage(width: 160, height: 120))
        let oldRadius = document.state.beautify.cornerRadius
        for radius in 0...100 { document.mutateContinuously { $0.beautify.cornerRadius = CGFloat(radius) } }
        document.finishContinuousEdit()
        XCTAssertTrue(document.undo())
        XCTAssertEqual(document.state.beautify.cornerRadius, oldRadius)
        XCTAssertFalse(document.canUndo)
        document.mutateContinuously { $0.beautify.cornerRadius = 4 }
        document.cancelContinuousEdit()
        XCTAssertTrue(document.redo())
        XCTAssertEqual(document.state.beautify.cornerRadius, 100)

        let layer = AnnotationLayer(shape: .stepNumber(CGPoint(x: 18, y: 14)), color: .red, strokeWidth: 2)
        document.appendLayer(layer)
        for delta in 1...20 { document.updateLayer(layer.translated(dx: CGFloat(delta), dy: 0), continuously: true) }
        XCTAssertTrue(document.undo()) // Also commits a drag that is still in progress.
        XCTAssertEqual(document.state.layers, [layer])
        XCTAssertTrue(document.redo())
        XCTAssertEqual(document.state.layers, [layer.translated(dx: 20, dy: 0)])
    }

    func testMixedDisplayStitchAboveAndBelowWithNegativeCoordinatesAndReorderedDisplays() throws {
        let bottom = MultiDisplayCompositor.DisplaySlice(
            screenFrame: CGRect(x: -30, y: -80, width: 100, height: 80), scaleFactor: 1,
            image: makeTestImage(width: 100, height: 80, color: (0.9, 0, 0))
        )
        let top = MultiDisplayCompositor.DisplaySlice(
            screenFrame: CGRect(x: 0, y: 0, width: 100, height: 80), scaleFactor: 2,
            image: makeTestImage(width: 200, height: 160, color: (0, 0, 0.9))
        )
        for displays in [[bottom, top], [top, bottom]] {
            let result = try MultiDisplayCompositor.compose(displays: displays,
                globalSelection: CGRect(x: 20, y: -20, width: 40, height: 40))
            XCTAssertEqual(result.displayCount, 2)
            XCTAssertEqual(result.image.width, 80)
            XCTAssertEqual(result.image.height, 80)
            XCTAssertGreaterThan(try sampleRGB(in: result.image, x: 40, y: 10).b, 200)
            XCTAssertGreaterThan(try sampleRGB(in: result.image, x: 40, y: 65).r, 200)
        }
    }
    func testScrollAlignmentForwardExactShift() {
        let doc = makeSyntheticScrollDocument(totalRows: 900)
        let prev = makeSignature(from: doc, viewportStart: 0, viewportHeight: 400)
        let curr = makeSignature(from: doc, viewportStart: 127, viewportHeight: 400)

        let result = ScrollAlignment.match(prev, curr)
        guard case .forward(let join) = result else {
            return XCTFail("Expected .forward match, got \(result)")
        }
        XCTAssertEqual(join.shift, 127)
        XCTAssertTrue(join.seamRange.contains(join.seam))
    }


    func testScrollAlignmentWithLargeStickyHeaderAndFooter() {
        let doc = makeSyntheticScrollDocument(totalRows: 1200)
        // 110px sticky top navbar (~27.5% of 400px viewport) + 56px sticky bottom footer (~14%).
        let stickyTop: [[UInt8]] = (0..<110).map { (r: Int) -> [UInt8] in
            (0..<48).map { (c: Int) -> UInt8 in
                let val = ((r * 5 + c * 11) % 160) + 40
                return UInt8(val)
            }
        }
        let stickyBottom: [[UInt8]] = (0..<56).map { (r: Int) -> [UInt8] in
            (0..<48).map { (c: Int) -> UInt8 in
                let val = ((r * 9 + c * 7) % 140) + 50
                return UInt8(val)
            }
        }

        let prev = makeSignature(from: doc, viewportStart: 0, viewportHeight: 400,
                                 stickyTop: stickyTop, stickyBottom: stickyBottom)
        let curr = makeSignature(from: doc, viewportStart: 94, viewportHeight: 400,
                                 stickyTop: stickyTop, stickyBottom: stickyBottom)

        let margins = ScrollAlignment.detectStickyMargins(prev, curr)
        XCTAssertEqual(margins.top, 110)
        XCTAssertEqual(margins.bottom, 56)

        let result = ScrollAlignment.match(prev, curr)
        guard case .forward(let join) = result else {
            return XCTFail("Expected .forward with sticky chrome, got \(result)")
        }
        XCTAssertEqual(join.shift, 94)
        XCTAssertGreaterThanOrEqual(join.seam, 110)
    }


    func testScrollAlignmentReverseDetection() {
        let doc = makeSyntheticScrollDocument(totalRows: 800)
        let prev = makeSignature(from: doc, viewportStart: 150, viewportHeight: 400)
        let curr = makeSignature(from: doc, viewportStart: 60, viewportHeight: 400)
        XCTAssertEqual(ScrollAlignment.match(prev, curr), .reverse)
    }


    func testScrollSignatureToleratesTinyLocalizedAnimation() {
        let doc = makeSyntheticScrollDocument(totalRows: 400)
        let base = makeSignature(from: doc, viewportStart: 0, viewportHeight: 400)
        var mutatedSamples = base.samples
        // Simulate a small 6-row × 2-column animated spinner/cursor (<1% pixels, <2% rows).
        for y in 20..<26 {
            for x in 10..<12 {
                mutatedSamples[y * base.columns + x] = 255 &- mutatedSamples[y * base.columns + x]
            }
        }
        let animated = ScrollSignature(rows: base.rows, columns: base.columns, samples: mutatedSamples, texture: base.texture)
        XCTAssertTrue(base.resembles(animated))
    }


    func testScrollAutoStepControllerAdaptsToAppScrollSpeed() {
        var controller = ScrollAutoStepController(viewportPoints: 800)
        let initial = controller.currentStep
        XCTAssertEqual(initial, 256)

        // Slow app (only moved 12% of viewport height) should scale step up.
        controller.recordAdvance(actualShiftPixels: 192, viewportPixels: 1600)
        let afterSlow = controller.currentStep
        XCTAssertGreaterThan(afterSlow, initial)

        // Sweet spot (~42% of viewport height) should keep step stable.
        controller.recordAdvance(actualShiftPixels: 672, viewportPixels: 1600)
        XCTAssertEqual(controller.currentStep, afterSlow)

        // Overly fast app (moved 70% of viewport height) should scale step down.
        controller.recordAdvance(actualShiftPixels: 1120, viewportPixels: 1600)
        XCTAssertLessThan(controller.currentStep, afterSlow)
        XCTAssertGreaterThanOrEqual(controller.stepPixels, controller.minStepPixels)
        XCTAssertLessThanOrEqual(controller.stepPixels, controller.maxStepPixels)
    }


    func testScrollAlignmentFastScrollBridgingAcrossFullViewport() {
        let doc = makeSyntheticScrollDocument(totalRows: 1400)
        let frame0 = makeSignature(from: doc, viewportStart: 0, viewportHeight: 400)
        let bridge = makeSignature(from: doc, viewportStart: 120, viewportHeight: 400)
        let fastEnd = makeSignature(from: doc, viewportStart: 350, viewportHeight: 400)

        // Direct jump of 350px on a 400px viewport exceeds maxShift (76%) -> uncertain.
        XCTAssertEqual(ScrollAlignment.match(frame0, fastEnd), .uncertain)

        // Bridging through intermediate frame (120px) recovers the exact 350px total shift.
        guard case .forward(let join1) = ScrollAlignment.match(frame0, bridge),
              case .forward(let join2) = ScrollAlignment.match(bridge, fastEnd) else {
            return XCTFail("Expected bridged fast scroll to align cleanly")
        }
        XCTAssertEqual(join1.shift + join2.shift, 350)
    }


    func testScrollAlignmentIgnoresFixedSidebarAndHoverHighlight() {
        let doc = makeSyntheticScrollDocument(totalRows: 1000, columns: 64)
        var prev = makeSignature(from: doc, viewportStart: 0, viewportHeight: 400)
        var curr = makeSignature(from: doc, viewportStart: 142, viewportHeight: 400)

        // Overwrite left 18 columns (~28% width) with a textured stationary sidebar (like Feishu/VS Code).
        var prevSamples = prev.samples
        var currSamples = curr.samples
        for y in 0..<400 {
            for x in 0..<18 {
                let sidebarLuma = UInt8(((y * 7 + x * 19) % 180) + 30)
                prevSamples[y * 64 + x] = sidebarLuma
                currSamples[y * 64 + x] = sidebarLuma
            }
            // Add a localized hover highlight on a 24px band in the current frame.
            if (180..<204).contains(y) {
                for x in 24..<36 {
                    currSamples[y * 64 + x] = 245
                }
            }
        }
        prev = ScrollSignature(rows: 400, columns: 64, samples: prevSamples, texture: prev.texture)
        curr = ScrollSignature(rows: 400, columns: 64, samples: currSamples, texture: curr.texture)

        guard case .forward(let join) = ScrollAlignment.match(prev, curr) else {
            return XCTFail("Expected .forward match with fixed sidebar and hover highlight")
        }
        XCTAssertEqual(join.shift, 142)
    }


    func testScrollAlignmentHandlesSparseDocumentAndWideJump() {
        // Sparse document: mostly white background with occasional distinct text lines.
        let columns = 64
        var doc = Array(repeating: Array(repeating: UInt8(250), count: columns), count: 1200)
        for lineIndex in 0..<24 {
            let baseY = 20 + lineIndex * 48
            for dy in 0..<5 {
                let y = baseY + dy
                for x in 4..<52 {
                    let hash = (lineIndex * 73 + x * 29 + dy * 17) % 100
                    if hash < 35 {
                        doc[y][x] = UInt8(30 + (hash * 3))
                    }
                }
            }
        }

        // 324px jump on a 400px viewport (81% of viewport, > old 76% cap).
        let prev = makeSignature(from: doc, viewportStart: 0, viewportHeight: 400)
        let curr = makeSignature(from: doc, viewportStart: 324, viewportHeight: 400)

        guard case .forward(let join) = ScrollAlignment.match(prev, curr) else {
            return XCTFail("Expected .forward match on sparse document with 81% viewport jump")
        }
        XCTAssertEqual(join.shift, 324)
    }


    func testScrollAlignmentRejectsUnrelatedTopAndBottomSparsePages() {
        let columns = 64
        var topDoc = Array(repeating: Array(repeating: UInt8(250), count: columns), count: 400)
        var bottomDoc = Array(repeating: Array(repeating: UInt8(250), count: columns), count: 400)

        // Short unrelated text lines (~12% row width) on white background at top vs bottom.
        for i in 0..<8 {
            let yTop = 24 + i * 44
            for dy in 0..<4 {
                for x in 6..<14 {
                    topDoc[yTop + dy][x] = UInt8(25 + ((i * 37 + x * 13) % 40))
                }
            }
            let yBot = 30 + i * 44
            for dy in 0..<4 {
                for x in 18..<26 {
                    bottomDoc[yBot + dy][x] = UInt8(25 + ((i * 53 + x * 19) % 40))
                }
            }
        }

        let topSig = makeSignature(from: topDoc, viewportStart: 0, viewportHeight: 400)
        let bottomSig = makeSignature(from: bottomDoc, viewportStart: 0, viewportHeight: 400)
        XCTAssertEqual(ScrollAlignment.match(topSig, bottomSig), .uncertain)
    }


    @MainActor
    func testImageDocumentUndoRedoAndColorSpacePreservation() throws {
        let p3Image = makeTestImage(width: 200, height: 100, colorSpaceName: CGColorSpace.displayP3)
        var doc = ImageDocument(sourceImage: p3Image, sourceScale: 2.0, sourceAppName: "Safari")
        XCTAssertFalse(doc.canUndo)

        doc.appendLayer(AnnotationLayer(shape: .rectangle(CGRect(x: 10, y: 10, width: 60, height: 40)), color: .red))
        doc.appendLayer(AnnotationLayer(shape: .loupe(center: CGPoint(x: 100, y: 50), radius: 36, magnification: 2.0), color: .blue))
        XCTAssertTrue(doc.canUndo)
        XCTAssertEqual(doc.state.layers.count, 2)

        let renderedP3 = try doc.renderComposite(scale: .original2x)
        XCTAssertEqual(renderedP3.colorSpace?.name, CGColorSpace.displayP3)
        XCTAssertEqual(renderedP3.width, 200)
        XCTAssertEqual(renderedP3.height, 100)

        // 1x Retina downsampling should halve dimensions on a 2x source.
        let rendered1x = try doc.renderComposite(scale: .standard1x)
        XCTAssertEqual(rendered1x.width, 100)
        XCTAssertEqual(rendered1x.height, 50)

        XCTAssertTrue(doc.undo())
        XCTAssertEqual(doc.state.layers.count, 1)
        XCTAssertTrue(doc.canRedo)

        XCTAssertTrue(doc.redo())
        XCTAssertEqual(doc.state.layers.count, 2)
    }


    func testCaptureSelectionGeometryClipsAndMapsViewPointsToSourcePixels() {
        let view = CGRect(x: 40, y: 30, width: 200, height: 100)
        let geometry = CaptureSelectionGeometry(sourceViewRect: view, imageBounds: CGRect(x: 0, y: 0, width: 400, height: 300))
        XCTAssertEqual(geometry.toPixel(CGPoint(x: 55, y: 45)), CGPoint(x: 30, y: 45))
        XCTAssertEqual(geometry.toPixel(CGRect(x: 20, y: 25, width: 45, height: 15)), CGRect(x: 0, y: 0, width: 50, height: 30))
        XCTAssertEqual(geometry.toView(CGRect(x: 0, y: 0, width: 50, height: 30)), CGRect(x: 40, y: 30, width: 25, height: 10))

        let selection = CGRect(x: 60, y: 50, width: 80, height: 40)
        XCTAssertEqual(geometry.moved(selection, dx: -100, dy: 200), CGRect(x: 40, y: 90, width: 80, height: 40))
        XCTAssertEqual(geometry.resized(selection, handle: .topLeft, to: CGPoint(x: 160, y: 90)), CGRect(x: 132, y: 82, width: 8, height: 8))
    }


    func testCaptureSelectionAspectAndWindowSnappingRespectBounds() {
        let screen = CGRect(x: -200, y: -50, width: 400, height: 260)
        let aspect = CGFloat(16) / 9
        let wide = CaptureSelectionGeometry.draggedRect(from: CGPoint(x: 120, y: 160), to: CGPoint(x: -300, y: 300), in: screen, aspect: aspect)
        XCTAssertTrue(screen.contains(wide))
        XCTAssertEqual(wide.width / wide.height, aspect, accuracy: 0.0001)
        XCTAssertEqual(wide.maxX, 120)
        XCTAssertEqual(wide.maxY, 210)

        let window = CGRect(x: 20, y: 30, width: 100, height: 80)
        XCTAssertEqual(CaptureSelectionGeometry.snappedEndpoint(CGPoint(x: 117, y: 106), edges: [window]), CGPoint(x: 120, y: 110))
        XCTAssertEqual(CaptureSelectionGeometry.snappedEndpoint(CGPoint(x: 117, y: 160), edges: [window]), CGPoint(x: 117, y: 160))
        let geometry = CaptureSelectionGeometry(sourceViewRect: screen, imageBounds: CGRect(x: 0, y: 0, width: 800, height: 520))
        let square = CGRect(x: 30, y: 30, width: 40, height: 40)
        let resized = geometry.resized(square, handle: .right, to: CGPoint(x: 94, y: 55), aspect: 1)
        XCTAssertEqual(resized, CGRect(x: 30, y: 18, width: 64, height: 64))
    }


    @MainActor
    func testRemovingImageBandPreservesPixelsAnnotationsAndUndo() throws {
        let image = makeTestImage(width: 80, height: 120) { context in
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 90, width: 80, height: 30))
            context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 30))
        }
        let below = AnnotationLayer(shape: .rectangle(CGRect(x: 10, y: 100, width: 20, height: 10)), color: .white, strokeWidth: 2)
        let inside = AnnotationLayer(shape: .rectangle(CGRect(x: 10, y: 50, width: 20, height: 10)), color: .white, strokeWidth: 2)
        var document = ImageDocument(sourceImage: image, sourceScale: 1, layers: [inside, below])
        try document.removeDisplayedBand(0.25...0.75)
        XCTAssertEqual(document.sourceImage.height, 60)
        XCTAssertEqual(document.samplePixel(at: CGPoint(x: 2, y: 29))?.r, 255)
        XCTAssertEqual(document.samplePixel(at: CGPoint(x: 2, y: 30))?.b, 255)
        XCTAssertEqual(document.state.layers, [below.translated(dx: 0, dy: -60)])
        XCTAssertTrue(document.undo())
        XCTAssertTrue(document.sourceImage === image)
        XCTAssertEqual(document.state.layers, [inside, below])
        XCTAssertTrue(document.redo())
        XCTAssertEqual(document.sourceImage.height, 60)

        var crossing = ImageDocument(sourceImage: image, layers: [
            AnnotationLayer(shape: .solidRedact(CGRect(x: 5, y: 20, width: 40, height: 40)), color: .black)
        ])
        XCTAssertThrowsError(try crossing.removeDisplayedBand(0.25...0.75)) { error in
            XCTAssertTrue(error is ImageBandCutError)
        }
        XCTAssertFalse(crossing.canUndo)
        XCTAssertTrue(crossing.sourceImage === image)
        XCTAssertThrowsError(try crossing.removeDisplayedBand(0...0.75))
    }


    @MainActor
    func testRemovingDisplayedBandHandlesAllRotationsAndAnExistingCrop() throws {
        let image = makeTestImage(width: 160, height: 130) { context in
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 65))
            context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
            context.fill(CGRect(x: 80, y: 65, width: 80, height: 65))
        }
        for turns in 0..<4 {
            let state = ImageDocument.State(cropRect: CGRect(x: 20, y: 10, width: 120, height: 100), quarterTurns: turns)
            var document = ImageDocument(sourceImage: image, sourceScale: 1, state: state)
            let before = try document.renderComposite()
            let original = ImageDocument(sourceImage: before)
            let originalHeight = before.height
            try document.removeDisplayedBand(0.2...0.5)
            let rendered = try document.renderComposite()
            let output = ImageDocument(sourceImage: rendered)
            XCTAssertEqual(rendered.width, before.width)
            XCTAssertEqual(rendered.height, originalHeight * 7 / 10)
            for y in 0..<rendered.height {
                let beforeY = y < originalHeight / 5 ? y : y + originalHeight * 3 / 10
                let expected = original.samplePixel(at: CGPoint(x: before.width / 2 - 3, y: beforeY))
                XCTAssertEqual(output.samplePixel(at: CGPoint(x: rendered.width / 2 - 3, y: y)), expected)
            }
        }
    }


    @MainActor
    func testEditorCropMapsRotatedPreviewAndKeepsAnnotationsUndoable() throws {
        let image = makeTestImage(width: 160, height: 120)
        let initialCrop = CGRect(x: 20, y: 10, width: 120, height: 80)
        let arrow = AnnotationLayer(shape: .arrow(start: CGPoint(x: 55, y: 45), tip: CGPoint(x: 75, y: 55)), color: .red)
        let expected = [
            CGRect(x: 50, y: 20, width: 60, height: 40),
            CGRect(x: 35, y: 30, width: 60, height: 40),
            CGRect(x: 50, y: 40, width: 60, height: 40),
            CGRect(x: 65, y: 30, width: 60, height: 40)
        ]
        for turns in 0..<4 {
            let state = ImageDocument.State(cropRect: initialCrop, quarterTurns: turns, layers: [arrow])
            var document = ImageDocument(sourceImage: image, state: state)
            document.trimDisplayedImage(to: CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.5))
            XCTAssertEqual(document.state.cropRect, expected[turns])
            XCTAssertEqual(document.state.layers, [arrow])
            let output = try document.renderComposite()
            XCTAssertEqual(output.width, turns.isMultiple(of: 2) ? 60 : 40)
            XCTAssertEqual(output.height, turns.isMultiple(of: 2) ? 40 : 60)
            XCTAssertTrue(document.undo())
            XCTAssertEqual(document.state, state)
        }
    }


    @MainActor
    func testImageDocumentBeautifyRotateAndExportEncoders() throws {
        let img = makeTestImage(width: 120, height: 80)
        var doc = ImageDocument(sourceImage: img, sourceScale: 2.0)
        doc.rotateClockwise()
        let rotated = try doc.renderComposite(scale: .original2x)
        XCTAssertEqual(rotated.width, 80)
        XCTAssertEqual(rotated.height, 120)

        doc.mutate {
            $0.beautify.enabled = true
            $0.beautify.padding = 20
        }
        let beautified = try doc.renderComposite(scale: .original2x)
        XCTAssertEqual(beautified.width, 80 + 80)  // + 2 * 20 * 2x
        XCTAssertEqual(beautified.height, 120 + 80)

        let png = try ImageDocument.encode(beautified, format: .png)
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47])

        let jpg = try ImageDocument.encode(beautified, format: .jpeg)
        XCTAssertEqual(Array(jpg.prefix(2)), [0xFF, 0xD8])

        // Tall image multi-page PDF check.
        let tall = makeTestImage(width: 200, height: 900)
        let pdf = try ImageDocument.encode(tall, format: .pdf)
        XCTAssertEqual(String(data: pdf.prefix(4), encoding: .ascii), "%PDF")
    }


    func testPixelSamplingAndFilenameTemplate() {
        let img = makeTestImage(width: 20, height: 20, color: (1.0, 0.0, 0.5))
        let doc = ImageDocument(sourceImage: img, sourceScale: 1.0)
        let sampled = doc.samplePixel(at: CGPoint(x: 5, y: 5))
        XCTAssertNotNil(sampled)
        XCTAssertEqual(sampled?.r, 255)
        XCTAssertEqual(sampled?.g, 0)
        XCTAssertEqual(sampled?.b ?? 0, 128, accuracy: 2)

        let name = ImageDocument.formatFilename(template: "拾屏-{app}-{date}", appName: "Xcode/Beta")
        XCTAssertTrue(name.contains("Xcode-Beta"))
        XCTAssertFalse(name.contains("/"))
    }


    func testImageDiffDetectsChangedRegionAndFiltersNoise() throws {
        let base = makeTestImage(width: 100, height: 100, color: (0.5, 0.5, 0.5))
        let same = makeTestImage(width: 100, height: 100, color: (0.5, 0.5, 0.5))
        let zeroDiff = try ImageDiff.compare(baseline: base, current: same, tolerance: 0)
        XCTAssertEqual(zeroDiff.changedPixels, 0)
        XCTAssertNil(zeroDiff.changedBounds)

        let modified = makeTestImage(width: 100, height: 100, color: (0.5, 0.5, 0.5)) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1))
            // CoreGraphics bottom-left coordinates: rect at (20, 30) size 10×10
            ctx.fill(CGRect(x: 20, y: 30, width: 10, height: 10))
        }
        let diff = try ImageDiff.compare(baseline: base, current: modified, tolerance: 3)
        XCTAssertEqual(diff.changedPixels, 100)
        XCTAssertEqual(diff.changedBounds?.width, 10)
        XCTAssertEqual(diff.changedBounds?.height, 10)
    }


    func testImageDiffScaleToBaselineAligns1xDesignAnd2xScreenshot() throws {
        // 1x baseline design (100x80) with uniform blue fill + white center rect
        let base1x = try makeTwoToneImage(width: 100, height: 80)
        // 2x Retina screenshot (200x160) with identical proportional layout
        let curr2x = try makeTwoToneImage(width: 200, height: 160)

        let baseline = DiffBaseline(scaleFactor: 1.0, sourceName: "mockup.psd", image: base1x)
        XCTAssertEqual(baseline.sourceName, "mockup.psd")

        let scaledResult = try ImageDiff.compare(
            baseline: baseline.image,
            current: curr2x,
            tolerance: 4,
            alignment: .scaleToBaseline
        )
        XCTAssertTrue(scaledResult.sizeMismatch)
        XCTAssertEqual(scaledResult.alignment, .scaleToBaseline)
        XCTAssertEqual(scaledResult.alignedBaselineImage.width, 100)
        XCTAssertEqual(scaledResult.alignedCurrentImage.width, 100)
        XCTAssertEqual(scaledResult.alignedCurrentImage.height, 80)
        XCTAssertEqual(scaledResult.changedPixels, 0)
    }


    @MainActor
    func testImageCollageHorizontalVerticalAndGrid() throws {
        let img1 = makeTestImage(width: 200, height: 100, color: (0.9, 0.2, 0.2))
        let img2 = makeTestImage(width: 200, height: 100, color: (0.2, 0.2, 0.9))
        let img3 = makeTestImage(width: 200, height: 100, color: (0.2, 0.8, 0.3))

        let horiz = try ImageCollage.render(
            items: [CollageItem(image: img1, label: "Before"), CollageItem(image: img2, label: "After")],
            options: CollageOptions(layout: .horizontal, spacing: 20, padding: 30)
        )
        XCTAssertEqual(horiz.width, 30 * 2 + 200 * 2 + 20)
        XCTAssertEqual(horiz.height, 30 * 2 + 100 + 42)

        let vert = try ImageCollage.render(
            items: [CollageItem(image: img1), CollageItem(image: img2)],
            options: CollageOptions(layout: .vertical, spacing: 16, padding: 20)
        )
        XCTAssertEqual(vert.width, 20 * 2 + 200)
        XCTAssertEqual(vert.height, 20 * 2 + 100 * 2 + 16)

        let grid = try ImageCollage.render(
            items: [CollageItem(image: img1), CollageItem(image: img2), CollageItem(image: img3)],
            options: CollageOptions(layout: .grid2x2, spacing: 10, padding: 15)
        )
        XCTAssertEqual(grid.width, 15 * 2 + 200 * 2 + 10)
        XCTAssertEqual(grid.height, 15 * 2 + 100 * 2 + 10)
    }


    @MainActor
    func testWatermarkAutoContrastVisibleOnPureWhiteAndPureBlackImages() throws {
        // Pure white canvas: auto contrast must draw dark ink so watermark is clearly visible.
        let white = try makeSolidImage(width: 600, height: 400, r: 1, g: 1, b: 1)
        var whiteDoc = ImageDocument(sourceImage: white, sourceScale: 2.0)
        whiteDoc.mutate {
            $0.watermark = WatermarkStyle(enabled: true, text: "CONFIDENTIAL", opacity: 0.45, tiled: true, colorMode: .auto)
        }
        let whiteOut = try whiteDoc.renderComposite(scale: .original2x, includeDecorations: true)
        let whiteDiff = try ImageDiff.compare(baseline: white, current: whiteOut, tolerance: 8)
        XCTAssertGreaterThan(whiteDiff.changedPixels, 500, "Tiled auto-contrast watermark must be clearly visible on white background")

        // Pure black canvas: auto contrast must draw light ink so watermark is clearly visible.
        let black = try makeSolidImage(width: 600, height: 400, r: 0, g: 0, b: 0)
        var blackDoc = ImageDocument(sourceImage: black, sourceScale: 2.0)
        blackDoc.mutate {
            $0.watermark = WatermarkStyle(enabled: true, text: "CONFIDENTIAL", opacity: 0.45, tiled: false, colorMode: .auto)
        }
        let blackOut = try blackDoc.renderComposite(scale: .original2x, includeDecorations: true)
        let blackDiff = try ImageDiff.compare(baseline: black, current: blackOut, tolerance: 8)
        XCTAssertGreaterThan(blackDiff.changedPixels, 100, "Corner auto-contrast watermark must be clearly visible on dark background")
    }


    func testAnnotationToolDefaultColorsAndCapabilities() {
        XCTAssertEqual(AnnotationTool.arrow.defaultColor, .red)
        XCTAssertEqual(AnnotationTool.highlighter.defaultColor, .yellow)
        XCTAssertEqual(AnnotationTool.solidRedact.defaultColor, .black)
        XCTAssertEqual(AnnotationTool.brush.defaultColor, .blue)
        XCTAssertTrue(AnnotationTool.arrow.supportsColor)
        XCTAssertTrue(AnnotationTool.arrow.supportsStroke)
        XCTAssertTrue(AnnotationTool.text.supportsColor)
        XCTAssertTrue(AnnotationTool.text.supportsFontSize)
        XCTAssertFalse(AnnotationTool.mosaic.supportsColor)
        XCTAssertFalse(AnnotationTool.loupe.supportsColor)
    }


    @MainActor
    func testSixteenAnnotationToolsRenderCapabilitiesAndTranslation() throws {
        XCTAssertEqual(AnnotationTool.allCases.count, 17)
        XCTAssertFalse(AnnotationTool.backgroundErase.supportsColor)
        XCTAssertTrue(AnnotationTool.line.supportsColor && AnnotationTool.line.supportsStroke)
        XCTAssertTrue(AnnotationTool.ellipse.supportsColor && AnnotationTool.ellipse.supportsStroke)
        XCTAssertTrue(AnnotationTool.callout.supportsColor && AnnotationTool.callout.supportsFontSize && AnnotationTool.callout.isTextBased)
        XCTAssertTrue(AnnotationTool.stamp.supportsColor)
        XCTAssertEqual(AnnotationTool.stamp.defaultColor, .green)
        XCTAssertFalse(AnnotationTool.blur.supportsColor)

        let base = try makeTwoToneImage(width: 320, height: 240)
        var doc = ImageDocument(sourceImage: base, sourceScale: 2.0)

        let lineLayer = AnnotationLayer(shape: .line(start: CGPoint(x: 20, y: 20), end: CGPoint(x: 180, y: 40)), color: .red, strokeWidth: 5)
        let ellipseLayer = AnnotationLayer(shape: .ellipse(CGRect(x: 30, y: 50, width: 100, height: 70)), color: .blue, strokeWidth: 5)
        let blurLayer = AnnotationLayer(shape: .blur(rect: CGRect(x: 60, y: 50, width: 120, height: 90), radius: 18), color: .black, strokeWidth: 4)
        let calloutLayer = AnnotationLayer(shape: .callout(content: "重点说明", origin: CGPoint(x: 40, y: 150), fontSize: 18), color: .orange, strokeWidth: 4)
        let stampLayer = AnnotationLayer(shape: .stamp(kind: .check, center: CGPoint(x: 240, y: 120)), color: .green, strokeWidth: 4)

        XCTAssertTrue(blurLayer.isRedaction)
        XCTAssertFalse(calloutLayer.isRedaction)
        XCTAssertFalse(stampLayer.isRedaction)

        // Verify boundingBox & translation shift coordinates cleanly
        let movedStamp = stampLayer.translated(dx: 15, dy: -10)
        XCTAssertEqual(movedStamp.boundingBox.midX, stampLayer.boundingBox.midX + 15, accuracy: 0.5)
        XCTAssertEqual(movedStamp.boundingBox.midY, stampLayer.boundingBox.midY - 10, accuracy: 0.5)

        doc.appendLayer(lineLayer)
        doc.appendLayer(ellipseLayer)
        doc.appendLayer(blurLayer)
        doc.appendLayer(calloutLayer)
        doc.appendLayer(stampLayer)

        let rendered = try doc.renderComposite(scale: .original2x, includeDecorations: false)
        let diff = try ImageDiff.compare(baseline: base, current: rendered, tolerance: 5)
        XCTAssertGreaterThan(diff.changedPixels, 500, "New annotation shapes (line, ellipse, blur, callout, stamp) must render visible pixels")

        // Verify PixelEffectCache hits in O(1) for identical blur/mosaic regions and clears cleanly
        ImageDocument.clearEffectCache()
        let blurRect = CGRect(x: 40, y: 40, width: 100, height: 80)
        let firstBlur = try XCTUnwrap(ImageDocument.makeBlurredPixels(from: base, rect: blurRect, radius: 14))
        let secondBlur = try XCTUnwrap(ImageDocument.makeBlurredPixels(from: base, rect: blurRect, radius: 14))
        XCTAssertTrue(firstBlur === secondBlur, "Repeated blur renders of identical region must hit PixelEffectCache")
        let firstMosaic = try XCTUnwrap(ImageDocument.makeMosaicPixels(from: base, rect: blurRect, blockSize: 12))
        let secondMosaic = try XCTUnwrap(ImageDocument.makeMosaicPixels(from: base, rect: blurRect, blockSize: 12))
        XCTAssertTrue(firstMosaic === secondMosaic, "Repeated mosaic renders of identical region must hit PixelEffectCache")
        ImageDocument.clearEffectCache()
    }


    func testAnnotationControlHandlesResizeAndRedactionStyleSwitching() {
        // 1. Arrow endpoint handle hit-test & 45-degree shift snap
        let arrow = AnnotationLayer(shape: .arrow(start: CGPoint(x: 10, y: 10), tip: CGPoint(x: 110, y: 10)), color: .red, strokeWidth: 4)
        XCTAssertEqual(arrow.controlHandles.count, 2)
        XCTAssertEqual(arrow.hitTestHandle(CGPoint(x: 108, y: 12), tolerance: 10), .end)
        let snapped = arrow.resized(handle: .end, to: CGPoint(x: 110, y: 105), shiftSnap: true)
        if case .arrow(let s, let t) = snapped.shape {
            XCTAssertEqual(s.x, 10, accuracy: 0.1)
            XCTAssertEqual(t.x - s.x, t.y - s.y, accuracy: 1.0, "Shift snap should lock arrow to 45° diagonal")
        } else {
            XCTFail("Expected arrow shape")
        }

        // 2. Redaction rect corner resize + non-destructive blur <-> mosaic <-> solid switching
        let blur = AnnotationLayer(shape: .blur(rect: CGRect(x: 20, y: 30, width: 100, height: 60), radius: 18), color: .black, strokeWidth: 4)
        XCTAssertEqual(blur.controlHandles.count, 4)
        XCTAssertEqual(blur.redactionStyle, .blur)
        let resizedBlur = blur.resized(handle: .bottomRight, to: CGPoint(x: 220, y: 130))
        if case .blur(let r, _) = resizedBlur.shape {
            XCTAssertEqual(r.width, 200, accuracy: 0.5)
            XCTAssertEqual(r.height, 100, accuracy: 0.5)
        } else {
            XCTFail("Expected resized blur")
        }

        let asMosaic = resizedBlur.withRedactionStyle(.mosaic, sourceScale: 2.0)
        XCTAssertEqual(asMosaic.redactionStyle, .mosaic)
        let asSolid = asMosaic.withRedactionStyle(.solid, sourceScale: 2.0)
        XCTAssertEqual(asSolid.redactionStyle, .solid)
        let backToBlur = asSolid.withRedactionStyle(.blur, sourceScale: 2.0)
        XCTAssertEqual(backToBlur.redactionStyle, .blur)

        // 3. Loupe rim radius resize
        let loupe = AnnotationLayer(shape: .loupe(center: CGPoint(x: 100, y: 100), radius: 50, magnification: 2.0), color: .blue, strokeWidth: 4)
        XCTAssertEqual(loupe.hitTestHandle(CGPoint(x: 150, y: 100), tolerance: 8), .radius)
        let bigLoupe = loupe.resized(handle: .radius, to: CGPoint(x: 200, y: 100))
        if case .loupe(_, let radius, _) = bigLoupe.shape {
            XCTAssertEqual(radius, 100, accuracy: 0.5)
        } else {
            XCTFail("Expected loupe shape")
        }
    }


    func testMultiDisplayCompositorStitchesMixedDPIScreens() throws {
        // Left Retina 2x display: frame (0, 0, 100, 80), image 200x160 solid red
        let leftImg = try makeSolidImage(width: 200, height: 160, r: 0.95, g: 0.15, b: 0.15)
        // Right external 1x display: frame (100, 0, 100, 80), image 100x80 solid blue
        let rightImg = try makeSolidImage(width: 100, height: 80, r: 0.12, g: 0.35, b: 0.95)

        let slices = [
            MultiDisplayCompositor.DisplaySlice(screenFrame: CGRect(x: 0, y: 0, width: 100, height: 80), scaleFactor: 2.0, image: leftImg),
            MultiDisplayCompositor.DisplaySlice(screenFrame: CGRect(x: 100, y: 0, width: 100, height: 80), scaleFactor: 1.0, image: rightImg)
        ]

        // Cross-screen selection spanning x: 50...150 (50pt on left 2x + 50pt on right 1x), y: 20...60 (40pt tall)
        let composed = try MultiDisplayCompositor.compose(
            displays: slices,
            globalSelection: CGRect(x: 50, y: 20, width: 100, height: 40)
        )
        XCTAssertEqual(composed.displayCount, 2)
        XCTAssertEqual(composed.scaleFactor, 2.0, accuracy: 0.01)
        XCTAssertEqual(composed.image.width, 200)
        XCTAssertEqual(composed.image.height, 80)

        // Verify left quarter is red and right quarter is blue
        let leftColor = try sampleRGB(in: composed.image, x: 40, y: 40)
        let rightColor = try sampleRGB(in: composed.image, x: 160, y: 40)
        XCTAssertGreaterThan(leftColor.r, 200)
        XCTAssertLessThan(leftColor.b, 80)
        XCTAssertGreaterThan(rightColor.b, 200)
        XCTAssertLessThan(rightColor.r, 80)
    }

    func testImageDocumentProvenanceTracksAnnotationsCropsAndBandRemoval() throws {
        let base = try makeSolidImage(width: 200, height: 200, r: 0.2, g: 0.4, b: 0.8)
        var doc = ImageDocument(sourceImage: base, sourceScale: 2.0, provenance: .uneditedCapture)
        XCTAssertTrue(doc.canExportUneditedOriginal)
        XCTAssertTrue(doc.isUneditedComposite)

        // Adding a non-destructive annotation preserves unedited original while marking composite edited
        doc.mutate { $0.quarterTurns = 1 }
        XCTAssertTrue(doc.canExportUneditedOriginal)
        XCTAssertFalse(doc.isUneditedComposite)

        // Post-capture editor trim marks pixel mutation and disables unedited original claim
        doc.trimDisplayedImage(to: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        XCTAssertTrue(doc.hasPixelMutation)
        XCTAssertFalse(doc.canExportUneditedOriginal)
        XCTAssertFalse(doc.isUneditedComposite)

        // Undoing trim restores unedited original availability
        XCTAssertTrue(doc.undo())
        XCTAssertFalse(doc.hasPixelMutation)
        XCTAssertTrue(doc.canExportUneditedOriginal)

        // Stitched and unknown documents never claim unedited single capture
        let stitched = ImageDocument(sourceImage: base, sourceScale: 2.0, provenance: .stitchedScroll)
        XCTAssertFalse(stitched.canExportUneditedOriginal)
        let unknown = ImageDocument(sourceImage: base, sourceScale: 2.0)
        XCTAssertFalse(unknown.canExportUneditedOriginal)

        // capturedAt is preserved through compactedForPersistence()
        let capturedAt = Date(timeIntervalSince1970: 1_735_689_600)
        var timedDoc = ImageDocument(sourceImage: base, sourceScale: 2.0, capturedAt: capturedAt, provenance: .uneditedCapture)
        timedDoc.setCropRect(CGRect(x: 10, y: 10, width: 100, height: 100))
        let compacted = timedDoc.compactedForPersistence()
        XCTAssertEqual(compacted.capturedAt, capturedAt)
        XCTAssertEqual(compacted.provenance, .uneditedCapture)
    }

    @MainActor
    func testRenderUneditedCaptureIgnoresAnnotationsAndRejectsAfterPixelMutation() throws {
        let base = try makeSolidImage(width: 120, height: 120, r: 0.15, g: 0.75, b: 0.25)
        var doc = ImageDocument(sourceImage: base, sourceScale: 2.0, provenance: .uneditedCapture)
        // Add a bright red solid redaction covering the entire image + 90 deg rotation + beautify
        doc.mutate { state in
            state.layers.append(AnnotationLayer(
                shape: .solidRedact(CGRect(x: 0, y: 0, width: 120, height: 120)),
                color: .red
            ))
            state.quarterTurns = 1
            state.beautify.enabled = true
        }
        // Composite shows red annotation, whereas renderUneditedCapture returns the pure original green pixels!
        let composite = try doc.renderComposite(scale: .original2x)
        let raw = try doc.renderUneditedCapture()
        XCTAssertEqual(raw.width, 120)
        XCTAssertEqual(raw.height, 120)
        let rawPixel = try sampleRGB(in: raw, x: 60, y: 60)
        XCTAssertGreaterThan(rawPixel.g, 160)
        XCTAssertLessThan(rawPixel.r, 80)
        XCTAssertGreaterThan(composite.width, 120) // beautify padding increased composite size

        // After post-capture trim, renderUneditedCapture must refuse
        doc.trimDisplayedImage(to: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        XCTAssertThrowsError(try doc.renderUneditedCapture())
    }

    @MainActor
    func testBackgroundEraseLayerSamplesSurroundingBackgroundAndPreservesOriginal() throws {
        let width = 160, height = 160
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return XCTFail("Failed to allocate bitmap context")
        }
        // Dark chat background rgb(24, 28, 34)
        ctx.setFillColor(CGColor(srgbRed: 24.0 / 255, green: 28.0 / 255, blue: 34.0 / 255, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Bright floating icon in the center
        ctx.setFillColor(CGColor(srgbRed: 0.20, green: 0.55, blue: 1.0, alpha: 1))
        ctx.fill(CGRect(x: 65, y: 65, width: 30, height: 30))
        guard let base = ctx.makeImage() else { return XCTFail("Failed to create image") }

        var doc = ImageDocument(sourceImage: base, sourceScale: 2.0, provenance: .uneditedCapture)
        let eraseLayer = AnnotationLayer(
            shape: .backgroundErase(CGRect(x: 62, y: 62, width: 36, height: 36)),
            color: .black
        )
        XCTAssertEqual(eraseLayer.redactionStyle, .backgroundErase)
        XCTAssertEqual(eraseLayer.withRedactionStyle(.solid, sourceScale: 2.0).redactionStyle, .solid)
        XCTAssertEqual(eraseLayer.withRedactionStyle(.solid, sourceScale: 2.0).withRedactionStyle(.backgroundErase, sourceScale: 2.0).redactionStyle, .backgroundErase)

        doc.mutate { $0.layers.append(eraseLayer) }
        XCTAssertTrue(doc.hasNonDestructiveEdits)
        XCTAssertFalse(doc.hasPixelMutation)
        XCTAssertTrue(doc.canExportUneditedOriginal)

        let composite = try doc.renderComposite(scale: .original2x)
        let centerPixel = try sampleRGB(in: composite, x: 80, y: 80)
        XCTAssertLessThan(abs(Int(centerPixel.r) - 24), 10)
        XCTAssertLessThan(abs(Int(centerPixel.g) - 28), 10)
        XCTAssertLessThan(abs(Int(centerPixel.b) - 34), 10)

        // Original capture still preserves the untouched blue badge for honest evidence export.
        let raw = try doc.renderUneditedCapture()
        let rawCenter = try sampleRGB(in: raw, x: 80, y: 80)
        XCTAssertGreaterThan(rawCenter.b, 200)
    }

    func testScrollStationaryOverlayFilterDetectsBadgeAndFindsDonorPatch() throws {
        let width = 240, height = 240
        let offsets = [0, 80, 160]
        let badgeTopLeft = CGRect(x: 184, y: 172, width: 44, height: 32)
        let cs = CGColorSpaceCreateDeviceRGB()

        let frames: [CGImage] = try offsets.map { offset in
            guard let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { throw CaptureError.unableToRender }
            // Dark background
            ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            // Scrolling content rows (unique pattern per world row)
            for worldRow in stride(from: 0, to: 500, by: 24) {
                let viewY = worldRow - offset
                guard viewY >= -16, viewY < height else { continue }
                let barWidth = 80 + (worldRow * 17) % 130
                let cgY = height - viewY - 12
                ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.86, blue: 0.88, alpha: 1))
                ctx.fill(CGRect(x: 16, y: cgY, width: barWidth, height: 10))
            }

            // Stationary bright blue floating pill at fixed viewport position
            let badgeCGY = CGFloat(height) - badgeTopLeft.maxY
            ctx.setFillColor(CGColor(srgbRed: 0.18, green: 0.56, blue: 0.98, alpha: 1))
            ctx.fill(CGRect(x: badgeTopLeft.minX, y: badgeCGY, width: badgeTopLeft.width, height: badgeTopLeft.height))
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: badgeTopLeft.minX + 8, y: badgeCGY + 10, width: 28, height: 12))

            guard let img = ctx.makeImage() else { throw CaptureError.unableToRender }
            return img
        }

        let detected = ScrollStationaryOverlayFilter.detectStationaryOverlays(
            frames: frames,
            offsets: offsets,
            fullFrameSize: CGSize(width: width, height: height)
        )
        XCTAssertFalse(detected.isEmpty, "Expected stationary floating badge to be detected")
        let matching = detected.first { $0.intersects(badgeTopLeft) }
        XCTAssertNotNil(matching)

        if let overlay = matching {
            let donor = ScrollStationaryOverlayFilter.findDonorPatch(
                overlayRect: overlay,
                sliceRange: 0..<height,
                targetIndex: 0,
                offsets: offsets,
                frameHeight: height
            )
            XCTAssertNotNil(donor)
            XCTAssertEqual(donor?.donorIndex, 1)
            if let donor {
                XCTAssertFalse(donor.donorSourceRect.intersects(overlay))
            }
        }
    }

    func testScrollCaptureCleanerDetectsAndCleansMovingScrollbarWithoutFalsePositives() throws {
        let width = 320, height = 260
        let offsets = [0, 80, 160, 240]
        let cs = CGColorSpaceCreateDeviceRGB()

        // 1. Dark-mode scrolling page with a moving right-edge overlay scrollbar (x: 306..<314).
        let framesWithScrollbar: [CGImage] = try offsets.enumerated().map { idx, offset in
            guard let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { throw CaptureError.unableToRender }
            ctx.setFillColor(CGColor(srgbRed: 0.06, green: 0.06, blue: 0.07, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            for worldRow in stride(from: 0, to: 620, by: 22) {
                let viewY = worldRow - offset
                guard viewY >= -12, viewY < height else { continue }
                let barW = 120 + (worldRow * 19) % 150
                ctx.setFillColor(CGColor(srgbRed: 0.82, green: 0.84, blue: 0.87, alpha: 1))
                ctx.fill(CGRect(x: 18, y: height - viewY - 10, width: barW, height: 8))
            }

            // Moving scrollbar thumb on right edge: moves downward as offset increases.
            let thumbTop = 16 + idx * 54
            let thumbH = 44
            ctx.setFillColor(CGColor(srgbRed: 0.38, green: 0.39, blue: 0.42, alpha: 1))
            ctx.fill(CGRect(x: 306, y: height - thumbTop - thumbH, width: 8, height: thumbH))

            guard let img = ctx.makeImage() else { throw CaptureError.unableToRender }
            return img
        }

        let noSidebars = DetectedFixedSidebars(leftWidth: 0, rightWidth: 0, fullWidth: width)
        let zones = ScrollCaptureCleaner.defaultScrollbarCandidateZones(
            fullWidth: width, sidebars: noSidebars, includeOuterSidebarEdges: true
        )
        let detected = ScrollCaptureCleaner.detectScrollbars(
            frameCount: framesWithScrollbar.count,
            frameSize: CGSize(width: width, height: height),
            offsets: offsets,
            candidateZones: zones
        ) { idx, rect in
            framesWithScrollbar[idx].cropping(to: rect)
        }

        XCTAssertEqual(detected.count, 1, "Expected exactly one right-edge scrollbar to be detected")
        let sb = try XCTUnwrap(detected.first)
        XCTAssertTrue(sb.trackXRange.lowerBound <= 306 && sb.trackXRange.upperBound >= 314)
        XCTAssertNotNil(sb.thumbYRanges[0])
        XCTAssertNotNil(sb.thumbYRanges[1])

        // Donor patch for frame 1 should resolve to an unobstructed neighboring frame.
        let donor = ScrollCaptureCleaner.findScrollbarDonorPatch(
            scrollbar: sb,
            sliceRange: 0..<height,
            targetIndex: 1,
            offsets: offsets,
            frameHeight: height
        )
        XCTAssertNotNil(donor)

        // Clean track strip should be produced for fallback use.
        let cleanTrack = ScrollCaptureCleaner.buildCleanTrackStrip(
            scrollbar: sb,
            frameCount: framesWithScrollbar.count,
            frameHeight: height,
            colorSpace: cs
        ) { idx, rect in
            framesWithScrollbar[idx].cropping(to: rect)
        }
        XCTAssertNotNil(cleanTrack)

        // 2. Full-bleed scrolling content touching the right edge (NO scrollbar) must produce 0 detections.
        let framesNoScrollbar: [CGImage] = try offsets.map { offset in
            guard let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { throw CaptureError.unableToRender }
            ctx.setFillColor(CGColor(srgbRed: 0.06, green: 0.06, blue: 0.07, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            for worldRow in stride(from: 0, to: 620, by: 24) {
                let viewY = worldRow - offset
                guard viewY >= -14, viewY < height else { continue }
                let brightness = 0.25 + Double((worldRow / 24) % 5) * 0.14
                ctx.setFillColor(CGColor(srgbRed: brightness, green: brightness + 0.05, blue: brightness + 0.1, alpha: 1))
                // Full-width card extending all the way to x = width
                ctx.fill(CGRect(x: 0, y: height - viewY - 14, width: width, height: 12))
            }
            guard let img = ctx.makeImage() else { throw CaptureError.unableToRender }
            return img
        }

        let falsePositives = ScrollCaptureCleaner.detectScrollbars(
            frameCount: framesNoScrollbar.count,
            frameSize: CGSize(width: width, height: height),
            offsets: offsets,
            candidateZones: zones
        ) { idx, rect in
            framesNoScrollbar[idx].cropping(to: rect)
        }
        XCTAssertTrue(falsePositives.isEmpty, "Full-bleed scrolling content should not be flagged as a scrollbar")
    }

    func testScrollCaptureCleanerDetectsFixedRightSidebarAndIgnoresBlankMargins() throws {
        let width = 360, height = 240
        let offsets = [0, 72, 144]
        let cs = CGColorSpaceCreateDeviceRGB()

        // 1. Main scrolling pane (x: 0..<260) + fixed textured right sidebar (x: 260..<360) with 1px divider.
        let framesWithSidebar: [CGImage] = try offsets.map { offset in
            guard let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { throw CaptureError.unableToRender }
            ctx.setFillColor(CGColor(srgbRed: 0.05, green: 0.05, blue: 0.06, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 260, height: height))

            // Scrolling main content
            for worldRow in stride(from: 0, to: 520, by: 20) {
                let viewY = worldRow - offset
                guard viewY >= -10, viewY < height else { continue }
                let barW = 90 + (worldRow * 23) % 140
                ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.86, blue: 0.88, alpha: 1))
                ctx.fill(CGRect(x: 16, y: height - viewY - 9, width: barW, height: 8))
            }

            // Fixed right sidebar background + 1px inner divider + stationary menu items
            ctx.setFillColor(CGColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1))
            ctx.fill(CGRect(x: 260, y: 0, width: 100, height: height))
            ctx.setFillColor(CGColor(srgbRed: 0.28, green: 0.30, blue: 0.34, alpha: 1))
            ctx.fill(CGRect(x: 260, y: 0, width: 1, height: height))
            ctx.setFillColor(CGColor(srgbRed: 0.72, green: 0.75, blue: 0.80, alpha: 1))
            for itemY in stride(from: 20, to: 210, by: 28) {
                ctx.fill(CGRect(x: 274, y: height - itemY - 10, width: 68, height: 10))
            }

            guard let img = ctx.makeImage() else { throw CaptureError.unableToRender }
            return img
        }

        let sidebars = ScrollCaptureCleaner.detectFixedSidebars(
            frames: framesWithSidebar,
            offsets: offsets,
            fullFrameSize: CGSize(width: width, height: height)
        )
        XCTAssertEqual(sidebars.leftWidth, 0)
        XCTAssertGreaterThanOrEqual(sidebars.rightWidth, 80)
        XCTAssertLessThanOrEqual(sidebars.rightWidth, 120)

        let extStrip = ScrollCaptureCleaner.sampleSidebarExtensionStrip(
            from: framesWithSidebar[0],
            sidebarXRange: (width - sidebars.rightWidth)..<width,
            innerEdgeIsLeft: true
        )
        XCTAssertNotNil(extStrip)
        XCTAssertEqual(extStrip?.width, sidebars.rightWidth)
        XCTAssertEqual(extStrip?.height, 1)

        // 2. Centered scrolling article with wide blank margins must NOT be misclassified as fixed sidebars.
        let framesCentered: [CGImage] = try offsets.map { offset in
            guard let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { throw CaptureError.unableToRender }
            ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            for worldRow in stride(from: 0, to: 520, by: 20) {
                let viewY = worldRow - offset
                guard viewY >= -10, viewY < height else { continue }
                ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.14, blue: 0.18, alpha: 1))
                ctx.fill(CGRect(x: 80, y: height - viewY - 9, width: 200, height: 8))
            }
            guard let img = ctx.makeImage() else { throw CaptureError.unableToRender }
            return img
        }

        let centeredSidebars = ScrollCaptureCleaner.detectFixedSidebars(
            frames: framesCentered,
            offsets: offsets,
            fullFrameSize: CGSize(width: width, height: height)
        )
        XCTAssertFalse(centeredSidebars.hasAny, "Blank margins of a centered article should not be classified as fixed sidebars")
    }

    func testScrollAlignmentDetectsSamePositionLazyLoadRefreshAndStickyFooter() {
        let rows = 200, cols = 64
        var prevSamples = [UInt8](repeating: 20, count: rows * cols)
        var prevTexture = [UInt8](repeating: 0, count: rows)
        for y in 0..<rows {
            // Regular content rows except a skeleton placeholder band at y = 80..<120
            if y >= 80 && y < 120 {
                for x in 10..<54 { prevSamples[y * cols + x] = 42 }
                prevTexture[y] = 22
            } else if y % 12 < 5 {
                for x in 6..<(20 + (y * 7) % 36) { prevSamples[y * cols + x] = 210 }
                prevTexture[y] = 190
            }
        }
        var currSamples = prevSamples
        var currTexture = prevTexture
        // Lazy-loaded photo pops into y = 80..<120 at the exact same scroll position
        for y in 80..<120 {
            for x in 10..<54 {
                currSamples[y * cols + x] = UInt8((x * 13 + y * 7) % 220 + 20)
            }
            currTexture[y] = 200
        }
        let prev = ScrollSignature(rows: rows, columns: cols, samples: prevSamples, texture: prevTexture)
        let curr = ScrollSignature(rows: rows, columns: cols, samples: currSamples, texture: currTexture)
        XCTAssertTrue(ScrollAlignment.isSamePositionRefresh(prev, curr))

        // Consistent sticky footer across 3 scrolling frames
        func makeFrameWithFooter(offset: Int) -> ScrollSignature {
            var s = [UInt8](repeating: 18, count: rows * cols)
            var t = [UInt8](repeating: 0, count: rows)
            for y in 0..<152 {
                let world = y + offset
                if world % 16 < 6 {
                    let span = 12 + (world * 11) % 44
                    for x in 4..<min(cols, 4 + span) { s[y * cols + x] = 220 }
                    t[y] = 202
                }
            }
            // Sticky bottom input bar at y = 152..<200 (height = 48)
            for y in 152..<rows {
                for x in 4..<(cols - 4) { s[y * cols + x] = (y == 152 || y == 199) ? 120 : 48 }
                t[y] = (y == 152 || y == 199) ? 102 : 30
            }
            return ScrollSignature(rows: rows, columns: cols, samples: s, texture: t)
        }
        let f0 = makeFrameWithFooter(offset: 0)
        let f1 = makeFrameWithFooter(offset: 60)
        let f2 = makeFrameWithFooter(offset: 120)
        let footerH = ScrollCaptureCleaner.detectConsistentStickyFooterHeight(
            signatures: [f0, f1, f2],
            offsets: [0, 60, 120]
        )
        XCTAssertGreaterThanOrEqual(footerH, 44)
        XCTAssertLessThanOrEqual(footerH, 52)
    }

    func testLongImageSlicerAvoidsTextBandsAndEncodesMultiPagePDF() throws {
        let width = 300, height = 1000
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw CaptureError.unableToRender }

        // White page with bold text bands every 40px (top-left y: 0..<24 is text, 24..<40 is blank gap).
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1))
        for blockTop in stride(from: 0, to: height, by: 40) {
            // Draw alternating dark strokes to simulate dense text lines in blockTop ..< blockTop + 24
            for x in stride(from: 16, to: width - 16, by: 10) {
                ctx.fill(CGRect(x: x, y: height - (blockTop + 24), width: 6, height: 24))
            }
        }
        let tallImage = try XCTUnwrap(ctx.makeImage())
        XCTAssertTrue(LongImageSlicer.isLongImage(width: width, height: height))

        // Target page height = 372 (lands right in the middle of a text band 360..<384!).
        // Smart slicer must snap the cut into a blank gap (y % 40 in 24...40).
        let rects = LongImageSlicer.computeSliceRects(for: tallImage, targetPageHeight: 372)
        XCTAssertGreaterThanOrEqual(rects.count, 2)
        XCTAssertEqual(Int(rects.first?.minY ?? -1), 0)
        XCTAssertEqual(Int(rects.last?.maxY ?? -1), height)

        for cutRect in rects.dropLast() {
            let cutY = Int(cutRect.maxY)
            let phase = cutY % 40
            XCTAssertTrue(phase >= 23 || phase == 0, "Cut at y=\(cutY) (phase \(phase)) landed inside a text band instead of a blank gap")
        }

        let pages = LongImageSlicer.sliceImages(from: tallImage, preset: .documentA4)
        XCTAssertGreaterThanOrEqual(pages.count, 2)
        let pdfData = try XCTUnwrap(LongImageSlicer.encodeMultiPagePDF(pages: pages, scale: 2.0))
        XCTAssertTrue(pdfData.starts(with: Data("%PDF-".utf8)), "Expected valid PDF header")
    }

    func testOCRTextFormatterUnwrapsHardLineBreaksCleanly() {
        let input = """
        这是一段被PDF
        强制换行的中文
        测试段落。

        This is an English para-
        graph split across
        multiple lines.
        - First bullet
        - Second bullet
        1. Numbered item
        """
        let expected = """
        这是一段被PDF强制换行的中文测试段落。

        This is an English paragraph split across multiple lines.
        - First bullet
        - Second bullet
        1. Numbered item
        """
        XCTAssertEqual(OCRTextFormatter.unwrapHardLineBreaks(input), expected)
    }

}
