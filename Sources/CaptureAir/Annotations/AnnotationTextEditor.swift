import AppKit
import CaptureAirCore

@MainActor
final class AnnotationTextEditor {
    struct ExistingText {
        let id: UUID
        let content: String
        let origin: CGPoint
        let fontSize: CGFloat
        let isCallout: Bool
        let color: AnnotationColor

        init?(_ layer: AnnotationLayer) {
            switch layer.shape {
            case .text(let content, let origin, let fontSize):
                (self.content, self.origin, self.fontSize, isCallout) = (content, origin, fontSize, false)
            case .callout(let content, let origin, let fontSize):
                (self.content, self.origin, self.fontSize, isCallout) = (content, origin, fontSize, true)
            default:
                return nil
            }
            id = layer.id
            color = layer.color
        }
    }

    struct Draft {
        let value: String
        let pixelOrigin: CGPoint
        let isCallout: Bool
        let existing: ExistingText?

        enum Outcome { case unchanged, applied, removedSelection }

        func apply(to document: inout ImageDocument, fontSize: CGFloat, color: AnnotationColor, strokeWidth: CGFloat) -> Outcome {
            if value.isEmpty {
                guard let existing else { return .unchanged }
                document.removeLayer(id: existing.id)
                return .removedSelection
            }

            let size = existing?.fontSize ?? fontSize
            let shape: AnnotationLayer.Shape = isCallout
                ? .callout(content: value, origin: pixelOrigin, fontSize: size)
                : .text(content: value, origin: pixelOrigin, fontSize: size)
            if let existing {
                if var layer = document.state.layers.first(where: { $0.id == existing.id }) {
                    layer.shape = shape
                    layer.color = existing.color
                    document.updateLayer(layer)
                }
            } else {
                document.appendLayer(AnnotationLayer(shape: shape, color: color, strokeWidth: strokeWidth))
            }
            return .applied
        }
    }

    private struct Session {
        let field: NSTextField
        let pixelOrigin: CGPoint
        let isCallout: Bool
        let existing: ExistingText?
    }

    private var session: Session?
    var isEditing: Bool { session != nil }
    var layerID: UUID? { session?.existing?.id }

    func begin(
        in owner: NSView & NSTextFieldDelegate, frame: CGRect, fontSize: CGFloat,
        pixelOrigin: CGPoint, isCallout: Bool, color: AnnotationColor, existing: ExistingText?,
        placeholder: String, compact: Bool, insert: (NSTextField) -> Void
    ) {
        let field = NSTextField(frame: frame)
        field.stringValue = existing?.content ?? ""
        field.placeholderString = placeholder
        field.font = .systemFont(ofSize: fontSize, weight: .semibold)
        if isCallout {
            field.textColor = (color == .white || color == .yellow) ? .black : .white
            field.backgroundColor = color.nsColor
        } else {
            field.textColor = color.nsColor
            field.backgroundColor = NSColor.black.withAlphaComponent(0.35)
        }
        field.drawsBackground = true
        field.isBezeled = false
        field.delegate = owner
        if compact {
            field.focusRingType = .none
            field.usesSingleLineMode = true
            field.setAccessibilityLabel(L10n.t("标注文字", "Annotation Text"))
        }
        session = Session(field: field, pixelOrigin: pixelOrigin, isCallout: isCallout, existing: existing)
        insert(field)
        owner.window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func end(in owner: NSView) -> Draft? {
        guard let session else { return nil }
        let field = session.field
        let value = (field.currentEditor()?.string ?? field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = nil
        owner.window?.makeFirstResponder(owner)
        field.removeFromSuperview()
        return Draft(value: value, pixelOrigin: session.pixelOrigin, isCallout: session.isCallout, existing: session.existing)
    }
}
