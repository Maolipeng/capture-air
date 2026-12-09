import CaptureAirCore
import CoreGraphics
import XCTest

extension XCTestCase {
    func makeTestImage(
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


    func makeSyntheticScrollDocument(totalRows: Int, columns: Int = 48) -> [[UInt8]] {
        // Generate rich, non-repeating row patterns simulating real text & UI lines.
        (0..<totalRows).map { row in
            (0..<columns).map { col in
                let hash = ((row &* 73) ^ (col &* 19) ^ ((row / 5) &* 41)) & 0xFF
                let wave = ((row * 3 + col * 7) % 180)
                return UInt8((hash &+ wave) & 0xFF)
            }
        }
    }


    func makeSignature(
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


    func sampleRGB(in image: CGImage, x: Int, y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8) {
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


    func makeSolidImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws -> CGImage {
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


    func makeTwoToneImage(width: Int, height: Int) throws -> CGImage {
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
