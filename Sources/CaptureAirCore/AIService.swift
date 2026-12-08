import CoreGraphics
import Foundation
import Security

public enum KeychainStore {
    private static let service = "com.captureair.ai"

    public static func saveKey(_ key: String, account: String) -> Bool {
        let data = Data(key.utf8)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var addQuery = query
        addQuery[kSecValueData] = data
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    public static func readKey(account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func deleteKey(account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

public struct AIProviderConfig: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var endpointURL: String
    public var model: String
    public var supportsVision: Bool
    public var supportsStreaming: Bool
    public var timeoutSeconds: Double
    public var maxTokens: Int

    public init(
        id: UUID = UUID(),
        name: String = L10n.t("OpenAI 兼容服务", "OpenAI-Compatible Service"),
        endpointURL: String = "https://api.openai.com/v1/chat/completions",
        model: String = "gpt-4o-mini",
        supportsVision: Bool = true,
        supportsStreaming: Bool = true,
        timeoutSeconds: Double = 45,
        maxTokens: Int = 1200
    ) {
        self.id = id
        self.name = name
        self.endpointURL = endpointURL
        self.model = model
        self.supportsVision = supportsVision
        self.supportsStreaming = supportsStreaming
        self.timeoutSeconds = timeoutSeconds
        self.maxTokens = maxTokens
    }

    public var hostDomain: String {
        URL(string: endpointURL)?.host ?? endpointURL
    }

    public var isValidHTTPS: Bool {
        guard let url = URL(string: endpointURL), let scheme = url.scheme?.lowercased(), url.host != nil else {
            return false
        }
        guard url.user == nil, url.password == nil, let host = url.host?.lowercased(), !host.isEmpty else { return false }
        return scheme == "https" || (scheme == "http" && (host == "localhost" || host == "127.0.0.1"))
    }
}

public struct AIPromptPreset: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var prompt: String

    public init(id: UUID = UUID(), title: String, prompt: String) {
        self.id = id
        self.title = title
        self.prompt = prompt
    }

    public static var defaults: [AIPromptPreset] {
        [
            AIPromptPreset(
                title: L10n.t("解释图片", "Explain Screenshot"),
                prompt: L10n.t("请清晰概括这张截图中的核心内容、界面结构或报错原因，并给出可执行建议。", "Clearly summarize the main content, UI layout, or error shown in this screenshot, and suggest actionable next steps.")
            ),
            AIPromptPreset(
                title: L10n.t("提取要点", "Key Takeaways"),
                prompt: L10n.t("请将以下内容提炼为 3–5 条精炼要点，保留关键数字与专有名词。", "Distill the content below into 3–5 concise bullet points, preserving key numbers and proper nouns.")
            ),
            AIPromptPreset(
                title: L10n.t("概括会议", "Summarize Notes"),
                prompt: L10n.t("请按「核心结论 / 待办事项 / 风险问题」三段整理以下记录。", "Organize the notes below into three sections: Key Decisions, Action Items, and Open Risks.")
            ),
            AIPromptPreset(
                title: L10n.t("代码解释与排查", "Explain & Debug Code"),
                prompt: L10n.t("请分析这段代码或日志的逻辑、潜在 Bug 以及修复建议。", "Analyze this code or log snippet, identify potential bugs, and propose a fix.")
            )
        ]
    }
}

public enum AIServiceError: LocalizedError, Sendable {
    case invalidEndpoint
    case missingAPIKey
    case httpStatus(Int, String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: L10n.t("模型服务地址无效（仅允许 HTTPS 或本机 localhost）。", "Invalid endpoint URL (only HTTPS or localhost is allowed).")
        case .missingAPIKey: L10n.t("未配置 API 密钥，请在「服务设置」中保存到系统钥匙串。", "API key is missing. Save it in Provider Settings (stored in macOS Keychain).")
        case .httpStatus(let code, let detail):
            switch code {
            case 401, 403: L10n.t("认证失败（HTTP \(code)），请检查 API 密钥。", "Authentication failed (HTTP \(code)). Check your API key.")
            case 429: L10n.t("请求被限流（HTTP 429），请稍后重试。", "Rate limited (HTTP 429). Please try again shortly.")
            default: L10n.t("服务返回错误（HTTP \(code)）：\(detail)", "Provider error (HTTP \(code)): \(detail)")
            }
        case .emptyResponse: L10n.t("模型未返回有效内容。", "The model returned an empty response.")
        }
    }
}

public struct SanitizedImagePayload: Sendable {
    public let jpegData: Data
    public let width: Int
    public let height: Int

    public var base64DataURL: String {
        "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
    }
}

// Never follow redirects: the approved endpoint is the only destination for screenshot data and credentials.
private final class AIEndpointSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public enum AIServiceClient {
    /// Scales image down to `maxLongEdge` and re-encodes into a fresh sRGB JPEG,
    /// stripping all EXIF and source file metadata before external transmission.
    public static func sanitizeImageForUpload(_ image: CGImage, maxLongEdge: Int = 1536, quality: CGFloat = 0.82) throws -> SanitizedImagePayload {
        let w = image.width
        let h = image.height
        let longest = max(w, h)
        let ratio = longest > maxLongEdge ? CGFloat(maxLongEdge) / CGFloat(longest) : 1.0
        let targetW = max(1, Int((CGFloat(w) * ratio).rounded()))
        let targetH = max(1, Int((CGFloat(h) * ratio).rounded()))

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: targetW, height: targetH, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw CaptureError.unableToRender }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let clean = ctx.makeImage() else { throw CaptureError.unableToRender }

        let jpeg = try ImageDocument.encode(clean, format: .jpeg, jpegQuality: quality)
        return SanitizedImagePayload(jpegData: jpeg, width: targetW, height: targetH)
    }

    /// Sends a confirmed chat completion request to an OpenAI-compatible HTTPS endpoint.
    /// Streams incremental text deltas via `onDelta` when `config.supportsStreaming` is enabled.
    public static func send(
        config: AIProviderConfig,
        apiKey: String,
        prompt: String,
        textContext: String?,
        imagePayload: SanitizedImagePayload?,
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        guard config.isValidHTTPS, let url = URL(string: config.endpointURL) else {
            throw AIServiceError.invalidEndpoint
        }
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw AIServiceError.missingAPIKey }

        var contentParts: [[String: Any]] = []
        var fullPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if let textContext, !textContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fullPrompt += "\n\n---\n\(textContext)"
        }
        contentParts.append(["type": "text", "text": fullPrompt])

        if config.supportsVision, let imagePayload {
            contentParts.append([
                "type": "image_url",
                "image_url": ["url": imagePayload.base64DataURL]
            ])
        }

        let userMessage: [String: Any] = (contentParts.count == 1)
            ? ["role": "user", "content": fullPrompt]
            : ["role": "user", "content": contentParts]

        let body: [String: Any] = [
            "model": config.model,
            "max_tokens": config.maxTokens,
            "stream": config.supportsStreaming,
            "messages": [userMessage]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = max(10, config.timeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.urlCache = nil
        sessionConfig.httpCookieStorage = nil
        sessionConfig.httpShouldSetCookies = false
        sessionConfig.urlCredentialStorage = nil
        let session = URLSession(configuration: sessionConfig, delegate: AIEndpointSessionDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        if config.supportsStreaming {
            let (bytes, response) = try await session.bytes(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                var errBody = ""
                for try await line in bytes.lines {
                    errBody += line
                    if errBody.count > 240 { break }
                }
                throw AIServiceError.httpStatus(http.statusCode, errBody)
            }

            var accumulated = ""
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                if let delta = extractStreamDelta(from: payload), !delta.isEmpty {
                    accumulated += delta
                    onDelta(delta)
                }
            }
            guard !accumulated.isEmpty else { throw AIServiceError.emptyResponse }
            return accumulated
        } else {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                let text = String(data: data.prefix(240), encoding: .utf8) ?? ""
                throw AIServiceError.httpStatus(http.statusCode, text)
            }
            guard let text = extractFullContent(from: data), !text.isEmpty else {
                throw AIServiceError.emptyResponse
            }
            onDelta(text)
            return text
        }
    }

    public static func extractStreamDelta(from jsonLine: String) -> String? {
        guard let data = jsonLine.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let delta = choices.first?["delta"] as? [String: Any],
              let content = delta["content"] as? String else { return nil }
        return content
    }

    public static func extractFullContent(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let msg = choices.first?["message"] as? [String: Any],
              let content = msg["content"] as? String else { return nil }
        return content
    }
}
