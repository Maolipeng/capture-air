import CoreGraphics

package struct ScrollPanelPlacement {
    package let controls: CGRect
    package let preview: CGRect?
    package let previewOnRequest: CGRect

    package init(selection: CGRect, visibleFrame: CGRect) {
        let bounds = visibleFrame.insetBy(dx: 8, dy: 8)
        let gap: CGFloat = 9
        let clipped = selection.intersection(bounds)
        let region = clipped.isNull ? bounds : clipped
        let toolSize = CGSize(width: min(364, bounds.width), height: 44)
        let toolX = region.maxX - toolSize.width
        let below = region.minY - gap - toolSize.height
        let above = region.maxY + gap
        let toolFrames = [
            CGRect(origin: CGPoint(x: Self.clamp(toolX, in: bounds, horizontal: true, length: toolSize.width), y: below), size: toolSize),
            CGRect(origin: CGPoint(x: Self.clamp(toolX, in: bounds, horizontal: true, length: toolSize.width), y: above), size: toolSize),
            CGRect(origin: CGPoint(x: region.maxX + gap, y: Self.clamp(region.minY, in: bounds, horizontal: false, length: toolSize.height)), size: toolSize),
            CGRect(origin: CGPoint(x: region.minX - gap - toolSize.width, y: Self.clamp(region.minY, in: bounds, horizontal: false, length: toolSize.height)), size: toolSize)
        ]
        controls = toolFrames.first { bounds.contains($0) }
            ?? CGRect(x: bounds.maxX - toolSize.width, y: bounds.minY, width: toolSize.width, height: toolSize.height)

        let left = CGRect(x: bounds.minX, y: bounds.minY, width: max(0, region.minX - gap - bounds.minX), height: bounds.height)
        let right = CGRect(x: region.maxX + gap, y: bounds.minY, width: max(0, bounds.maxX - region.maxX - gap), height: bounds.height)
        let top = CGRect(x: bounds.minX, y: above, width: bounds.width, height: max(0, bounds.maxY - above))
        let bottom = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: max(0, region.minY - gap - bounds.minY))

        let avoid = controls.insetBy(dx: -gap, dy: -gap)
        let candidates = [left, right, bottom, top].enumerated().flatMap { index, space in
            Self.without(avoid, in: space).compactMap { available -> (frame: CGRect, score: CGFloat)? in
                guard available.width >= 132, available.height >= 140 else { return nil }
                let width = min(236, available.width)
                let height = min(index < 2 ? 318 : 250, available.height)
                let x = switch index {
                case 0: available.maxX - width
                case 1: available.minX
                default: Self.clamp(region.maxX - width, in: available, horizontal: true, length: width)
                }
                let y = switch index {
                case 2: available.maxY - height
                case 3: available.minY
                default: Self.clamp(region.minY, in: available, horizontal: false, length: height)
                }
                let frame = CGRect(x: x, y: y, width: width, height: height)
                return (frame, width * height * (index < 2 ? 1.08 : 1))
            }
        }
        preview = candidates.max { $0.score < $1.score }?.frame

        let width = min(212, bounds.width)
        let height = min(278, bounds.height)
        let corners = [
            CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX - width, y: bounds.minY),
            CGPoint(x: bounds.minX, y: bounds.maxY - height), CGPoint(x: bounds.maxX - width, y: bounds.maxY - height)
        ].map { CGRect(origin: $0, size: CGSize(width: width, height: height)) }
        previewOnRequest = preview ?? corners.min {
            Self.area($0.intersection(avoid)) * 2 + Self.area($0.intersection(region))
                < Self.area($1.intersection(avoid)) * 2 + Self.area($1.intersection(region))
        } ?? bounds
    }

    private static func clamp(_ origin: CGFloat, in bounds: CGRect, horizontal: Bool, length: CGFloat) -> CGFloat {
        let minimum = horizontal ? bounds.minX : bounds.minY
        let maximum = horizontal ? bounds.maxX : bounds.maxY
        return min(max(minimum, origin), maximum - length)
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }

    private static func without(_ exclusion: CGRect, in space: CGRect) -> [CGRect] {
        let cut = space.intersection(exclusion)
        guard !cut.isNull, !cut.isEmpty else { return [space] }
        return [
            CGRect(x: space.minX, y: space.minY, width: cut.minX - space.minX, height: space.height),
            CGRect(x: cut.maxX, y: space.minY, width: space.maxX - cut.maxX, height: space.height),
            CGRect(x: space.minX, y: space.minY, width: space.width, height: cut.minY - space.minY),
            CGRect(x: space.minX, y: cut.maxY, width: space.width, height: space.maxY - cut.maxY)
        ]
    }
}
