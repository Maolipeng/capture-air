import CaptureAirCore
import CryptoKit
import XCTest

final class PendingScreenshotStoreTests: XCTestCase {
    func testRestartRetryChoosesUnusedNameAndKeepsOtherPendingItems() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pending-save-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = folder.appending(path: "output")
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
        let old = saved.appending(path: "Capture.jpeg")
        try Data("existing".utf8).write(to: old)

        let recovery = folder.appending(path: "pending")
        let initial = PendingScreenshotStore(root: recovery)
        let image = makeTestImage(width: 80, height: 42)
        let first = PendingScreenshotStore.Entry(filename: "Capture", format: .jpeg, width: 80, height: 42,
                                                  copied: true, archived: true, archiveError: nil,
                                                  warning: nil, saveError: "Offline")
        let second = PendingScreenshotStore.Entry(filename: "Second", format: .png, width: 80, height: 42,
                                                   copied: false, archived: false, archiveError: nil,
                                                   warning: nil, saveError: "Offline")
        try await initial.retain(first, image: image, png: nil)
        try await initial.retain(second, image: image, png: nil)

        let reopened = PendingScreenshotStore(root: recovery)
        let restored = await reopened.restore()
        XCTAssertEqual(Set(restored.map(\.entry.id)), Set([first.id, second.id]))
        XCTAssertEqual(restored.first(where: { $0.entry.id == first.id })?.entry.archived, true)
        let output = try await reopened.save(first.id, in: saved)
        XCTAssertEqual(output.lastPathComponent, "Capture-2.jpeg")
        XCTAssertEqual(try Data(contentsOf: old), Data("existing".utf8))
        XCTAssertEqual(try ImageDocument.loadNormalizedImage(from: output).width, 80)
        let remaining = await reopened.restore()
        XCTAssertEqual(remaining.map(\.entry.id), [second.id])
        try await reopened.discard(second.id)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: recovery.path), [])
    }

    func testRestartRecognizesExactBytesPublishedBeforeCleanup() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pending-crash-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let recovery = folder.appending(path: "pending")
        let initial = PendingScreenshotStore(root: recovery)
        let image = makeTestImage(width: 48, height: 32)
        let png = try ImageDocument.pngData(image)
        let entry = PendingScreenshotStore.Entry(filename: "Capture", format: .png, width: 48, height: 32,
                                                  copied: true, archived: true, archiveError: nil,
                                                  warning: nil, saveError: "Offline")
        try await initial.retain(entry, image: image, png: png)
        let manifest = recovery.appending(path: entry.id.uuidString).appending(path: "entry.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        let result = folder.appending(path: "Capture.png")
        json["attempt"] = ["destination": result.absoluteString, "digest": Data(SHA256.hash(data: png)).base64EncodedString()]
        try JSONSerialization.data(withJSONObject: json).write(to: manifest)
        try png.write(to: result)

        let reopened = PendingScreenshotStore(root: recovery)
        let restored = await reopened.restore()
        XCTAssertTrue(restored.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: recovery.path), [])
        XCTAssertEqual(try Data(contentsOf: result), png)
    }
}
