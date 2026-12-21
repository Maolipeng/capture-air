import CoreGraphics
import Foundation
import NaturalLanguage
import Vision

public enum OCRTextFormatter {
    /// Smartly merges hard line breaks inside paragraphs (common in PDF / web column OCR)
    /// while preserving blank paragraph breaks, list items, headings, and CJK vs Latin spacing.
    public static func unwrapHardLineBreaks(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var output: [String] = []
        var currentParagraph = ""

        func flushParagraph() {
            if !currentParagraph.isEmpty {
                output.append(currentParagraph)
                currentParagraph = ""
            }
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushParagraph()
                if output.last != "" {
                    output.append("")
                }
                continue
            }

            if isStructuralLineStart(trimmed) {
                flushParagraph()
                currentParagraph = trimmed
                continue
            }

            if currentParagraph.isEmpty {
                currentParagraph = trimmed
            } else if currentParagraph.hasSuffix("-"),
                      let first = trimmed.unicodeScalars.first,
                      CharacterSet.lowercaseLetters.contains(first), first.isASCII {
                // Rejoin hyphenated English word split across lines (e.g. "compo-\nnent" -> "component").
                currentParagraph.removeLast()
                currentParagraph += trimmed
            } else {
                let needsSpace = shouldInsertSpace(between: currentParagraph, and: trimmed)
                currentParagraph += (needsSpace ? " " : "") + trimmed
            }
        }
        flushParagraph()

        while output.last == "" { output.removeLast() }
        while output.first == "" { output.removeFirst() }
        return output.joined(separator: "\n")
    }

    private static func isStructuralLineStart(_ line: String) -> Bool {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ")
            || line.hasPrefix("· ") || line.hasPrefix("> ") || line.hasPrefix("#") {
            return true
        }
        // Numbered list prefix like "1. ", "2) ", "1、"
        var idx = line.startIndex
        var digits = 0
        while idx < line.endIndex, line[idx].isNumber, digits < 4 {
            idx = line.index(after: idx)
            digits += 1
        }
        if digits > 0, idx < line.endIndex {
            let next = line[idx]
            if next == "." || next == ")" || next == "、" || next == "）" {
                let after = line.index(after: idx)
                if next == "、" || next == "）" || (after < line.endIndex && line[after] == " ") {
                    return true
                }
            }
        }
        return false
    }

    private static func shouldInsertSpace(between left: String, and right: String) -> Bool {
        guard let lastScalar = left.unicodeScalars.last,
              let firstScalar = right.unicodeScalars.first else {
            return false
        }
        if isCJKOrFullWidth(lastScalar) || isCJKOrFullWidth(firstScalar) {
            return false
        }
        return true
    }

    private static func isCJKOrFullWidth(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x2E80...0x9FFF, 0xF900...0xFAFF, 0xFE30...0xFE4F,
             0xFF00...0xFFEF, 0x3000...0x303F, 0x3040...0x30FF, 0xAC00...0xD7AF:
            return true
        default:
            return false
        }
    }
}

public enum OCRReadingMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case standard
    case codeIndent
    case tableMarkdown
    case tableTSV

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .standard: L10n.t("标准阅读", "Standard")
        case .codeIndent: L10n.t("代码缩进", "Code Indent")
        case .tableMarkdown: L10n.t("Markdown 表格", "Markdown Table")
        case .tableTSV: L10n.t("TSV 表格", "TSV Table")
        }
    }
}

public struct RecognizedTextBlock: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let text: String
    /// Top-left origin pixel coordinates in the analyzed image.
    public let rect: CGRect
    public let confidence: Float

    public init(id: UUID = UUID(), text: String, rect: CGRect, confidence: Float) {
        self.id = id
        self.text = text
        self.rect = rect
        self.confidence = confidence
    }
}

public struct DetectedBarcode: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let payload: String
    public let symbology: String
    public let rect: CGRect

    public init(id: UUID = UUID(), payload: String, symbology: String, rect: CGRect) {
        self.id = id
        self.payload = payload
        self.symbology = symbology
        self.rect = rect
    }

    public var webURL: URL? {
        guard let url = URL(string: payload.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else { return nil }
        return url
    }

    public var nonWebURLScheme: String? {
        guard webURL == nil,
              let url = URL(string: payload.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme, !scheme.isEmpty,
              payload.contains(":") else { return nil }
        return scheme
    }
}

public struct RedactionSuggestion: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable {
        case email = "邮箱"
        case phone = "手机号"
        case secret = "密钥 / Token"
        case idNumber = "证件号"

        public var title: String {
            switch self {
            case .email: L10n.t("邮箱", "Email")
            case .phone: L10n.t("手机号", "Phone")
            case .secret: L10n.t("密钥 / Token", "Secret / Token")
            case .idNumber: L10n.t("证件号", "ID Number")
            }
        }
    }

    public let id: UUID
    public let kind: Kind
    public let preview: String
    /// Top-left origin pixel coordinates with safety padding.
    public let rect: CGRect
    public var selected: Bool

    public init(id: UUID = UUID(), kind: Kind, preview: String, rect: CGRect, selected: Bool = true) {
        self.id = id
        self.kind = kind
        self.preview = preview
        self.rect = rect
        self.selected = selected
    }
}

public struct VisionAnalysisResult: Sendable {
    public let imageSize: CGSize
    public let blocks: [RecognizedTextBlock]
    public let barcodes: [DetectedBarcode]
    public let suggestions: [RedactionSuggestion]

    public init(
        imageSize: CGSize,
        blocks: [RecognizedTextBlock],
        barcodes: [DetectedBarcode],
        suggestions: [RedactionSuggestion]
    ) {
        self.imageSize = imageSize
        self.blocks = blocks
        self.barcodes = barcodes
        self.suggestions = suggestions
    }

    public func formattedText(mode: OCRReadingMode) -> String {
        VisionService.format(blocks: blocks, mode: mode)
    }
}

public enum VisionService {
    /// Runs OCR, barcode detection, and substring-level smart redaction in one pass.
    /// Tall scrolling images are automatically split into overlapping horizontal chunks.
    public static func analyze(_ image: CGImage) throws -> VisionAnalysisResult {
        let fullW = image.width
        let fullH = image.height
        let chunkHeight = 2400
        let overlap = 240

        if fullH <= chunkHeight + overlap {
            let chunk = try analyzeChunk(image, yOffset: 0)
            return VisionAnalysisResult(
                imageSize: CGSize(width: fullW, height: fullH),
                blocks: sortReadingOrder(chunk.blocks),
                barcodes: chunk.barcodes,
                suggestions: chunk.suggestions
            )
        }

        var allBlocks: [RecognizedTextBlock] = []
        var allBarcodes: [DetectedBarcode] = []
        var allSuggestions: [RedactionSuggestion] = []

        var y = 0
        while y < fullH {
            let h = min(chunkHeight, fullH - y)
            if let slice = image.cropping(to: CGRect(x: 0, y: y, width: fullW, height: h)) {
                let res = try analyzeChunk(slice, yOffset: CGFloat(y))
                mergeUnique(res.blocks, into: &allBlocks)
                mergeUniqueBarcodes(res.barcodes, into: &allBarcodes)
                mergeUniqueSuggestions(res.suggestions, into: &allSuggestions)
            }
            if y + h >= fullH { break }
            y += chunkHeight - overlap
        }

        return VisionAnalysisResult(
            imageSize: CGSize(width: fullW, height: fullH),
            blocks: sortReadingOrder(allBlocks),
            barcodes: allBarcodes,
            suggestions: allSuggestions
        )
    }

    private struct ChunkOutput {
        let blocks: [RecognizedTextBlock]
        let barcodes: [DetectedBarcode]
        let suggestions: [RedactionSuggestion]
    }

    private static func analyzeChunk(_ image: CGImage, yOffset: CGFloat) throws -> ChunkOutput {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)

        let textRequest = VNRecognizeTextRequest()
        textRequest.recognitionLevel = .accurate
        textRequest.usesLanguageCorrection = true
        if let supported = try? textRequest.supportedRecognitionLanguages() {
            let preferred = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
            let chosen = preferred.filter { supported.contains($0) }
            if !chosen.isEmpty { textRequest.recognitionLanguages = chosen }
        }

        let barcodeRequest = VNDetectBarcodesRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try handler.perform([textRequest, barcodeRequest])

        var blocks: [RecognizedTextBlock] = []
        var suggestions: [RedactionSuggestion] = []

        for observation in textRequest.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let rect = pixelRect(fromNormalized: observation.boundingBox, width: width, height: height, yOffset: yOffset)
            blocks.append(RecognizedTextBlock(text: candidate.string, rect: rect, confidence: candidate.confidence))

            let matches = SmartRedactionDetector.detectMatches(in: candidate.string)
            for match in matches {
                let box: CGRect
                if let subBox = try? candidate.boundingBox(for: match.range)?.boundingBox {
                    box = pixelRect(fromNormalized: subBox, width: width, height: height, yOffset: yOffset)
                        .insetBy(dx: -4, dy: -3)
                } else {
                    box = rect.insetBy(dx: -4, dy: -3)
                }
                suggestions.append(RedactionSuggestion(kind: match.kind, preview: match.maskedPreview, rect: box))
            }
        }

        var barcodes: [DetectedBarcode] = []
        for observation in barcodeRequest.results ?? [] {
            guard let payload = observation.payloadStringValue, !payload.isEmpty else { continue }
            let rect = pixelRect(fromNormalized: observation.boundingBox, width: width, height: height, yOffset: yOffset)
            barcodes.append(DetectedBarcode(payload: payload, symbology: observation.symbology.rawValue, rect: rect))
        }

        return ChunkOutput(blocks: blocks, barcodes: barcodes, suggestions: suggestions)
    }

    private static func pixelRect(fromNormalized box: CGRect, width: CGFloat, height: CGFloat, yOffset: CGFloat) -> CGRect {
        let x = box.minX * width
        let y = (1.0 - box.maxY) * height + yOffset
        return CGRect(x: x, y: y, width: box.width * width, height: box.height * height)
    }

    private static func sortReadingOrder(_ blocks: [RecognizedTextBlock]) -> [RecognizedTextBlock] {
        blocks.sorted { a, b in
            let lineTolerance = max(8, min(a.rect.height, b.rect.height) * 0.55)
            if abs(a.rect.midY - b.rect.midY) <= lineTolerance {
                return a.rect.minX < b.rect.minX
            }
            return a.rect.minY < b.rect.minY
        }
    }

    public static func format(blocks: [RecognizedTextBlock], mode: OCRReadingMode) -> String {
        guard !blocks.isEmpty else { return "" }
        let rows = groupIntoRows(blocks)

        switch mode {
        case .standard:
            return rows.map { row in
                row.map(\.text).joined(separator: " ")
            }.joined(separator: "\n")

        case .codeIndent:
            let baseX = rows.compactMap { $0.first?.rect.minX }.min() ?? 0
            let charWidths = blocks.compactMap { block -> CGFloat? in
                guard block.text.count >= 4 else { return nil }
                return block.rect.width / CGFloat(block.text.count)
            }
            let avgChar = max(6, charWidths.isEmpty ? 12 : charWidths.reduce(0, +) / CGFloat(charWidths.count))
            return rows.map { row in
                guard let first = row.first else { return "" }
                let indentCount = max(0, Int(((first.rect.minX - baseX) / avgChar).rounded()))
                let prefix = String(repeating: " ", count: min(indentCount, 40))
                return prefix + row.map(\.text).joined(separator: " ")
            }.joined(separator: "\n")

        case .tableMarkdown, .tableTSV:
            let grid = buildTableGrid(rows: rows)
            guard !grid.isEmpty else { return "" }
            if mode == .tableTSV {
                return grid.map { $0.joined(separator: "\t") }.joined(separator: "\n")
            }
            let colCount = grid.map(\.count).max() ?? 1
            let escaped = grid.map { row -> [String] in
                var padded = row.map { $0.replacingOccurrences(of: "|", with: "\\|") }
                while padded.count < colCount { padded.append("") }
                return padded
            }
            var lines: [String] = []
            lines.append("| " + escaped[0].joined(separator: " | ") + " |")
            lines.append("| " + Array(repeating: "---", count: colCount).joined(separator: " | ") + " |")
            for row in escaped.dropFirst() {
                lines.append("| " + row.joined(separator: " | ") + " |")
            }
            return lines.joined(separator: "\n")
        }
    }

    private static func groupIntoRows(_ blocks: [RecognizedTextBlock]) -> [[RecognizedTextBlock]] {
        let sorted = blocks.sorted { $0.rect.midY < $1.rect.midY }
        var rows: [[RecognizedTextBlock]] = []
        for block in sorted {
            if let lastIndex = rows.indices.last {
                let ref = rows[lastIndex][0]
                let tolerance = max(8, min(ref.rect.height, block.rect.height) * 0.6)
                if abs(ref.rect.midY - block.rect.midY) <= tolerance {
                    rows[lastIndex].append(block)
                    continue
                }
            }
            rows.append([block])
        }
        return rows.map { $0.sorted { $0.rect.minX < $1.rect.minX } }
    }

    private static func buildTableGrid(rows: [[RecognizedTextBlock]]) -> [[String]] {
        let allX = rows.flatMap { $0.map(\.rect.minX) }.sorted()
        guard let firstX = allX.first else { return [] }
        let avgHeight = max(12, rows.flatMap { $0 }.map(\.rect.height).reduce(0, +) / CGFloat(max(1, rows.flatMap { $0 }.count)))
        let colGap = avgHeight * 1.6

        var anchors: [CGFloat] = [firstX]
        for x in allX {
            if let last = anchors.last, x - last > colGap {
                anchors.append(x)
            }
        }
        return rows.map { row in
            var cells = Array(repeating: "", count: anchors.count)
            for item in row {
                let col = anchors.enumerated().min(by: { abs($0.element - item.rect.minX) < abs($1.element - item.rect.minX) })?.offset ?? 0
                cells[col] = cells[col].isEmpty ? item.text : cells[col] + " " + item.text
            }
            return cells
        }
    }

    private static func mergeUnique(_ incoming: [RecognizedTextBlock], into existing: inout [RecognizedTextBlock]) {
        for item in incoming {
            let duplicate = existing.contains { old in
                old.text == item.text && abs(old.rect.midY - item.rect.midY) < max(14, item.rect.height * 0.8)
                    && abs(old.rect.minX - item.rect.minX) < 32
            }
            if !duplicate { existing.append(item) }
        }
    }

    private static func mergeUniqueBarcodes(_ incoming: [DetectedBarcode], into existing: inout [DetectedBarcode]) {
        for item in incoming {
            let duplicate = existing.contains { old in
                old.payload == item.payload && abs(old.rect.midY - item.rect.midY) < 40
            }
            if !duplicate { existing.append(item) }
        }
    }

    private static func mergeUniqueSuggestions(_ incoming: [RedactionSuggestion], into existing: inout [RedactionSuggestion]) {
        for item in incoming {
            let duplicate = existing.contains { old in
                old.kind == item.kind && old.rect.intersects(item.rect)
            }
            if !duplicate { existing.append(item) }
        }
    }
}

public enum SmartRedactionDetector {
    public struct TextMatch: Equatable {
        public let kind: RedactionSuggestion.Kind
        public let range: Range<String.Index>
        public let matched: String

        public var maskedPreview: String {
            guard matched.count > 6 else { return String(repeating: "•", count: max(3, matched.count)) }
            let prefix = matched.prefix(2)
            let suffix = matched.suffix(2)
            return "\(prefix)••••\(suffix)"
        }
    }

    private static let credentialPatterns = [
        #"\b(?:sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z\-_]{30,})\b"#,
        #"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#,
        #"-----BEGIN (?:RSA |EC |OPENSSH |ENCRYPTED |DSA )?PRIVATE KEY-----"#
    ]

    private static let credentialExpressions = credentialPatterns.compactMap { try? NSRegularExpression(pattern: $0) }

    /// Checks for recognizable credentials before persisting clipboard text.
    public static func containsCredential(in text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return credentialExpressions.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    private static let patterns: [(RedactionSuggestion.Kind, String)] = credentialPatterns.map { (.secret, $0) } + [
        (.secret, #"(?i)(?:bearer|token|api[_-]?key|secret)\s*[:=]\s*[A-Za-z0-9_\-\.]{12,}"#),
        // Emails
        (.email, #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#),
        // CN mobile numbers (with optional separators)
        (.phone, #"(?<!\d)(?:\+?86[\s\-]?)?1[3-9]\d[\s\-]?\d{4}[\s\-]?\d{4}(?!\d)"#),
        // CN 18-digit Resident ID
        (.idNumber, #"(?<!\d)[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx](?!\d)"#)
    ]

    public static func detectMatches(in text: String) -> [TextMatch] {
        var found: [TextMatch] = []
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        // 1. Regex patterns for secrets, emails, CN phones, ID numbers
        for (kind, pattern) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: fullRange) {
                if let range = Range(match.range, in: text) {
                    appendIfNonOverlapping(TextMatch(kind: kind, range: range, matched: String(text[range])), to: &found)
                }
            }
        }

        // 2. NSDataDetector fallback for international phone numbers
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue) {
            for match in detector.matches(in: text, range: fullRange) {
                if let range = Range(match.range, in: text) {
                    let s = String(text[range])
                    let digits = s.filter(\.isNumber)
                    if digits.count >= 7 {
                        appendIfNonOverlapping(TextMatch(kind: .phone, range: range, matched: s), to: &found)
                    }
                }
            }
        }

        return found
    }

    private static func appendIfNonOverlapping(_ item: TextMatch, to list: inout [TextMatch]) {
        let overlaps = list.contains { $0.range.overlaps(item.range) }
        if !overlaps { list.append(item) }
    }
}

// MARK: - Local Script & Language Detection (for Reliable On-Device Translation)

public enum LanguageDetector {
    /// Detects a concrete BCP-47 language identifier (e.g. "zh-Hans", "en-US", "ja-JP", "ko-KR", "fr-FR", "de-DE")
    /// suitable for Apple's on-device TranslationSession.Configuration(source:target:).
    /// When text mixes Chinese and English (common in macOS screenshots), uses `targetIdentifier` as a tie-breaker
    /// so translating mixed text into English selects "zh-Hans" and translating into Chinese selects "en-US".
    public static func detectLanguageIdentifier(for text: String, targetIdentifier: String? = nil) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var hanCount = 0
        var kanaCount = 0
        var hangulCount = 0
        var latinCount = 0

        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                hanCount += 1
            } else if (0x3040...0x309F).contains(v) || (0x30A0...0x30FF).contains(v) {
                kanaCount += 1
            } else if (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) {
                hangulCount += 1
            } else if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v) || (0x00C0...0x024F).contains(v) {
                latinCount += 1
            }
        }

        if kanaCount >= 2 { return "ja-JP" }
        if hangulCount >= 2 { return "ko-KR" }

        let targetCanonical = targetIdentifier.map(canonicalCode(for:))

        // Mixed Chinese + Latin text (very common in technical / macOS UI screenshots).
        if hanCount > 0 && latinCount > 0 {
            if targetCanonical == "en", hanCount >= 1 {
                return "zh-Hans"
            }
            if targetCanonical == "zh-hans", latinCount >= 3, hanCount < latinCount {
                return "en-US"
            }
            return (hanCount * 2 >= latinCount) ? "zh-Hans" : "en-US"
        }

        if hanCount > 0 {
            return "zh-Hans"
        }

        if latinCount > 0 {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(trimmed)
            if let dominant = recognizer.dominantLanguage {
                switch dominant {
                case .french: return "fr-FR"
                case .german: return "de-DE"
                case .spanish: return "es-ES"
                case .italian: return "it-IT"
                case .portuguese: return "pt-BR"
                case .english: return "en-US"
                default: break
                }
            }
            return "en-US"
        }

        // Fall back to NLLanguageRecognizer for other scripts (Cyrillic, Arabic, etc.)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        if let dominant = recognizer.dominantLanguage, dominant != .undetermined {
            return dominant.rawValue
        }
        return nil
    }

    public static func canonicalCode(for identifier: String) -> String {
        let lower = identifier.lowercased()
        if lower.hasPrefix("zh") {
            if lower.contains("hant") || lower.contains("tw") || lower.contains("hk") {
                return "zh-hant"
            }
            return "zh-hans"
        }
        return String(lower.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? Substring(lower))
    }

    /// Returns true if the line contains at least one translatable letter or CJK/Kana/Hangul character.
    public static func containsTranslatableText(_ line: String) -> Bool {
        line.unicodeScalars.contains { scalar in
            CharacterSet.letters.contains(scalar)
        }
    }
}
