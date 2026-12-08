import Foundation

public struct FeedbackDraft: Sendable, Equatable {
    public var title: String
    public var symptom: String
    public var reproSteps: String
    public var expectedResult: String

    public var includeAppName: Bool
    public var includeAppVersion: Bool
    public var includeOSVersion: Bool
    public var includeTimestamp: Bool

    public var appName: String?
    public var appVersion: String?
    public var osVersion: String
    public var timestamp: Date

    public init(
        title: String = "",
        symptom: String = "",
        reproSteps: String = "",
        expectedResult: String = "",
        includeAppName: Bool = false,
        includeAppVersion: Bool = false,
        includeOSVersion: Bool = false,
        includeTimestamp: Bool = false,
        appName: String? = nil,
        appVersion: String? = nil,
        osVersion: String = ProcessInfo.processInfo.operatingSystemVersionString,
        timestamp: Date = .now
    ) {
        self.title = title
        self.symptom = symptom
        self.reproSteps = reproSteps
        self.expectedResult = expectedResult
        self.includeAppName = includeAppName
        self.includeAppVersion = includeAppVersion
        self.includeOSVersion = includeOSVersion
        self.includeTimestamp = includeTimestamp
        self.appName = appName
        self.appVersion = appVersion
        self.osVersion = osVersion
        self.timestamp = timestamp
    }

    public func renderMarkdown(imageFilename: String = "screenshot.png") -> String {
        var lines: [String] = []
        let heading = title.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append("# \(heading.isEmpty ? L10n.t("问题反馈", "Bug Report") : heading)")
        lines.append("")

        var envLines: [String] = []
        if includeAppName, let appName, !appName.isEmpty {
            envLines.append(L10n.t("- **来源应用**：\(appName)", "- **Source App**: \(appName)"))
        }
        if includeAppVersion, let appVersion, !appVersion.isEmpty {
            envLines.append(L10n.t("- **应用版本**：\(appVersion)", "- **App Version**: \(appVersion)"))
        }
        if includeOSVersion, !osVersion.isEmpty {
            envLines.append(L10n.t("- **系统版本**：\(osVersion)", "- **macOS Version**: \(osVersion)"))
        }
        if includeTimestamp {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
            envLines.append(L10n.t("- **记录时间**：\(fmt.string(from: timestamp))", "- **Timestamp**: \(fmt.string(from: timestamp))"))
        }
        if !envLines.isEmpty {
            lines.append(L10n.t("## 环境信息", "## Environment"))
            lines.append("")
            lines.append(contentsOf: envLines)
            lines.append("")
        }

        let emptyPlaceholder = L10n.t("（未填写）", "(Not provided)")
        lines.append(L10n.t("## 现象", "## Symptom"))
        lines.append("")
        let s = symptom.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append(s.isEmpty ? emptyPlaceholder : s)
        lines.append("")

        lines.append(L10n.t("## 复现步骤", "## Steps to Reproduce"))
        lines.append("")
        let r = reproSteps.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append(r.isEmpty ? emptyPlaceholder : r)
        lines.append("")

        lines.append(L10n.t("## 预期结果", "## Expected Result"))
        lines.append("")
        let e = expectedResult.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append(e.isEmpty ? emptyPlaceholder : e)
        lines.append("")

        lines.append(L10n.t("## 截图附件", "## Screenshot"))
        lines.append("")
        lines.append("![\(L10n.t("问题截图", "Screenshot"))](./\(imageFilename))")
        lines.append("")
        return lines.joined(separator: "\n")
    }
}

public enum FeedbackBundleExporter {
    public struct ExportedBundle: Sendable {
        public let folderURL: URL
        public let imageURL: URL
        public let markdownURL: URL
    }

    public static func exportFolder(
        draft: FeedbackDraft,
        pngData: Data,
        to directoryURL: URL
    ) throws -> ExportedBundle {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
        let imageURL = directoryURL.appending(path: "screenshot.png")
        let markdownURL = directoryURL.appending(path: "feedback.md")
        try pngData.write(to: imageURL, options: .atomic)
        let markdown = draft.renderMarkdown(imageFilename: "screenshot.png")
        try Data(markdown.utf8).write(to: markdownURL, options: .atomic)
        return ExportedBundle(folderURL: directoryURL, imageURL: imageURL, markdownURL: markdownURL)
    }

    public static func exportZip(
        draft: FeedbackDraft,
        pngData: Data,
        to zipURL: URL
    ) throws -> URL {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: "capture-air-feedback-\(UUID())", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: staging) }
        let folderName = zipURL.deletingPathExtension().lastPathComponent
        let bundleDir = staging.appending(path: folderName, directoryHint: .isDirectory)
        _ = try exportFolder(draft: draft, pngData: pngData, to: bundleDir)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", bundleDir.path, zipURL.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CaptureError.unableToRender
        }
        return zipURL
    }
}
