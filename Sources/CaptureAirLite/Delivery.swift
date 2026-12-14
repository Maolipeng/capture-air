import AppKit
import CaptureAirCore
import ImageIO
import UniformTypeIdentifiers
import Vision

enum Delivery {
    static func png(_ image: CGImage) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
                throw CaptureError.unableToRender
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw CaptureError.unableToRender }
            return data as Data
        }.value
    }

    static func text(_ image: CGImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
            let supported = try request.supportedRecognitionLanguages()
            let preferred = L10n.t("zh-Hans", "en-US")
            let languages = [preferred] + ["en-US", "zh-Hans", "zh-Hant", "ja-JP", "ko-KR"].filter { $0 != preferred }
            let recognized = languages.filter { supported.contains($0) }
            if !recognized.isEmpty { request.recognitionLanguages = recognized }
            try VNImageRequestHandler(cgImage: image).perform([request])
            let blocks = (request.results ?? []).compactMap { observation -> RecognizedTextBlock? in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                let rect = observation.boundingBox
                return RecognizedTextBlock(text: candidate.string,
                                           rect: CGRect(x: rect.minX * CGFloat(image.width),
                                                        y: (1 - rect.maxY) * CGFloat(image.height),
                                                        width: rect.width * CGFloat(image.width),
                                                        height: rect.height * CGFloat(image.height)),
                                           confidence: candidate.confidence)
            }
            return VisionService.format(blocks: blocks, mode: .standard)
        }.value
    }

    static func crop(_ image: CGImage, area: CGRect, screenSize: CGSize) throws -> CGImage {
        let x = CGFloat(image.width) / screenSize.width
        let y = CGFloat(image.height) / screenSize.height
        let pixels = CGRect(x: area.minX * x, y: area.minY * y, width: area.width * x, height: area.height * y)
        guard let cropped = image.cropping(to: pixels.integral) else { throw CaptureError.unableToRender }
        return cropped
    }
}
