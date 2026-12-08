import CaptureAirCore
import CoreGraphics
import Foundation
import XCTest

final class RefactoringRegressionTests: XCTestCase {
    func testAnnotationLayerRoundTripForEveryShape() throws {
        let a = CGPoint(x: 12, y: 18)
        let b = CGPoint(x: 62, y: 48)
        let rect = CGRect(x: 12, y: 18, width: 50, height: 30)
        let shapes: [AnnotationLayer.Shape] = [
            .arrow(start: a, tip: b), .line(start: a, end: b),
            .rectangle(rect), .ellipse(rect), .brush([a, b]), .highlighter([a, b]),
            .spotlight(rect), .loupe(center: a, radius: 20, magnification: 2),
            .stepNumber(a), .stamp(kind: .check, center: b), .solidRedact(rect),
            .blur(rect: rect, radius: 10), .mosaic(rect: rect, blockSize: 12),
            .text(content: "拾屏", origin: a, fontSize: 18),
            .callout(content: "Capture Air", origin: b, fontSize: 14)
        ]
        let layers = shapes.map { AnnotationLayer(shape: $0, color: .red, strokeWidth: 4) }
        let decoded = try JSONDecoder().decode([AnnotationLayer].self, from: JSONEncoder().encode(layers))
        XCTAssertEqual(decoded, layers)
        XCTAssertEqual(decoded.filter { $0.isRedaction }.count, 3)
        XCTAssertEqual(AnnotationTool.allCases.count, 16)
    }

    func testZoomBoundsAndDiscreteStops() {
        XCTAssertEqual(PreviewZoomCalculator.clamp(0), 0.1)
        XCTAssertEqual(PreviewZoomCalculator.clamp(10), 4.0)
        XCTAssertEqual(PreviewZoomCalculator.steppedZoom(from: 1.0, zoomingIn: true), 1.25)
        XCTAssertEqual(PreviewZoomCalculator.steppedZoom(from: 1.0, zoomingIn: false), 0.75)
        XCTAssertEqual(PreviewZoomCalculator.steppedZoom(from: 4.0, zoomingIn: true), 4.0)
        XCTAssertEqual(PreviewZoomCalculator.steppedZoom(from: 0.1, zoomingIn: false), 0.1)
    }

    func testLibraryClipboardTransformsRejectInvalidInput() throws {
        XCTAssertEqual(ClipboardTextTransform.collapseLineBreaks("  first\n\nsecond  \r\n third "), "first second third")
        let json = try XCTUnwrap(ClipboardTextTransform.prettyPrintedJSON("{\"b\":2,\"a\":1}"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Int])
        XCTAssertEqual(object, ["a": 1, "b": 2])
        XCTAssertNil(ClipboardTextTransform.prettyPrintedJSON("{broken}"))
        XCTAssertNil(ClipboardTextTransform.detectedWebURL("file:///tmp/a"))
        XCTAssertNil(ClipboardTextTransform.detectedWebURL("https://example.com extra"))
        XCTAssertEqual(ClipboardTextTransform.detectedWebURL(" https://example.com/path ")?.host, "example.com")
    }
}
