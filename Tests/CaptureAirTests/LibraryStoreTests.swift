import CaptureAirCore
import CoreGraphics
import XCTest

final class LibraryStoreTests: XCTestCase {
    func testPendingHistoryDeletionCanBeUndoneAfterReopeningAndExpiresWithSidecars() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "capture-air-delete-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(rootDirectory: root)
        let image = makeTestImage(width: 120, height: 80)
        let asset = try store.recordImageAsset(image: image, kind: .screenshot, title: "History image", sourceApp: nil)
        try store.saveEditableDocument(ImageDocument(sourceImage: image), forAssetID: asset.id)
        let now = Date()
        let expires = now.addingTimeInterval(60)

        XCTAssertTrue(try store.scheduleHistoryDeletion(id: asset.id, expires: expires))
        XCTAssertTrue(try store.fetchAssets().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.assetURL(for: asset).path))
        let reopened = try LibraryStore(rootDirectory: root)
        try reopened.purgeExpiredHistoryDeletions(now: now)
        XCTAssertEqual(try reopened.pendingHistoryDeletions().map(\.id), [asset.id])
        XCTAssertTrue(try reopened.undoHistoryDeletion(id: asset.id, now: now))
        XCTAssertEqual(try reopened.fetchAssets().map(\.id), [asset.id])
        XCTAssertNotNil(reopened.loadEditableDocument(forAssetID: asset.id))

        XCTAssertTrue(try reopened.scheduleHistoryDeletion(id: asset.id, expires: expires))
        XCTAssertFalse(try reopened.undoHistoryDeletion(id: asset.id, now: expires))
        try reopened.purgeExpiredHistoryDeletions(now: expires)
        XCTAssertNil(try reopened.fetchAsset(id: asset.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: reopened.assetURL(for: asset).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: reopened.editableStateURL(for: asset.id).path))
    }

    func testHistoryCleanupRejectsAChangedPlanAndKeepsReferencedItems() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "capture-air-cleanup-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(rootDirectory: root)
        let image = makeTestImage(width: 120, height: 80)
        let first = try store.recordImageAsset(image: image, kind: .screenshot, title: "First", sourceApp: nil)
        let originalPlan = try store.historyCleanupPlan()
        let recent = try store.recordImageAsset(image: image, kind: .screenshot, title: "Recent", sourceApp: nil)
        XCTAssertFalse(try store.clearUnreferencedHistory(confirming: originalPlan))
        XCTAssertEqual(try store.fetchAssets().count, 2)

        _ = try store.stashAsset(first)
        XCTAssertFalse(try store.scheduleHistoryDeletion(id: first.id, expires: .now.addingTimeInterval(20)))
        let refreshedPlan = try store.historyCleanupPlan()
        XCTAssertEqual(refreshedPlan.count, 1)
        XCTAssertGreaterThanOrEqual(refreshedPlan.bytes, recent.byteSize)
        XCTAssertTrue(try store.clearUnreferencedHistory(confirming: refreshedPlan))
        XCTAssertEqual(try store.fetchAssets().map(\.id), [first.id])
    }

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

}
