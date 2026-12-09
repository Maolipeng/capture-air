import CaptureAirCore
import Observation

enum WhiteboardTool: String, CaseIterable, Identifiable {
    case pen, arrow, highlighter, laser, rectangle, ellipse, number, label, eraser

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pen: L10n.t("自由笔", "Pen")
        case .arrow: L10n.t("箭头", "Arrow")
        case .highlighter: L10n.t("高亮", "Highlighter")
        case .laser: L10n.t("激光点", "Laser")
        case .rectangle: L10n.t("矩形框", "Rectangle")
        case .ellipse: L10n.t("椭圆圈", "Ellipse")
        case .number: L10n.t("步骤编号", "Step Number")
        case .label: L10n.t("引线标签", "Callout")
        case .eraser: L10n.t("整笔橡皮", "Stroke Eraser")
        }
    }

    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .arrow: "arrow.up.right"
        case .highlighter: "highlighter"
        case .laser: "laser.burst"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .number: "list.number"
        case .label: "text.bubble"
        case .eraser: "eraser"
        }
    }
}

@MainActor
@Observable
final class WhiteboardState {
    var tool: WhiteboardTool = .pen
    var color: AnnotationColor = .red
    var toolColors: [WhiteboardTool: AnnotationColor] = [
        .pen: .red,
        .arrow: .red,
        .highlighter: .yellow,
        .laser: .red
    ]
    var isClickThrough = false
    var canUndo = false
    var canRedo = false
    var canClear = false
    var isSaving = false
    var isCollapsed = false

    func selectTool(_ next: WhiteboardTool) {
        tool = next
        color = toolColors[next] ?? .red
    }

    func selectColor(_ next: AnnotationColor) {
        color = next
        toolColors[tool] = next
    }
}
