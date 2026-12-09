import CaptureAirCore
import CoreGraphics
import XCTest

final class WorkflowAndAITests: XCTestCase {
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


    func testValueHistoryStackUndoRedoBranchingAndDepthBound() {
        var history = ValueHistoryStack<[String]>(initial: [], maxDepth: 3)
        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(history.canRedo)

        history.edit { $0.append("a") }
        history.edit { $0.append("b") }
        history.edit { $0.append("c") }
        history.edit { $0.append("d") }
        XCTAssertEqual(history.current, ["a", "b", "c", "d"])
        XCTAssertEqual(history.undoCount, 3)

        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current, ["a", "b", "c"])
        XCTAssertTrue(history.canRedo)

        // Branching edit clears redo stack
        history.edit { $0.append("e") }
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.current, ["a", "b", "c", "e"])

        // Non-recorded edit mutates current without adding an undo frame
        let depthBefore = history.undoCount
        history.edit(recordUndo: false) { $0.append("temp") }
        XCTAssertEqual(history.undoCount, depthBefore)
        XCTAssertEqual(history.current, ["a", "b", "c", "e", "temp"])

        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.current, ["a", "b", "c"])
        XCTAssertTrue(history.redo())
        XCTAssertEqual(history.current, ["a", "b", "c", "e", "temp"])
    }
}
