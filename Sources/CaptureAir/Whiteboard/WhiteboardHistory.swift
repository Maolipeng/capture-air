struct WhiteboardHistory {
    private(set) var annotations: [WhiteboardAnnotation] = []
    private var undoStack: [[WhiteboardAnnotation]] = []
    private var redoStack: [[WhiteboardAnnotation]] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func edit(recordUndo: Bool = true, _ change: (inout [WhiteboardAnnotation]) -> Void) {
        if recordUndo {
            undoStack.append(annotations)
            if undoStack.count > 60 { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        change(&annotations)
    }

    mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(annotations)
        annotations = previous
        return true
    }

    mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(annotations)
        annotations = next
        return true
    }
}
