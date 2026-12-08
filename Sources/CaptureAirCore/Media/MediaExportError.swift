import Foundation

public enum MediaExportError: LocalizedError, Sendable {
    case emptyInput
    case exportFailed(String)
    case frameExtractionFailed

    public var errorDescription: String? {
        switch self {
        case .emptyInput: L10n.t("没有可导出的媒体片段。", "No media segments to export.")
        case .exportFailed(let reason): L10n.t("媒体导出失败：\(reason)", "Media export failed: \(reason)")
        case .frameExtractionFailed: L10n.t("无法从视频提取清晰帧。", "Unable to extract a sharp frame from video.")
        }
    }
}
