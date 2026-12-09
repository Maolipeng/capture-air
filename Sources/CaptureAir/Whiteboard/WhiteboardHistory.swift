import CaptureAirCore

struct WhiteboardHistory {
    private var stack = ValueHistoryStack<[WhiteboardAnnotation]>(initial: [], maxDepth: 60)

    var annotations: [WhiteboardAnnotation] { stack.current }
    var canUndo: Bool { stack.canUndo }
    var canRedo: Bool { stack.canRedo }

    mutating func edit(recordUndo: Bool = true, _ change: (inout [WhiteboardAnnotation]) -> Void) {
        stack.edit(recordUndo: recordUndo, change)
    }

    mutating func undo() -> Bool {
        stack.undo()
    }

    mutating func redo() -> Bool {
        stack.redo()
    }
}
