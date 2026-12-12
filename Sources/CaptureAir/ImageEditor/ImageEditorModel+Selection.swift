import CaptureAirCore
import Foundation

extension ImageEditorModel {
    var selectedLayerID: UUID? {
        get { selectedLayerIDs.last }
        set { selectedLayerIDs = newValue.map { [$0] } ?? [] }
    }

    var selectedLayers: [AnnotationLayer] {
        let ids = Set(selectedLayerIDs)
        return document.state.layers.filter { ids.contains($0.id) }
    }

    func toggleLayer(_ layer: AnnotationLayer) {
        if selectedLayerIDs.contains(layer.id) { selectedLayerIDs.removeAll { $0 == layer.id } }
        else { selectedLayerIDs.append(layer.id) }
        if let primary = selectedLayers.first(where: { $0.id == selectedLayerID }) { color = primary.color }
    }

    func editSelection(_ change: (inout AnnotationLayer) -> Void) {
        guard !selectedLayerIDs.isEmpty else { return }
        let ids = Set(selectedLayerIDs)
        document.mutate { state in
            for i in state.layers.indices where ids.contains(state.layers[i].id) {
                change(&state.layers[i])
            }
        }
    }

    func deleteSelectedLayer() {
        let ids = Set(selectedLayerIDs)
        document.mutate { $0.layers.removeAll { ids.contains($0.id) } }
        selectedLayerIDs = []
    }

    enum Layout {
        case left, top, centerX, centerY, horizontal, vertical
    }

    func arrange(_ layout: Layout) {
        let layers = selectedLayers
        guard layers.count > 1 else { return }
        let bounds = layers.reduce(CGRect.null) { $0.union($1.boundingBox) }
        switch layout {
        case .horizontal, .vertical:
            guard layers.count >= 3 else { return }
            let horizontal = layout == .horizontal
            let axis: KeyPath<CGRect, CGFloat> = horizontal ? \.minX : \.minY
            let size: KeyPath<CGRect, CGFloat> = horizontal ? \.width : \.height
            let sorted = layers.sorted { $0.boundingBox[keyPath: axis] < $1.boundingBox[keyPath: axis] }
            let occupied = sorted.reduce(CGFloat.zero) { $0 + $1.boundingBox[keyPath: size] }
            let gap = (bounds[keyPath: size] - occupied) / CGFloat(sorted.count - 1)
            var origin = bounds[keyPath: axis]
            var shifts = [UUID: CGFloat]()
            for layer in sorted {
                let box = layer.boundingBox
                shifts[layer.id] = origin - box[keyPath: axis]
                origin += box[keyPath: size] + gap
            }
            editSelection { layer in
                let shift = shifts[layer.id] ?? 0
                layer = layer.translated(dx: horizontal ? shift : 0, dy: horizontal ? 0 : shift)
            }
        default:
            editSelection { layer in
                let box = layer.boundingBox
                switch layout {
                case .left: layer = layer.translated(dx: bounds.minX - box.minX, dy: 0)
                case .top: layer = layer.translated(dx: 0, dy: bounds.minY - box.minY)
                case .centerX: layer = layer.translated(dx: bounds.midX - box.midX, dy: 0)
                case .centerY: layer = layer.translated(dx: 0, dy: bounds.midY - box.midY)
                default: break
                }
            }
        }
    }

    func copyLayerStyle() {
        guard let layer = document.state.layers.first(where: { $0.id == selectedLayerID }) else { return }
        copiedStyle = (layer.color, layer.strokeWidth)
        statusMessage = L10n.t("已复制颜色和线宽", "Color and stroke copied")
    }

    func pasteLayerStyle() {
        guard let copiedStyle, selectedLayerID != nil else { return }
        editSelection {
            $0.color = copiedStyle.color
            $0.strokeWidth = copiedStyle.width
        }
        color = copiedStyle.color
        if let preset = StrokePreset.allCases.first(where: { $0.points * document.sourceScale == copiedStyle.width }) {
            stroke = preset
        }
        statusMessage = L10n.t("已应用颜色和线宽", "Color and stroke applied")
    }
}
