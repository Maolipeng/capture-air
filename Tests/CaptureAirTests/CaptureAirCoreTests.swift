import AVFoundation
import CaptureAirCore
import CoreGraphics
import CoreMedia
import XCTest

final class CaptureAirCoreTests: XCTestCase {

    // MARK: - Helpers

    private func makeTestImage(
        width: Int, height: Int,
        color: (r: CGFloat, g: CGFloat, b: CGFloat) = (0.2, 0.4, 0.8),
        colorSpaceName: CFString = CGColorSpace.sRGB,
        drawExtra: ((CGContext) -> Void)? = nil
    ) -> CGImage {
        let cs = CGColorSpace(name: colorSpaceName)!
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(colorSpace: cs, components: [color.r, color.g, color.b, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        drawExtra?(ctx)
        return ctx.makeImage()!
    }

    private func makeSyntheticScrollDocument(totalRows: Int, columns: Int = 48) -> [[UInt8]] {
        // Generate rich, non-repeating row patterns simulating real text & UI lines.
        (0..<totalRows).map { row in
            (0..<columns).map { col in
                let hash = ((row &* 73) ^ (col &* 19) ^ ((row / 5) &* 41)) & 0xFF
                let wave = ((row * 3 + col * 7) % 180)
                return UInt8((hash &+ wave) & 0xFF)
            }
        }
    }

    private func makeSignature(
        from doc: [[UInt8]],
        viewportStart: Int,
        viewportHeight: Int,
        stickyTop: [[UInt8]] = [],
        stickyBottom: [[UInt8]] = []
    ) -> ScrollSignature {
        let columns = doc[0].count
        var samples: [UInt8] = []
        var texture: [UInt8] = []
        samples.reserveCapacity(viewportHeight * columns)
        texture.reserveCapacity(viewportHeight)

        for y in 0..<viewportHeight {
            let rowData: [UInt8]
            if y < stickyTop.count {
                rowData = stickyTop[y]
            } else if y >= viewportHeight - stickyBottom.count {
                rowData = stickyBottom[y - (viewportHeight - stickyBottom.count)]
            } else {
                rowData = doc[viewportStart + y]
            }
            samples.append(contentsOf: rowData)
            let lo = rowData.min() ?? 0
            let hi = rowData.max() ?? 0
            texture.append(hi &- lo)
        }
        return ScrollSignature(rows: viewportHeight, columns: columns, samples: samples, texture: texture)
    }

    // MARK: - ScrollAlignment Tests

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

    // MARK: - ImageDocument Tests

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

    // MARK: - Smart Redaction & OCR Formatting Tests

    func testSmartRedactionDetectorMatchesSensitiveTokens() {
        let sample = "Contact alice@example.com or 138-1234-5678, key sk-proj1234567890abcdef1234"
        let matches = SmartRedactionDetector.detectMatches(in: sample)
        let kinds = Set(matches.map(\.kind))
        XCTAssertTrue(kinds.contains(.email))
        XCTAssertTrue(kinds.contains(.phone))
        XCTAssertTrue(kinds.contains(.secret))
        XCTAssertTrue(matches.allSatisfy { $0.maskedPreview.contains("•") })
    }

    func testOCRFormattingCodeIndentAndMarkdownTable() {
        let codeBlocks = [
            RecognizedTextBlock(text: "func greet() {", rect: CGRect(x: 20, y: 10, width: 140, height: 18), confidence: 1),
            RecognizedTextBlock(text: "print(\"hi\")", rect: CGRect(x: 60, y: 36, width: 110, height: 18), confidence: 1),
            RecognizedTextBlock(text: "}", rect: CGRect(x: 20, y: 62, width: 10, height: 18), confidence: 1)
        ]
        let code = VisionService.format(blocks: codeBlocks, mode: .codeIndent)
        let lines = code.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertFalse(lines[0].hasPrefix(" "))
        XCTAssertTrue(lines[1].hasPrefix("  "))

        let tableBlocks = [
            RecognizedTextBlock(text: "名称", rect: CGRect(x: 10, y: 10, width: 40, height: 18), confidence: 1),
            RecognizedTextBlock(text: "状态", rect: CGRect(x: 140, y: 10, width: 40, height: 18), confidence: 1),
            RecognizedTextBlock(text: "OCR", rect: CGRect(x: 10, y: 40, width: 40, height: 18), confidence: 1),
            RecognizedTextBlock(text: "完成", rect: CGRect(x: 140, y: 40, width: 40, height: 18), confidence: 1)
        ]
        let md = VisionService.format(blocks: tableBlocks, mode: .tableMarkdown)
        XCTAssertTrue(md.contains("| 名称 | 状态 |"))
        XCTAssertTrue(md.contains("| --- | --- |"))
        XCTAssertTrue(md.contains("| OCR | 完成 |"))
    }

    // MARK: - ImageDiff Tests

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

    // MARK: - FeedbackBundle Tests

    func testFeedbackBundleOnlyEmitsOptedInMetadata() throws {
        var draft = FeedbackDraft(
            title: "按钮对齐偏移",
            symptom: "暗色模式下右侧留白过宽",
            reproSteps: "1. 打开设置",
            expectedResult: "左右边距一致",
            appName: "Safari",
            appVersion: "18.0"
        )
        let minimal = draft.renderMarkdown()
        XCTAssertFalse(minimal.contains("Safari"))
        XCTAssertFalse(minimal.contains("环境信息"))
        XCTAssertTrue(minimal.contains("![问题截图](./screenshot.png)"))

        draft.includeAppName = true
        let withApp = draft.renderMarkdown()
        XCTAssertTrue(withApp.contains("来源应用"))
        XCTAssertTrue(withApp.contains("Safari"))
        XCTAssertFalse(withApp.contains("18.0"))

        let tempDir = FileManager.default.temporaryDirectory.appending(path: "capture-air-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let bundle = try FeedbackBundleExporter.exportFolder(draft: draft, pngData: Data([0x89, 0x50]), to: tempDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.imageURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.markdownURL.path))
    }

    // MARK: - LibraryStore & ImageCollage Tests (0.3)

    func testLibraryStoreHistoryOCRSearchAndStashReferenceProtection() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "capture-air-lib-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(rootDirectory: root)

        let img1 = makeTestImage(width: 120, height: 80, color: (0.2, 0.5, 0.8))
        let img2 = makeTestImage(width: 120, height: 80, color: (0.8, 0.2, 0.4))
        let a1 = try store.recordImageAsset(image: img1, kind: .screenshot, title: "设置页面", sourceApp: "Safari")
        let a2 = try store.recordImageAsset(image: img2, kind: .scrolling, title: "代码长图", sourceApp: "Xcode")
        try store.updateAssetOCR(id: a2.id, text: "func captureScrollableView()")

        // Search by OCR text.
        let foundByOCR = try store.fetchAssets(search: "captureScrollableView")
        XCTAssertEqual(foundByOCR.map(\.id), [a2.id])

        // Stash a1 so it is reference-protected when unreferenced history is cleared.
        _ = try store.stashAsset(a1, title: "收藏设置页")
        try store.clearUnreferencedHistory()

        let remaining = try store.fetchAssets()
        XCTAssertEqual(remaining.map(\.id), [a1.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.assetURL(for: a1).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.assetURL(for: a2).path))

        // Re-open store from disk to verify persistence across app restart.
        let reopened = try LibraryStore(rootDirectory: root)
        XCTAssertEqual(try reopened.fetchAssets().count, 1)
        XCTAssertEqual(try reopened.fetchStashEntries().count, 1)
    }

    func testLibraryStoreClipboardDedupAndStashBookmarkRelocation() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "capture-air-clip-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(rootDirectory: root)

        // Duplicate text should coalesce by SHA-256 hash instead of creating two rows.
        _ = try store.recordClipboardText("Hello Capture Air")
        _ = try store.recordClipboardText("Second Item")
        _ = try store.recordClipboardText("Hello Capture Air")
        let clipItems = try store.fetchClipboardEntries()
        XCTAssertEqual(clipItems.count, 2)
        XCTAssertEqual(clipItems.first?.textContent, "Hello Capture Air")

        // File bookmark stash + relocation when moved.
        let fileA = root.appending(path: "noteA.txt")
        let fileB = root.appending(path: "noteB.txt")
        try Data("alpha".utf8).write(to: fileA)
        try Data("beta".utf8).write(to: fileB)
        let entry = try store.stashFileBookmark(url: fileA)
        XCTAssertEqual(store.resolveStashFileURL(entry)?.lastPathComponent, "noteA.txt")

        try FileManager.default.removeItem(at: fileA)
        XCTAssertNil(store.resolveStashFileURL(entry))

        try store.relocateStashFile(id: entry.id, newURL: fileB)
        let refreshed = try XCTUnwrap(try store.fetchStashEntries().first(where: { $0.id == entry.id }))
        XCTAssertEqual(store.resolveStashFileURL(refreshed)?.lastPathComponent, "noteB.txt")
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

    // MARK: - MediaExporter, GIF, StepGuide & Subtitle Tests (0.4)

    func testGIFEncodingProducesValidHeaderAndScalesLongEdge() throws {
        let f1 = GIFFrame(image: makeTestImage(width: 1200, height: 600, color: (0.9, 0.2, 0.2)), timestamp: 0.0)
        let f2 = GIFFrame(image: makeTestImage(width: 1200, height: 600, color: (0.2, 0.2, 0.9)), timestamp: 0.12)
        let gif = try MediaExporter.encodeGIF(frames: [f1, f2], maxLongEdge: 640, loopCount: 0)
        let header = String(data: gif.prefix(6), encoding: .ascii)
        XCTAssertTrue(header == "GIF89a" || header == "GIF87a")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(gif as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 2)
        let firstFrame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(firstFrame.width, 640)
        XCTAssertEqual(firstFrame.height, 320)

        var storedFrames: [GIFFrameArchive.Frame]
        weak var retainedArchive: GIFFrameArchive?
        do {
            let archive = try GIFFrameArchive()
            retainedArchive = archive
            storedFrames = try [archive.store(f1.image, timestamp: f1.timestamp), archive.store(f2.image, timestamp: f2.timestamp)]
        }
        XCTAssertNotNil(retainedArchive)
        XCTAssertEqual(storedFrames[0].loadImage(maxPixelSize: 120)?.width, 120)
        let output = FileManager.default.temporaryDirectory.appending(path: "capture-air-test-\(UUID()).gif")
        defer { try? FileManager.default.removeItem(at: output) }
        try MediaExporter.exportGIF(frames: storedFrames, maxLongEdge: 480, loopCount: 0, to: output)
        try MediaExporter.exportGIF(frames: storedFrames, maxLongEdge: 640, loopCount: 0, to: output)
        let fileSource = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(fileSource), 2)
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(fileSource, 0, nil)?.width, 640)
        storedFrames.removeAll()
        XCTAssertNil(retainedArchive)
    }

    func testStepGuideExportAndSubtitleFormatters() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "capture-air-steps-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let m1 = StepMarker(timelineSeconds: 1.5, title: "打开偏好设置", note: "点击菜单栏图标")
        let m2 = StepMarker(timelineSeconds: 4.2, frameOffsetSeconds: 0.4, title: "启用剪贴板历史")
        let img = makeTestImage(width: 160, height: 90)
        let mdURL = try MediaExporter.exportStepGuide(title: "配置指南", steps: [(m1, img), (m2, img)], to: dir)
        let md = try String(contentsOf: mdURL, encoding: .utf8)
        XCTAssertTrue(md.contains("# 配置指南"))
        XCTAssertTrue(md.contains("![步骤 1](./step-01.png)"))
        XCTAssertTrue(md.contains("![步骤 2](./step-02.png)"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appending(path: "step-01.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appending(path: "step-02.png").path))

        let segs = [
            TranscriptSegment(startSeconds: 1.25, endSeconds: 4.5, text: "打开拾屏开始录制"),
            TranscriptSegment(startSeconds: 5.0, endSeconds: 8.125, text: "点击完成导出视频")
        ]
        let srt = MediaExporter.formatSRT(segs)
        XCTAssertTrue(srt.contains("00:00:01,250 --> 00:00:04,500"))
        XCTAssertTrue(srt.contains("00:00:05,000 --> 00:00:08,125"))

        let txt = MediaExporter.formatTXT(segs)
        XCTAssertTrue(txt.contains("[00:01] 打开拾屏开始录制"))

        let json = try MediaExporter.formatJSON(segs)
        let decoded = try JSONDecoder().decode([TranscriptSegment].self, from: json)
        XCTAssertEqual(decoded.count, 2)
    }

    func testLibraryStoreRecordsVideoAssetCopy() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "capture-air-vid-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(rootDirectory: root)
        let dummyMP4 = root.appending(path: "temp.mp4")
        try Data([0x00, 0x00, 0x00, 0x18]).write(to: dummyMP4)
        let thumb = makeTestImage(width: 160, height: 90)
        let asset = try store.recordVideoAsset(
            sourceURL: dummyMP4, title: "演示录屏", width: 1280, height: 720,
            durationSeconds: 12.5, sourceApp: "Safari", thumbnailImage: thumb
        )
        XCTAssertEqual(asset.kind, .recording)
        XCTAssertEqual(asset.durationSeconds, 12.5, accuracy: 0.01)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.assetURL(for: asset).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.thumbnailURL(for: asset.id).path))
    }

    // MARK: - AIService & SuperAction Tests (0.5)

    func testAIServiceSanitizeImageAndSSEParserAndHTTPSValidation() throws {
        let large = makeTestImage(width: 2400, height: 1200, color: (0.1, 0.3, 0.7))
        let payload = try AIServiceClient.sanitizeImageForUpload(large, maxLongEdge: 1200)
        XCTAssertEqual(payload.width, 1200)
        XCTAssertEqual(payload.height, 600)
        XCTAssertEqual(Array(payload.jpegData.prefix(2)), [0xFF, 0xD8])
        XCTAssertTrue(payload.base64DataURL.hasPrefix("data:image/jpeg;base64,"))

        let delta = AIServiceClient.extractStreamDelta(from: #"{"choices":[{"delta":{"content":"你好拾屏"}}]}"#)
        XCTAssertEqual(delta, "你好拾屏")

        XCTAssertTrue(AIProviderConfig(endpointURL: "https://api.openai.com/v1/chat/completions").isValidHTTPS)
        XCTAssertTrue(AIProviderConfig(endpointURL: "http://localhost:11434/v1/chat/completions").isValidHTTPS)
        XCTAssertFalse(AIProviderConfig(endpointURL: "http://evil.example.com/v1/chat").isValidHTTPS)
    }

    @MainActor
    func testSuperActionValidationAndIdempotentRetry() async throws {
        // Invalid workflow: copyText cannot accept image directly without OCR first.
        let invalid = SuperActionWorkflow(name: "Bad", inputType: .image, steps: [.copyText])
        XCTAssertFalse(invalid.isValid)
        XCTAssertFalse(invalid.validationErrors().isEmpty)

        // Valid workflow: saveImage -> copyImage (simulate transient copy failure on 1st run, retry skips save!).
        let wf = SuperActionWorkflow(name: "SaveThenCopy", inputType: .image, steps: [.saveImage, .copyImage])
        XCTAssertTrue(wf.isValid)

        let doc = ImageDocument(sourceImage: makeTestImage(width: 100, height: 60))
        let ctx = SuperActionRunContext()
        var saveCount = 0
        var shouldFailCopy = true

        let callbacks = SuperActionCallbacks(
            copyImage: { _ in
                if shouldFailCopy { throw CaptureError.unableToCopy }
            },
            copyText: { _ in },
            saveImage: { _, _ in
                saveCount += 1
                return URL(fileURLWithPath: "/tmp/capture-air-test-\(saveCount).png")
            },
            pinImage: { _, _ in },
            stashImage: { _, _ in },
            openInAI: { _, _, _ in }
        )

        let firstRun = await SuperActionRunner.execute(workflow: wf, document: doc, context: ctx, callbacks: callbacks) { _ in }
        XCTAssertEqual(saveCount, 1)
        if case .failed = firstRun[1].status {} else { XCTFail("Expected copy step to fail on first run") }

        // Retry with same RunContext: save step MUST be skipped so no duplicate file is written!
        shouldFailCopy = false
        let retryRun = await SuperActionRunner.execute(workflow: wf, document: doc, context: ctx, callbacks: callbacks) { _ in }
        XCTAssertEqual(saveCount, 1)
        if case .skipped = retryRun[0].status {} else { XCTFail("Expected save step to be skipped on idempotent retry") }
        if case .succeeded = retryRun[1].status {} else { XCTFail("Expected copy step to succeed on retry") }
    }

    func testDualTrackSystemAndMonoMicAudioMixesIntoSingleUniversalStereoTrack() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "capture-air-audiomix-test-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let segURL = dir.appending(path: "dual-track-seg.mp4")
        let mixedURL = dir.appending(path: "mixed-out.mp4")

        // Create a real MP4 segment with 1 H.264 video track + 2 audio tracks:
        // Track 1: 2-channel 48 kHz system audio
        // Track 2: 1-channel 44.1 kHz mono mic audio (verifies mono->stereo AAC channel layout conversion)
        let writer = try AVAssetWriter(outputURL: segURL, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 160,
            AVVideoHeightKey: 120
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 160,
                kCVPixelBufferHeightKey as String: 120
            ]
        )
        let audioSettings = MediaExporter.stereoAACAudioSettings(bitrate: 128_000)
        let sysInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        let micInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        XCTAssertTrue(writer.canAdd(videoInput))
        XCTAssertTrue(writer.canAdd(sysInput))
        XCTAssertTrue(writer.canAdd(micInput))
        writer.add(videoInput)
        writer.add(sysInput)
        writer.add(micInput)

        XCTAssertTrue(writer.startWriting(), "AVAssetWriter failed to start: \(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)

        // Append 10 video frames (0.5s at 20 fps)
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 160, 120, kCVPixelFormatType_32BGRA, nil, &pb)
        let pixelBuffer = try XCTUnwrap(pb)
        for frame in 0..<10 {
            while !videoInput.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            let pts = CMTime(value: CMTimeValue(frame), timescale: 20)
            XCTAssertTrue(adaptor.append(pixelBuffer, withPresentationTime: pts))
        }
        videoInput.markAsFinished()

        // Helper to synthesize PCM CMSampleBuffer
        func makePCMBuffer(sampleRate: Double, channels: UInt32, frameCount: Int, frequency: Double) throws -> CMSampleBuffer {
            var asbd = AudioStreamBasicDescription(
                mSampleRate: sampleRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 4 * channels,
                mFramesPerPacket: 1,
                mBytesPerFrame: 4 * channels,
                mChannelsPerFrame: channels,
                mBitsPerChannel: 32,
                mReserved: 0
            )
            var formatDesc: CMAudioFormatDescription?
            let status = CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0, layout: nil,
                magicCookieSize: 0, magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &formatDesc
            )
            XCTAssertEqual(status, noErr)
            let desc = try XCTUnwrap(formatDesc)

            let totalFloats = frameCount * Int(channels)
            var samples = [Float](repeating: 0, count: totalFloats)
            for i in 0..<frameCount {
                let v = Float(sin(2.0 * Double.pi * frequency * Double(i) / sampleRate) * 0.25)
                for c in 0..<Int(channels) {
                    samples[i * Int(channels) + c] = v
                }
            }
            let byteCount = totalFloats * MemoryLayout<Float>.size
            var blockBuf: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: byteCount,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: byteCount,
                flags: 0,
                blockBufferOut: &blockBuf
            )
            let bb = try XCTUnwrap(blockBuf)
            samples.withUnsafeBytes { raw in
                _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: bb, offsetIntoDestination: 0, dataLength: byteCount)
            }
            var timing = CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
                presentationTimeStamp: .zero,
                decodeTimeStamp: .invalid
            )
            var sbuf: CMSampleBuffer?
            CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault,
                dataBuffer: bb,
                formatDescription: desc,
                sampleCount: frameCount,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleSizeEntryCount: 0,
                sampleSizeArray: nil,
                sampleBufferOut: &sbuf
            )
            return try XCTUnwrap(sbuf)
        }

        let sysBuf = try makePCMBuffer(sampleRate: 48_000, channels: 2, frameCount: 24_000, frequency: 440)
        while !sysInput.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(sysInput.append(sysBuf), "Failed to append stereo system audio: \(String(describing: writer.error))")
        sysInput.markAsFinished()

        let micBuf = try makePCMBuffer(sampleRate: 44_100, channels: 1, frameCount: 22_050, frequency: 880)
        while !micInput.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(micInput.append(micBuf), "Failed to append mono mic audio: \(String(describing: writer.error))")
        micInput.markAsFinished()

        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "Segment writer status: \(writer.status.rawValue), error: \(String(describing: writer.error))")

        let segAsset = AVURLAsset(url: segURL)
        let segAudioTracks = try await segAsset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(segAudioTracks.count, 2, "Segment should contain both system and mic audio tracks")

        // Stitch & mix via MediaExporter: dual-track segment MUST be mixed down into 1 universal audio track!
        let finalURL = try await MediaExporter.stitchSegments([segURL], to: mixedURL)
        let finalAsset = AVURLAsset(url: finalURL)
        let finalVideoTracks = try await finalAsset.loadTracks(withMediaType: .video)
        let finalAudioTracks = try await finalAsset.loadTracks(withMediaType: .audio)
        let finalDuration = try await finalAsset.load(.duration)

        XCTAssertEqual(finalVideoTracks.count, 1)
        XCTAssertEqual(finalAudioTracks.count, 1, "Mixed output must have 1 universal stereo audio track")
        XCTAssertGreaterThan(CMTimeGetSeconds(finalDuration), 0.35)
    }

    func testLanguageDetectorHandlesChineseEnglishMixedAndNonTranslatableLines() {
        XCTAssertEqual(LanguageDetector.detectLanguageIdentifier(for: "拾屏是一款轻盈的截图工具"), "zh-Hans")
        XCTAssertEqual(LanguageDetector.detectLanguageIdentifier(for: "Hello macOS screenshot tool"), "en-US")
        XCTAssertEqual(LanguageDetector.detectLanguageIdentifier(for: "こんにちは世界"), "ja-JP")
        XCTAssertEqual(LanguageDetector.detectLanguageIdentifier(for: "안녕하세요 세계"), "ko-KR")
        // Mixed Chinese + English UI text targeting English must pick zh-Hans so Chinese gets translated.
        XCTAssertEqual(
            LanguageDetector.detectLanguageIdentifier(for: "点击 NSView acceptsFirstMouse 开启首击响应", targetIdentifier: "en-US"),
            "zh-Hans"
        )
        // Mixed text mostly English targeting Simplified Chinese picks en-US.
        XCTAssertEqual(
            LanguageDetector.detectLanguageIdentifier(for: "Error: unable to connect to server 失败", targetIdentifier: "zh-Hans"),
            "en-US"
        )
        // Pure digits/symbols return nil and are marked non-translatable.
        XCTAssertNil(LanguageDetector.detectLanguageIdentifier(for: "2026-12-04 18:05:00"))
        XCTAssertFalse(LanguageDetector.containsTranslatableText("12345 - 67890"))
        XCTAssertTrue(LanguageDetector.containsTranslatableText("Hello 123"))
    }

    func testClipboardPinningEditingProtectionAndSmartTextTransforms() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "capture-air-clip-pin-test-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try LibraryStore(rootDirectory: dir)
        let first = try store.recordClipboardText("older pinned snippet")
        let second = try store.recordClipboardText("newer transient snippet")

        // Pin the older snippet: it must float above the newer snippet.
        try store.setClipboardPinned(id: first.id, pinned: true)
        var fetched = try store.fetchClipboardEntries()
        XCTAssertEqual(fetched.count, 2)
        XCTAssertEqual(fetched[0].id, first.id)
        XCTAssertTrue(fetched[0].isPinned)
        XCTAssertEqual(fetched[1].id, second.id)

        // Edit the pinned snippet text in place.
        try store.updateClipboardText(id: first.id, text: "edited pinned snippet")
        fetched = try store.fetchClipboardEntries()
        XCTAssertEqual(fetched[0].textContent, "edited pinned snippet")
        XCTAssertTrue(fetched[0].isPinned)

        // Clearing unpinned clipboard history MUST preserve pinned entries.
        try store.clearClipboard(includePinned: false)
        fetched = try store.fetchClipboardEntries()
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched[0].id, first.id)

        // Smart text transforms
        XCTAssertEqual(
            ClipboardTextTransform.collapseLineBreaks("line one\n  line two  \n\nline three"),
            "line one line two line three"
        )
        let pretty = ClipboardTextTransform.prettyPrintedJSON(#"{"b":2,"a":1}"#)
        XCTAssertNotNil(pretty)
        XCTAssertTrue(pretty?.contains("\n") == true)
        XCTAssertNil(ClipboardTextTransform.prettyPrintedJSON("plain text"))
        XCTAssertEqual(ClipboardTextTransform.detectedWebURL("https://github.com/Maolipeng/capture-air")?.host, "github.com")
        XCTAssertNil(ClipboardTextTransform.detectedWebURL("not a url https://example.com"))
    }

    func testPreviewZoomCalculatorAutoFitRegularTallAndSmallImages() {
        let viewport = CGSize(width: 872, height: 676)

        // 1. Regular wide Retina screenshot -> fitWindow, scaled below 1.0 so zero scrollbars.
        let wideMode = PreviewZoomCalculator.recommendedInitialMode(
            imagePixelSize: CGSize(width: 2560, height: 1440),
            sourceScale: 2.0,
            viewportSize: viewport
        )
        XCTAssertEqual(wideMode, .fitWindow)
        let wideZoom = PreviewZoomCalculator.resolvedZoom(
            mode: wideMode,
            imagePixelSize: CGSize(width: 2560, height: 1440),
            sourceScale: 2.0,
            viewportSize: viewport
        )
        XCTAssertGreaterThan(wideZoom, 0.55)
        XCTAssertLessThan(wideZoom, 0.70)

        // 2. Small dialog screenshot -> fitWindow caps at 1.0 (never blurry upscaling).
        let smallZoom = PreviewZoomCalculator.resolvedZoom(
            mode: .fitWindow,
            imagePixelSize: CGSize(width: 500, height: 320),
            sourceScale: 2.0,
            viewportSize: viewport
        )
        XCTAssertEqual(smallZoom, 1.0, accuracy: 0.001)

        // 3. Very tall scrolling screenshot -> fitWidth so text remains readable with no horizontal clipping.
        let tallMode = PreviewZoomCalculator.recommendedInitialMode(
            imagePixelSize: CGSize(width: 1710, height: 5600),
            sourceScale: 2.0,
            viewportSize: viewport
        )
        XCTAssertEqual(tallMode, .fitWidth)
        let tallZoom = PreviewZoomCalculator.resolvedZoom(
            mode: tallMode,
            imagePixelSize: CGSize(width: 1710, height: 5600),
            sourceScale: 2.0,
            viewportSize: viewport
        )
        XCTAssertGreaterThan(tallZoom, 0.90)
        XCTAssertLessThanOrEqual(tallZoom, 1.0)

        // 4. Stepped zoom moves smoothly across stops.
        XCTAssertEqual(PreviewZoomCalculator.steppedZoom(from: 1.0, zoomingIn: true), 1.25, accuracy: 0.001)
        XCTAssertEqual(PreviewZoomCalculator.steppedZoom(from: 1.0, zoomingIn: false), 0.75, accuracy: 0.001)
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

    @MainActor
    func testSuperActionStepReorderingPerStepValidationAndSequentialExecution() async throws {
        var wf = SuperActionWorkflow(
            name: "测试流",
            inputType: .image,
            steps: [
                .beautify(BeautifyStyle(enabled: true, padding: 24, cornerRadius: 10, shadowRadius: 8, background: .ocean)),
                .watermark(WatermarkStyle(enabled: true, text: "CUSTOM", opacity: 0.5, tiled: false, colorMode: .auto)),
                .ocr(.tableMarkdown),
                .copyText
            ]
        )
        XCTAssertTrue(wf.isValid)
        XCTAssertEqual(wf.stepValidationErrors().count, 0)

        // Move watermark before beautify -> still valid and increments version.
        let vBefore = wf.version
        wf.moveStep(from: 1, to: 0)
        XCTAssertEqual(wf.version, vBefore + 1)
        if case .watermark(let wm) = wf.steps[0] {
            XCTAssertEqual(wm.text, "CUSTOM")
        } else {
            XCTFail("Expected watermark at index 0 after moveStep")
        }
        XCTAssertTrue(wf.isValid)

        // Move beautify after OCR -> step index 3 (beautify) should report a per-step validation error.
        wf.moveStep(from: 1, to: 3)
        XCTAssertFalse(wf.isValid)
        XCTAssertNotNil(wf.stepValidationErrors()[3])

        // Verify sequential execution order actually honors watermark -> beautify vs beautify -> watermark.
        let src = try makeSolidImage(width: 240, height: 160, r: 1, g: 1, b: 1)
        let doc = ImageDocument(sourceImage: src, sourceScale: 1.0)
        let beautify = BeautifyStyle(enabled: true, padding: 40, cornerRadius: 0, shadowRadius: 0, background: .sunset)
        let watermark = WatermarkStyle(enabled: true, text: "WM", opacity: 0.6, tiled: false, colorMode: .dark)

        var outA: CGImage?
        var outB: CGImage?
        let wfA = SuperActionWorkflow(name: "A", steps: [.watermark(watermark), .beautify(beautify), .copyImage])
        let wfB = SuperActionWorkflow(name: "B", steps: [.beautify(beautify), .watermark(watermark), .copyImage])
        let cbA = SuperActionCallbacks(
            copyImage: { outA = $0 }, copyText: { _ in },
            saveImage: { _, _ in URL(fileURLWithPath: "/tmp/a.png") },
            pinImage: { _, _ in }, stashImage: { _, _ in }, openInAI: { _, _, _ in }
        )
        let cbB = SuperActionCallbacks(
            copyImage: { outB = $0 }, copyText: { _ in },
            saveImage: { _, _ in URL(fileURLWithPath: "/tmp/b.png") },
            pinImage: { _, _ in }, stashImage: { _, _ in }, openInAI: { _, _, _ in }
        )

        _ = await SuperActionRunner.execute(workflow: wfA, document: doc, context: SuperActionRunContext(), callbacks: cbA) { _ in }
        _ = await SuperActionRunner.execute(workflow: wfB, document: doc, context: SuperActionRunContext(), callbacks: cbB) { _ in }

        let imgA = try XCTUnwrap(outA)
        let imgB = try XCTUnwrap(outB)
        XCTAssertEqual(imgA.width, imgB.width)
        XCTAssertEqual(imgA.height, imgB.height)
        let orderDiff = try ImageDiff.compare(baseline: imgA, current: imgB, tolerance: 5)
        XCTAssertGreaterThan(orderDiff.changedPixels, 20, "Reordering watermark and beautify must produce distinct rendered outputs")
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

    func testProjectKitLifecycleReplacementReorderAndHistoryProtection() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "capture-air-kit-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(rootDirectory: root, reconcileOnInit: false)

        let kit = try store.createProjectKit(name: "登录页改版")
        let img1 = try makeSolidImage(width: 120, height: 80, r: 0.2, g: 0.4, b: 0.8)
        let img1Edited = try makeSolidImage(width: 120, height: 80, r: 0.9, g: 0.2, b: 0.2)
        let img2 = try makeSolidImage(width: 100, height: 100, r: 0.2, g: 0.8, b: 0.4)

        let a1 = try store.recordImageAsset(image: img1, kind: .screenshot, title: "raw-1", sourceApp: "Safari")
        let a1Edited = try store.recordImageAsset(image: img1Edited, kind: .screenshot, title: "edited-1", sourceApp: "Safari")
        let a2 = try store.recordImageAsset(image: img2, kind: .scrolling, title: "scroll-2", sourceApp: "Chrome")
        let unreferenced = try store.recordImageAsset(image: img2, kind: .screenshot, title: "ephemeral", sourceApp: "Finder")

        let item1 = try store.addAssetToProjectKit(kitID: kit.id, assetID: a1.id, label: "首页导航")
        let item2 = try store.addAssetToProjectKit(kitID: kit.id, assetID: a2.id, label: "长图详情")

        // Replacing raw capture with edited version keeps the same slot, sortOrder, and label.
        let replaced = try store.addAssetToProjectKit(kitID: kit.id, assetID: a1Edited.id, replacingAssetID: a1.id)
        XCTAssertEqual(replaced.id, item1.id)
        XCTAssertEqual(replaced.assetID, a1Edited.id)
        XCTAssertEqual(replaced.label, "首页导航")

        // Reorder item2 before item1.
        try store.reorderProjectKitItems(kitID: kit.id, orderedItemIDs: [item2.id, item1.id])
        let ordered = try store.fetchProjectKitItems(kitID: kit.id)
        XCTAssertEqual(ordered.map(\.id), [item2.id, item1.id])
        XCTAssertEqual(ordered[0].sortOrder, 1)
        XCTAssertEqual(ordered[1].sortOrder, 2)

        // Clear unreferenced history: kit-referenced assets must survive, while unreferenced ones are removed.
        try store.clearUnreferencedHistory()
        XCTAssertNotNil(try store.fetchAsset(id: a1Edited.id))
        XCTAssertNotNil(try store.fetchAsset(id: a2.id))
        XCTAssertNil(try store.fetchAsset(id: unreferenced.id))

        let refreshedKit = try XCTUnwrap(try store.fetchProjectKit(id: kit.id))
        XCTAssertEqual(refreshedKit.itemCount, 2)
        XCTAssertGreaterThan(refreshedKit.totalBytes, 0)
    }

    func testProjectKitExporterNamingFolderMarkdownAndZip() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "capture-air-kit-exp-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(rootDirectory: root, reconcileOnInit: false)

        var kit = try store.createProjectKit(name: "登录/注册:改版")
        let img = try makeSolidImage(width: 80, height: 60, r: 0.1, g: 0.5, b: 0.9)
        let imgAsset = try store.recordImageAsset(image: img, kind: .screenshot, title: "s1", sourceApp: "Safari")
        let fakeVideoURL = root.appending(path: "demo.mp4")
        try Data("fake-mp4-bytes".utf8).write(to: fakeVideoURL)
        let vidAsset = try store.recordVideoAsset(sourceURL: fakeVideoURL, title: "v1", width: 640, height: 480, durationSeconds: 12, sourceApp: "Chrome")

        _ = try store.addAssetToProjectKit(kitID: kit.id, assetID: imgAsset.id, label: "首页*入口", note: "右上角按钮位置已调整")
        _ = try store.addAssetToProjectKit(kitID: kit.id, assetID: vidAsset.id, label: "", note: "完整演示流程")
        let items = try store.fetchProjectKitItems(kitID: kit.id)

        // Default preset (.orderedProject) sanitizes illegal characters and uses kind+app fallback when label is empty.
        let name1 = ProjectKitExporter.formatFilename(kit: kit, item: items[0], position: 1, totalCount: items.count)
        let name2 = ProjectKitExporter.formatFilename(kit: kit, item: items[1], position: 2, totalCount: items.count)
        XCTAssertEqual(name1, "01_登录-注册-改版_首页-入口.png")
        XCTAssertEqual(name2, "02_登录-注册-改版_录屏_Chrome.mp4")

        // Compact dash preset omits trailing separator cleanly when label is empty.
        kit.namingPreset = .compactDash
        let compact2 = ProjectKitExporter.formatFilename(kit: kit, item: items[1], position: 2, totalCount: items.count)
        XCTAssertEqual(compact2, "登录-注册-改版-02.mp4")

        // Grouped folder export + Markdown manifest
        kit.namingPreset = .orderedProject
        let exportDir = root.appending(path: "ExportedKit", directoryHint: .isDirectory)
        let entries = try ProjectKitExporter.exportFolder(
            kit: kit, items: items, store: store, to: exportDir,
            layout: .groupedByMedia, includeMarkdownManifest: true
        )
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].relativePath, "images/01_登录-注册-改版_首页-入口.png")
        XCTAssertEqual(entries[1].relativePath, "videos/02_登录-注册-改版_录屏_Chrome.mp4")
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportDir.appending(path: entries[0].relativePath).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportDir.appending(path: entries[1].relativePath).path))

        let readme = try String(contentsOf: exportDir.appending(path: "README.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains("右上角按钮位置已调整"))
        XCTAssertTrue(readme.contains("images/01_"))
        XCTAssertTrue(readme.contains("videos/02_"))

        // ZIP export produces a non-empty valid PK zip archive
        let zipURL = root.appending(path: "KitBundle.zip")
        _ = try ProjectKitExporter.exportZip(kit: kit, items: items, store: store, to: zipURL, layout: .flat, includeMarkdownManifest: true)
        let zipData = try Data(contentsOf: zipURL)
        XCTAssertGreaterThan(zipData.count, 100)
        XCTAssertEqual(Array(zipData.prefix(2)), [0x50, 0x4B]) // "PK"
    }

    @MainActor
    func testSixteenAnnotationToolsRenderCapabilitiesAndTranslation() throws {
        XCTAssertEqual(AnnotationTool.allCases.count, 16)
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

    func testDesktopIconHideStatePreservesUserHiddenPreferenceAndRestoresCleanly() {
        // Case 1: User already has desktop icons hidden (CreateDesktop = false) -> app must NOT claim ownership or unhide later.
        let initial = DesktopIconHideState()
        let alreadyHidden = initial.requestingHide(currentFinderCreateDesktop: false)
        XCTAssertEqual(alreadyHidden.finderAction, .noOp)
        XCTAssertFalse(alreadyHidden.nextState.hiddenByApp)
        XCTAssertEqual(alreadyHidden.nextState.requestingRestore().finderAction, .noOp)

        // Case 2: Default macOS state (CreateDesktop unset / nil) -> hides, then removes override cleanly on restore.
        let hideDefault = initial.requestingHide(currentFinderCreateDesktop: nil)
        XCTAssertEqual(hideDefault.finderAction, .setCreateDesktop(false))
        XCTAssertTrue(hideDefault.nextState.hiddenByApp)
        let restoreDefault = hideDefault.nextState.requestingRestore()
        XCTAssertEqual(restoreDefault.finderAction, .removeCreateDesktopOverride)
        XCTAssertFalse(restoreDefault.nextState.hiddenByApp)

        // Case 3: Explicit true -> hides, then restores explicit true.
        let hideExplicit = initial.requestingHide(currentFinderCreateDesktop: true)
        XCTAssertEqual(hideExplicit.finderAction, .setCreateDesktop(false))
        let restoreExplicit = hideExplicit.nextState.requestingRestore()
        XCTAssertEqual(restoreExplicit.finderAction, .setCreateDesktop(true))
        XCTAssertFalse(restoreExplicit.nextState.hiddenByApp)
    }

    func testQuickOverlayStackPolicyBoundsCapacityAndEvictsOldest() {
        var policy = QuickOverlayStackPolicy<String>(maxCount: 4)
        XCTAssertEqual(policy.push("a"), [])
        XCTAssertEqual(policy.push("b"), [])
        XCTAssertEqual(policy.push("c"), [])
        XCTAssertEqual(policy.push("d"), [])
        XCTAssertEqual(policy.ids, ["d", "c", "b", "a"])

        // 5th capture pushes to top and evicts oldest ("a")
        let evicted = policy.push("e")
        XCTAssertEqual(evicted, ["a"])
        XCTAssertEqual(policy.ids, ["e", "d", "c", "b"])

        // Dismiss specific card in middle
        XCTAssertTrue(policy.remove("c"))
        XCTAssertEqual(policy.ids, ["e", "d", "b"])

        policy.removeAll()
        XCTAssertTrue(policy.ids.isEmpty)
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

    func testKeystrokeFormatterPrivacyFilterAndModifierOrdering() {
        // Plain typing (passwords / chat) must NEVER be emitted!
        XCTAssertNil(KeystrokeFormatter.formatTokens(keyCode: 0, charactersIgnoringModifiers: "a", modifiers: []))
        XCTAssertNil(KeystrokeFormatter.formatTokens(keyCode: 0, charactersIgnoringModifiers: "A", modifiers: [.shift]))

        // Modifier shortcut combos emit crisp macOS keycap order: ⌃ ⌥ ⇧ ⌘ Key
        XCTAssertEqual(
            KeystrokeFormatter.formatTokens(keyCode: 8, charactersIgnoringModifiers: "c", modifiers: [.command]),
            ["⌘", "C"]
        )
        XCTAssertEqual(
            KeystrokeFormatter.formatTokens(keyCode: 0, charactersIgnoringModifiers: "a", modifiers: [.option, .shift]),
            ["⌥", "⇧", "A"]
        )
        XCTAssertEqual(
            KeystrokeFormatter.formatTokens(keyCode: 53, charactersIgnoringModifiers: nil, modifiers: []),
            ["Esc"]
        )
    }

    func testVideoTimelineSlicerMergesMidClipCutsAndRemapsClickEvents() {
        let cuts = [
            VideoCutRange(startSeconds: 3.0, endSeconds: 5.0),
            VideoCutRange(startSeconds: 4.5, endSeconds: 6.0), // overlaps previous -> merged to [3.0, 6.0]
            VideoCutRange(startSeconds: 8.0, endSeconds: 9.0)
        ]
        let kept = VideoTimelineSlicer.keptSegments(trimStart: 1.0, trimEnd: 11.0, cutRanges: cuts)
        XCTAssertEqual(kept.count, 3)
        XCTAssertEqual(kept[0].lowerBound, 1.0, accuracy: 0.001)
        XCTAssertEqual(kept[0].upperBound, 3.0, accuracy: 0.001)
        XCTAssertEqual(kept[1].lowerBound, 6.0, accuracy: 0.001)
        XCTAssertEqual(kept[1].upperBound, 8.0, accuracy: 0.001)
        XCTAssertEqual(kept[2].lowerBound, 9.0, accuracy: 0.001)
        XCTAssertEqual(kept[2].upperBound, 11.0, accuracy: 0.001)

        let clicks = [
            RecordedClickEvent(timestamp: 0.5, normalizedX: 0.1, normalizedY: 0.1),  // trimmed out
            RecordedClickEvent(timestamp: 2.0, normalizedX: 0.3, normalizedY: 0.4),  // maps to 1.0s
            RecordedClickEvent(timestamp: 4.0, normalizedX: 0.5, normalizedY: 0.5),  // inside cut [3,6] -> dropped
            RecordedClickEvent(timestamp: 7.0, normalizedX: 0.7, normalizedY: 0.2),  // maps to 2.0 + 1.0 = 3.0s
            RecordedClickEvent(timestamp: 10.5, normalizedX: 0.8, normalizedY: 0.9)  // maps to 2.0 + 2.0 + 1.5 = 5.5s
        ]
        let remapped = VideoTimelineSlicer.remapClickEvents(clicks, keptSegments: kept)
        XCTAssertEqual(remapped.count, 3)
        XCTAssertEqual(remapped[0].timestamp, 1.0, accuracy: 0.001)
        XCTAssertEqual(remapped[1].timestamp, 3.0, accuracy: 0.001)
        XCTAssertEqual(remapped[2].timestamp, 5.5, accuracy: 0.001)
        XCTAssertEqual(remapped[2].normalizedX, 0.8, accuracy: 0.001)
    }

    func testVideoZoomCurveSmoothlyZoomsAroundClicksAndReturnsNeutral() {
        let clicks = [RecordedClickEvent(timestamp: 4.0, normalizedX: 0.25, normalizedY: 0.75)]
        // Far before click -> neutral 1.0
        let before = VideoZoomCurve.evaluate(at: 1.0, clicks: clicks, maxScale: 1.65)
        XCTAssertEqual(before.scale, 1.0, accuracy: 0.001)

        // At click peak -> reaches maxScale centered on click
        let atClick = VideoZoomCurve.evaluate(at: 4.3, clicks: clicks, maxScale: 1.65)
        XCTAssertEqual(atClick.scale, 1.65, accuracy: 0.01)
        XCTAssertEqual(atClick.centerX, 0.25, accuracy: 0.01)
        XCTAssertEqual(atClick.centerY, 0.75, accuracy: 0.01)

        // Mid-ramp-in -> strictly between 1.0 and 1.65
        let rampIn = VideoZoomCurve.evaluate(at: 4.0, clicks: clicks, maxScale: 1.65)
        XCTAssertGreaterThan(rampIn.scale, 1.0)
        XCTAssertLessThan(rampIn.scale, 1.65)

        // Far after click -> back to neutral 1.0
        let after = VideoZoomCurve.evaluate(at: 8.0, clicks: clicks, maxScale: 1.65)
        XCTAssertEqual(after.scale, 1.0, accuracy: 0.001)

        // Disabled click must NOT trigger zoom; customScale + holdDuration override global defaults.
        let editedClicks = [
            RecordedClickEvent(timestamp: 2.0, normalizedX: 0.2, normalizedY: 0.2, isEnabled: false),
            RecordedClickEvent(timestamp: 6.0, normalizedX: 0.8, normalizedY: 0.3, isEnabled: true, customScale: 2.1, holdDuration: 2.0)
        ]
        XCTAssertEqual(VideoZoomCurve.evaluate(at: 2.3, clicks: editedClicks, maxScale: 1.65).scale, 1.0, accuracy: 0.001)
        let customPeak = VideoZoomCurve.evaluate(at: 7.5, clicks: editedClicks, maxScale: 1.65)
        XCTAssertEqual(customPeak.scale, 2.1, accuracy: 0.01)
        XCTAssertEqual(customPeak.centerX, 0.8, accuracy: 0.01)
    }

    func testMakeDemoVideoCompositionReturnsNilWhenDisabledAndExportsBeautifiedAutoZoomMP4() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appending(path: "capture-air-demo-vid-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let srcURL = tmpDir.appending(path: "src.mp4")
        let outURL = tmpDir.appending(path: "demo.mp4")

        // Write a tiny 6-frame 320x240 H.264 MP4 clip.
        let writer = try AVAssetWriter(outputURL: srcURL, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320,
            AVVideoHeightKey: 240
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 320,
                kCVPixelBufferHeightKey as String: 240
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frameIdx in 0..<6 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 320, 240, kCVPixelFormatType_32BGRA, nil, &pb)
            let buf = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(buf, [])
            if let base = CVPixelBufferGetBaseAddress(buf) {
                memset(base, 0x80, CVPixelBufferGetBytesPerRow(buf) * 240)
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(frameIdx * 2), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)

        let asset = AVURLAsset(url: srcURL)
        let preview = try await MediaExporter.extractCrispFrame(
            from: srcURL, around: 0.13, maximumSize: CGSize(width: 80, height: 80)
        )
        XCTAssertEqual(preview.width, 80)
        let guideFolder = tmpDir.appending(path: "steps", directoryHint: .isDirectory)
        let guide = try await MediaExporter.exportStepGuide(
            title: "Demo", markers: [StepMarker(timelineSeconds: 0.13, title: "First step")],
            videoURL: srcURL, to: guideFolder
        )
        XCTAssertTrue(try String(contentsOf: guide, encoding: .utf8).contains("First step"))
        let guideSource = try XCTUnwrap(CGImageSourceCreateWithURL(guideFolder.appending(path: "step-01.png") as CFURL, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(guideSource, 0, nil)?.width, 320)
        let disabled = MediaExporter.makeDemoVideoComposition(
            for: asset,
            naturalSize: CGSize(width: 320, height: 240),
            clicks: [],
            autoZoomEnabled: false,
            autoZoomScale: 1.65,
            beautifyEnabled: false,
            beautifyBackground: .ocean
        )
        XCTAssertNil(disabled)

        let clicks = [RecordedClickEvent(timestamp: 0.15, normalizedX: 0.4, normalizedY: 0.5)]
        let beautified = MediaExporter.makeDemoVideoComposition(
            for: asset,
            naturalSize: CGSize(width: 320, height: 240),
            clicks: clicks,
            autoZoomEnabled: true,
            autoZoomScale: 1.65,
            beautifyEnabled: true,
            beautifyBackground: .sunset
        )
        let comp = try XCTUnwrap(beautified)
        XCTAssertGreaterThan(comp.renderSize.width, 320)
        XCTAssertGreaterThan(comp.renderSize.height, 240)
        XCTAssertEqual(Int(comp.renderSize.width) % 2, 0)
        XCTAssertEqual(Int(comp.renderSize.height) % 2, 0)

        // End-to-end GPU demo export check
        let opts = VideoDemoRenderOptions(
            trimStart: 0,
            trimEnd: 0.4,
            cutRanges: [],
            clickEvents: clicks,
            autoZoomEnabled: true,
            autoZoomScale: 1.65,
            beautifyEnabled: true,
            beautifyBackground: .sunset
        )
        let exported = try await MediaExporter.exportDemoVideo(sourceURL: srcURL, options: opts, to: outURL)
        let outAsset = AVURLAsset(url: exported)
        let outTracks = try await outAsset.loadTracks(withMediaType: .video)
        XCTAssertEqual(outTracks.count, 1)
        let outSize = try await outTracks[0].load(.naturalSize)
        XCTAssertEqual(outSize.width, comp.renderSize.width, accuracy: 2)
        XCTAssertEqual(outSize.height, comp.renderSize.height, accuracy: 2)
    }

    func testLibraryStoreNonDestructiveEditableDocumentRoundTripAndCleanup() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "capture-air-editable-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(rootDirectory: root, reconcileOnInit: false)

        let fullImg = try makeTwoToneImage(width: 400, height: 300)
        var doc = ImageDocument(
            sourceImage: fullImg,
            sourceScale: 2.0,
            sourceAppName: "Xcode",
            cropRect: CGRect(x: 100, y: 50, width: 200, height: 150)
        )
        doc.appendLayer(AnnotationLayer(
            shape: .arrow(start: CGPoint(x: 120, y: 80), tip: CGPoint(x: 240, y: 140)),
            color: .red,
            strokeWidth: 6
        ))
        doc.mutate { $0.beautify.enabled = true; $0.beautify.background = .sunset }
        XCTAssertTrue(doc.hasNonDestructiveEdits)

        let flat = try makeSolidImage(width: 200, height: 150, r: 0.5, g: 0.5, b: 0.5)
        let asset = try store.recordImageAsset(image: flat, kind: .screenshot, title: "Xcode标注", sourceApp: "Xcode")
        try store.saveEditableDocument(doc, forAssetID: asset.id)
        XCTAssertTrue(store.hasEditableDocument(forAssetID: asset.id))

        let reloaded = try XCTUnwrap(store.loadEditableDocument(forAssetID: asset.id))
        // Compacted to cropRect (200x150) and arrow coordinates rebased by (-100, -50).
        XCTAssertEqual(reloaded.sourceImage.width, 200)
        XCTAssertEqual(reloaded.sourceImage.height, 150)
        XCTAssertEqual(reloaded.sourceAppName, "Xcode")
        XCTAssertTrue(reloaded.state.beautify.enabled)
        XCTAssertEqual(reloaded.state.beautify.background, .sunset)
        XCTAssertEqual(reloaded.state.layers.count, 1)
        if case .arrow(let s, let t) = reloaded.state.layers[0].shape {
            XCTAssertEqual(s.x, 20, accuracy: 0.5)
            XCTAssertEqual(s.y, 30, accuracy: 0.5)
            XCTAssertEqual(t.x, 140, accuracy: 0.5)
            XCTAssertEqual(t.y, 90, accuracy: 0.5)
        } else {
            XCTFail("Expected arrow layer to survive non-destructive reload")
        }

        let attachments = [store.thumbnailURL(for: asset.id), store.editableImageURL(for: asset.id), store.editableStateURL(for: asset.id)]
        let attachmentBytes = try attachments.reduce(Int64(0)) { total, url in
            try total + Int64(XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        }
        XCTAssertGreaterThan(attachmentBytes, 0)
        XCTAssertEqual(store.storageStats().historyBytes, asset.byteSize + attachmentBytes)
        store.pruneHistory(policy: RetentionPolicy(historyMaxBytes: asset.byteSize))
        XCTAssertEqual(store.storageStats().historyCount, 0)
        XCTAssertFalse(store.hasEditableDocument(forAssetID: asset.id))
    }

    func testPixelSpacingScannerDetectsExactFourWayEdges() throws {
        // 200x160 image: blue background with a centered white box at x=[50, 150), y=[40, 120)
        let img = try makeTwoToneImage(width: 200, height: 160)

        // Probe inside the white box at (100, 80):
        // Left edge at x=49 -> left=51; right edge at x=150 -> right=50
        // Top edge at y=39 -> top=41; bottom edge at y=120 -> bottom=40
        let inner = try XCTUnwrap(PixelSpacingScanner.measureCrosshair(in: img, at: CGPoint(x: 100, y: 80)))
        XCTAssertEqual(inner.left, 51)
        XCTAssertEqual(inner.right, 50)
        XCTAssertEqual(inner.top, 41)
        XCTAssertEqual(inner.bottom, 40)
        XCTAssertEqual(inner.horizontalSpan, 101)
        XCTAssertEqual(inner.verticalSpan, 81)

        // Probe in the left blue margin at (20, 80): left hits image border (20), right hits white box at x=50 (30)
        let margin = try XCTUnwrap(PixelSpacingScanner.measureCrosshair(in: img, at: CGPoint(x: 20, y: 80)))
        XCTAssertEqual(margin.left, 20)
        XCTAssertEqual(margin.right, 30)
    }

    func testLocalizationSwitchesBetweenChineseAndEnglish() {
        let original = L10n.currentOverride
        defer { L10n.setOverride(original, syncAppleLanguages: false) }

        L10n.setOverride(.zhHans, syncAppleLanguages: false)
        XCTAssertFalse(L10n.isEnglish)
        XCTAssertEqual(L10n.appName, "拾屏")
        XCTAssertEqual(AnnotationTool.arrow.title, "箭头")
        XCTAssertEqual(AssetKind.screenshot.title, "截图")

        L10n.setOverride(.en, syncAppleLanguages: false)
        XCTAssertTrue(L10n.isEnglish)
        XCTAssertEqual(L10n.appName, "Capture Air")
        XCTAssertEqual(AnnotationTool.arrow.title, "Arrow")
        XCTAssertEqual(AssetKind.screenshot.title, "Screenshot")
        XCTAssertEqual(FontSizePreset.medium.shortCode, "M")
        XCTAssertGreaterThan(StrokePreset.thick.dotDiameter, StrokePreset.thin.dotDiameter)
    }

    private func sampleRGB(in image: CGImage, x: Int, y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw CaptureError.unableToRender }
        guard let cropped = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else {
            throw CaptureError.unableToRender
        }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (pixel[0], pixel[1], pixel[2])
    }

    private func makeSolidImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw CaptureError.unableToRender }
        ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let img = ctx.makeImage() else { throw CaptureError.unableToRender }
        return img
    }

    private func makeTwoToneImage(width: Int, height: Int) throws -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw CaptureError.unableToRender
        }
        ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.36, blue: 0.82, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        guard let img = ctx.makeImage() else { throw CaptureError.unableToRender }
        return img
    }
}
