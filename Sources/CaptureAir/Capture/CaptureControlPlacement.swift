import CoreGraphics

/// Canvas coordinates are flipped. Preferred origins remain independent of temporary avoidance.
struct CaptureControlPlacement {
    static let gap: CGFloat = 12

    let area: CGRect
    let selection: CGRect
    let size: CGSize
    let selectionGap: CGFloat
    let custom: CGPoint?

    private func clamped(_ origin: CGPoint) -> CGRect {
        CGRect(x: max(area.minX, min(origin.x, area.maxX - size.width)),
               y: max(area.minY, min(origin.y, area.maxY - size.height)),
               width: size.width, height: size.height)
    }

    func toolbar(avoiding dock: CGRect?) -> CGRect? {
        let x = selection.maxX - size.width
        let below = selection.maxY + selectionGap
        let above = selection.minY - selectionGap - 24 - size.height
        let preferred = clamped(custom ?? CGPoint(x: x, y: below))
        let obstacle = dock?.insetBy(dx: -Self.gap, dy: -Self.gap) ?? .null
        func available(_ rect: CGRect) -> Bool {
            let overlap = obstacle.intersection(rect)
            return overlap.isEmpty
        }
        if custom != nil, available(preferred) { return preferred }

        // Keep the original below/above priority, including room for the dimension badge.
        var candidates = [preferred]
        if custom == nil {
            candidates.append(clamped(CGPoint(x: x, y: above)))
            if let fit = candidates.first(where: {
                available($0) && ($0.minY >= below || $0.maxY <= above + size.height)
            }) { return fit }
            candidates.append(clamped(CGPoint(x: selection.minX - selectionGap - size.width, y: below)))
            candidates.append(clamped(CGPoint(x: selection.maxX + selectionGap, y: below)))
        }
        if dock != nil {
            candidates += [
                clamped(CGPoint(x: preferred.minX, y: obstacle.minY - size.height)),
                clamped(CGPoint(x: preferred.minX, y: obstacle.maxY)),
                clamped(CGPoint(x: obstacle.minX - size.width, y: preferred.minY)),
                clamped(CGPoint(x: obstacle.maxX, y: preferred.minY))
            ]
        }

        // A full-screen selection necessarily contains the controls. Minimize the covered
        // selection area first, then displacement. A user's explicit drag overrides selection.
        func cost(_ rect: CGRect) -> (CGFloat, CGFloat) {
            let covered = selection.intersection(rect)
            return (custom == nil ? covered.width * covered.height : 0,
                    hypot(rect.minX - preferred.minX, rect.minY - preferred.minY))
        }
        return candidates.filter(available).min { cost($0) < cost($1) }
    }
}
