import CaptureAirCore
import Foundation

extension ImageEditorModel {
    var selectedLayerID: UUID? {
        get { selectedLayerIDs.last }
        set { selectedLayerIDs = newValue.map(selectionMembers) ?? [] }
    }

    private func selectionMembers(_ id: UUID) -> [UUID] {
        let layers = document.state.layers
        guard let group = layers.first(where: { $0.id == id })?.groupID else { return [id] }
        return layers.compactMap { $0.groupID == group && $0.id != id ? $0.id : nil } + [id]
    }

    func reconcileSelection() {
        guard !selectedLayerIDs.isEmpty else { return }
        let layers = document.state.layers
        let selected = Set(selectedLayerIDs)
        let groups = Set(layers.compactMap { selected.contains($0.id) ? $0.groupID : nil })
        let missing = layers.compactMap { layer -> UUID? in
            guard let group = layer.groupID, groups.contains(group), !selected.contains(layer.id) else { return nil }
            return layer.id
        }
        let existing = Set(layers.map(\.id))
        if !missing.isEmpty || !existing.isSuperset(of: selected) {
            selectedLayerIDs = missing + selectedLayerIDs.filter(existing.contains)
        }
    }

    func groupSelection() {
        guard selectionUnits.count > 1 else { return }
        let id = UUID()
        editSelection { $0.groupID = id }
    }

    func ungroupSelection() {
        editSelection { $0.groupID = nil }
    }

    // A group occupies one alignment box, even when its members are interleaved in z-order.
    private struct Unit {
        var ids: [UUID]
        var boundingBox: CGRect
    }

    private var selectionUnits: [Unit] {
        var result: [Unit] = []
        var indices: [UUID: Int] = [:]
        for layer in selectedLayers {
            if let group = layer.groupID, let index = indices[group] {
                result[index].ids.append(layer.id)
                result[index].boundingBox = result[index].boundingBox.union(layer.boundingBox)
            } else {
                if let group = layer.groupID { indices[group] = result.count }
                result.append(Unit(ids: [layer.id], boundingBox: layer.boundingBox))
            }
        }
        return result
    }

    var selectionUnitCount: Int { selectionUnits.count }

    var canUngroup: Bool {
        selectedLayers.contains { $0.groupID != nil }
    }

    var selectedLayers: [AnnotationLayer] {
        let ids = Set(selectedLayerIDs)
        return document.state.layers.filter { ids.contains($0.id) }
    }

    func toggleLayer(_ layer: AnnotationLayer) {
        let members = selectionMembers(layer.id)
        if selectedLayerIDs.contains(layer.id) {
            let removed = Set(members)
            selectedLayerIDs.removeAll { removed.contains($0) }
        } else {
            let existing = Set(selectedLayerIDs)
            selectedLayerIDs.append(contentsOf: members.filter { !existing.contains($0) })
        }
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
        let units = selectionUnits
        guard units.count > 1 else { return }
        let bounds = units.reduce(CGRect.null) { $0.union($1.boundingBox) }
        var offsets: [UUID: CGSize] = [:]
        switch layout {
        case .horizontal, .vertical:
            guard units.count >= 3 else { return }
            let horizontal = layout == .horizontal
            let axis: KeyPath<CGRect, CGFloat> = horizontal ? \.minX : \.minY
            let size: KeyPath<CGRect, CGFloat> = horizontal ? \.width : \.height
            let sorted = units.sorted { $0.boundingBox[keyPath: axis] < $1.boundingBox[keyPath: axis] }
            let occupied = sorted.reduce(CGFloat.zero) { $0 + $1.boundingBox[keyPath: size] }
            let gap = (bounds[keyPath: size] - occupied) / CGFloat(sorted.count - 1)
            var origin = bounds[keyPath: axis]
            for unit in sorted {
                let box = unit.boundingBox
                let delta = origin - box[keyPath: axis]
                for id in unit.ids {
                    offsets[id] = CGSize(width: horizontal ? delta : 0, height: horizontal ? 0 : delta)
                }
                origin += box[keyPath: size] + gap
            }
        default:
            for unit in units {
                let box = unit.boundingBox
                var delta = CGSize.zero
                switch layout {
                case .left: delta.width = bounds.minX - box.minX
                case .top: delta.height = bounds.minY - box.minY
                case .centerX: delta.width = bounds.midX - box.midX
                case .centerY: delta.height = bounds.midY - box.midY
                default: break
                }
                for id in unit.ids { offsets[id] = delta }
            }
        }
        editSelection { layer in
            if let shift = offsets[layer.id], shift != .zero {
                layer = layer.translated(dx: shift.width, dy: shift.height)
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
