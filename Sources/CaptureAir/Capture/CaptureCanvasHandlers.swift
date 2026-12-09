import CaptureAirCore
import CoreGraphics

@MainActor
struct CaptureCanvasHandlers {
    var onCancel: (() -> Void)?
    var onOutput: ((CaptureOutput, ImageDocument, ExportScale, CGRect?) -> Void)?
    var onWindow: ((WindowTarget) -> Void)?
    var onScrollRegion: ((CGRect) -> Void)?
    var onRecordRegion: ((CGRect, RecordingFormat) -> Void)?
    var onRecordWindow: ((WindowTarget, RecordingFormat) -> Void)?
    var onMirrorRegion: ((CGRect) -> Void)?
    var onMirrorWindow: ((WindowTarget) -> Void)?
    var onColorPicked: ((SampledColor, ColorCopyFormat) -> Void)?
    var onMeasureCopied: ((String) -> Void)?
    var onStartWhiteboard: (() -> Void)?
    var onStartDelayRegion3s: (() -> Void)?
    var onSilentOCRRegion: ((ImageDocument) -> Void)?
    var onOpenLibrary: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onModeDockOriginRatioChanged: ((CGPoint) -> Void)?
    var resolveToolColor: ((AnnotationTool) -> AnnotationColor)?
    var onToolColorChanged: ((AnnotationTool, AnnotationColor) -> Void)?
}

@MainActor
struct CaptureCanvasDisplaySync {
    var onGlobalSelectionChanged: ((CGRect?) -> Void)?
    var onGlobalSelectionFinished: ((CGRect, Bool, Bool) -> Bool)?
    var onSingleScreenEditingBegan: (() -> Void)?
    var onModeSynced: ((QuickCaptureSwitchAction) -> Void)?
}
