import AppKit
import CaptureAirCore
import SwiftUI

private enum ImageTool: String, CaseIterable, Identifiable {
    case crop, arrow, rectangle, redact
    var id: Self { self }

    var title: String {
        switch self {
        case .crop: L10n.t("裁剪", "Crop")
        case .arrow: L10n.t("箭头", "Arrow")
        case .rectangle: L10n.t("矩形", "Rectangle")
        case .redact: L10n.t("遮盖", "Redact")
        }
    }
}

struct ImageReview: View {
    @State private var document: ImageDocument
    @State private var tool: ImageTool = .crop
    @State private var start: CGPoint?
    @State private var point: CGPoint?
    @State private var isExporting = false
    @State private var feedback: String?
    let export: (CGImage, Bool) async throws -> Void

    init(image: CGImage, export: @escaping (CGImage, Bool) async throws -> Void) {
        _document = State(initialValue: ImageDocument(sourceImage: image))
        self.export = export
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker(L10n.t("编辑工具", "Editing Tool"), selection: $tool) {
                    ForEach(ImageTool.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Button(L10n.t("撤销", "Undo")) { document.undo() }
                    .keyboardShortcut("z")
                    .disabled(!document.canUndo)
                Spacer(minLength: 8)
                Button(L10n.t("保存", "Save")) { deliver(save: true) }
                    .keyboardShortcut("s")
                Button(L10n.t("复制", "Copy")) { deliver(save: false) }
                    .keyboardShortcut("c")
                    .buttonStyle(.borderedProminent)

            }
            .disabled(isExporting)
            .padding(10)
            Divider()
            GeometryReader { geometry in
                let crop = document.state.cropRect.integral
                let scale = min(1, max(1, geometry.size.width - 24) / crop.width)
                ScrollView {
                    canvas(crop: crop, scale: scale)
                        .padding(12)
                        .frame(maxWidth: .infinity)
                }
                .background(.quaternary.opacity(0.35))
            }
            HStack {
                Text(feedback ?? L10n.t("拖动应用\(tool.title)", "Drag to apply \(tool.title.lowercased())"))
                Spacer()
                Text("\(Int(document.state.cropRect.width)) × \(Int(document.state.cropRect.height))")
                    .monospacedDigit()
            }
            .foregroundStyle(.secondary)
            .font(.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    private func canvas(crop: CGRect, scale: CGFloat) -> some View {
        let width = crop.width * scale
        let height = crop.height * scale
        return Canvas { context, _ in
            if let pixels = document.sourceImage.cropping(to: crop) {
                context.draw(Image(decorative: pixels, scale: 1), in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            context.withCGContext { cg in
                cg.scaleBy(x: scale, y: scale)
                cg.translateBy(x: -crop.minX, y: -crop.minY)
                for layer in document.state.layers {
                    ImageDocument.draw(layer: layer, stepIndex: 0, in: cg, sourceImage: document.sourceImage)
                }
                if let start, let point {
                    if let layer = annotation(from: start, to: point, scale: scale) {
                        ImageDocument.draw(layer: layer, stepIndex: 0, in: cg, sourceImage: document.sourceImage)
                    } else if tool == .crop {
                        cg.setStrokeColor(NSColor.systemCyan.cgColor)
                        cg.setLineWidth(2 / scale)
                        cg.setLineDash(phase: 0, lengths: [5 / scale, 3 / scale])
                        cg.stroke(rect(from: start, to: point))
                    }
                }
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .allowsHitTesting(!isExporting)
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged { value in
                start = imagePoint(value.startLocation, crop: crop, scale: scale)
                point = imagePoint(value.location, crop: crop, scale: scale)
                feedback = nil
            }
            .onEnded { value in
                let start = imagePoint(value.startLocation, crop: crop, scale: scale)
                let end = imagePoint(value.location, crop: crop, scale: scale)
                if let layer = annotation(from: start, to: end, scale: scale) {
                    document.mutate { $0.layers.append(layer) }
                } else if tool == .crop {
                    let draft = rect(from: start, to: end).integral.intersection(crop)
                    if draft.width >= 4, draft.height >= 4 {
                        document.mutate { $0.cropRect = draft }
                    }
                }
                self.start = nil
                point = nil
            })
    }

    private func imagePoint(_ point: CGPoint, crop: CGRect, scale: CGFloat) -> CGPoint {
        CGPoint(x: min(crop.maxX, max(crop.minX, crop.minX + point.x / scale)),
                y: min(crop.maxY, max(crop.minY, crop.minY + point.y / scale)))
    }

    private func rect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(start.x - end.x), height: abs(start.y - end.y))
    }

    private func annotation(from start: CGPoint, to end: CGPoint, scale: CGFloat) -> AnnotationLayer? {
        let box = rect(from: start, to: end)
        let shape: AnnotationLayer.Shape
        switch tool {
        case .crop: return nil
        case .arrow: shape = .arrow(start: start, tip: end)
        case .rectangle: shape = .rectangle(box)
        case .redact: shape = .solidRedact(box)
        }
        return AnnotationLayer(shape: shape, color: tool == .redact ? .black : .red,
                               strokeWidth: min(18, 3 / scale))
    }

    private func deliver(save: Bool) {
        guard !isExporting else { return }
        isExporting = true
        Task {
            defer { isExporting = false }
            do {
                let pixels: CGImage
                if document.state.layers.isEmpty,
                   let cropped = document.sourceImage.cropping(to: document.state.cropRect.integral) {
                    pixels = cropped
                } else {
                    pixels = try document.renderComposite()
                }
                try await export(pixels, save)
                if !save { feedback = L10n.t("已复制", "Copied") }
            } catch { feedback = error.localizedDescription }
        }
    }
}
