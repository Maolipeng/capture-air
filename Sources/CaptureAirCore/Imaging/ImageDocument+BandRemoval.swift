import CoreGraphics
import Foundation

package enum ImageBandCutError: LocalizedError {
    case invalidBand
    case crossingAnnotation

    package var errorDescription: String? {
        switch self {
        case .invalidBand:
            L10n.t("请框选要删除的中段，并在上下两侧保留画面。", "Select a middle section and leave image content on both sides.")
        case .crossingAnnotation:
            L10n.t("裁切线穿过已有标注。请调整范围，或先移动该标注。", "A cut edge crosses an annotation. Adjust the range or move the annotation first.")
        }
    }
}

extension ImageDocument {
    /// Deletes a full-width band selected in the displayed image, keeping the edit undoable.
    package mutating func removeDisplayedBand(_ band: ClosedRange<CGFloat>) throws {
        let crop = state.cropRect.integral.intersection(fullBounds)
        let turns = ((state.quarterTurns % 4) + 4) % 4
        let cutsRows = turns.isMultiple(of: 2)
        let length = cutsRows ? crop.height : crop.width
        let origin = cutsRows ? crop.minY : crop.minX
        let startFraction = turns >= 2 ? 1 - band.upperBound : band.lowerBound
        let endFraction = turns >= 2 ? 1 - band.lowerBound : band.upperBound
        let start = (startFraction * length).rounded()
        let end = (endFraction * length).rounded()
        guard start >= 1, end <= length - 1, end - start >= 1 else { throw ImageBandCutError.invalidBand }

        let removed = end - start
        let first = cutsRows
            ? CGRect(x: crop.minX, y: crop.minY, width: crop.width, height: start)
            : CGRect(x: crop.minX, y: crop.minY, width: start, height: crop.height)
        let second = cutsRows
            ? CGRect(x: crop.minX, y: origin + end, width: crop.width, height: length - end)
            : CGRect(x: origin + end, y: crop.minY, width: length - end, height: crop.height)

        var next = state
        next.layers = try state.layers.compactMap { layer in
            let box = layer.boundingBox.intersection(crop)
            let intersectsFirst = !box.intersection(first).isEmpty
            let intersectsSecond = !box.intersection(second).isEmpty
            if !box.isEmpty {
                let boxStart = cutsRows ? box.minY : box.minX
                let boxEnd = cutsRows ? box.maxY : box.maxX
                if !intersectsFirst && !intersectsSecond { return nil }
                if (intersectsFirst && boxEnd > origin + start) || (intersectsSecond && boxStart < origin + end) {
                    throw ImageBandCutError.crossingAnnotation
                }
            }
            let afterCut = intersectsSecond || (box.isEmpty && (cutsRows ? layer.boundingBox.minY : layer.boundingBox.minX) >= origin + end)
            return layer.translated(
                dx: -crop.minX - (!cutsRows && afterCut ? removed : 0),
                dy: -crop.minY - (cutsRows && afterCut ? removed : 0)
            )
        }

        let width = Int(crop.width - (cutsRows ? 0 : removed))
        let height = Int(crop.height - (cutsRows ? removed : 0))
        guard let leading = sourceImage.cropping(to: first), let trailing = sourceImage.cropping(to: second),
              let ctx = Self.bitmap(width: width, height: height, colorSpace: Self.compatibleColorSpace(for: sourceImage)) else {
            throw CaptureError.unableToRender
        }
        ctx.draw(leading, in: CGRect(x: 0, y: cutsRows ? trailing.height : 0, width: leading.width, height: leading.height))
        ctx.draw(trailing, in: CGRect(x: cutsRows ? 0 : leading.width, y: 0, width: trailing.width, height: trailing.height))
        guard let image = ctx.makeImage() else { throw CaptureError.unableToRender }
        next.cropRect = CGRect(x: 0, y: 0, width: width, height: height)
        applyEdit(next, image: image)
    }
}
