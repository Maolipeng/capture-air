import Foundation

public enum ProjectKitNamingPreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case orderedProject
    case compactDash
    case dateArchived
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .orderedProject: L10n.t("序号 + 项目 + 备注", "Index + Project + Label")
        case .compactDash: L10n.t("项目 - 序号", "Project - Index")
        case .dateArchived: L10n.t("日期 + 序号 + 项目", "Date + Index + Project")
        case .custom: L10n.t("自定义模板", "Custom Template")
        }
    }

    public var defaultTemplate: String {
        switch self {
        case .orderedProject: "{index}_{project}_{label}"
        case .compactDash: "{project}-{index}-{label}"
        case .dateArchived: "{date}_{index}_{project}_{label}"
        case .custom: "{index}_{project}_{label}"
        }
    }

    public var exampleText: String {
        switch self {
        case .orderedProject: L10n.t("01_登录页改版_首页导航.png", "01_LoginRedesign_Navbar.png")
        case .compactDash: L10n.t("登录页改版-01-首页导航.png", "LoginRedesign-01-Navbar.png")
        case .dateArchived: L10n.t("20261207_01_登录页改版_首页导航.png", "20261207_01_LoginRedesign_Navbar.png")
        case .custom: L10n.t("支持 {index} {project} {label} {type} {date} {app}", "Tokens: {index} {project} {label} {type} {date} {app}")
        }
    }
}

public enum ProjectKitExportLayout: String, Codable, CaseIterable, Sendable, Identifiable {
    case flat
    case groupedByMedia

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .flat: L10n.t("平铺在同一目录", "Flat Folder")
        case .groupedByMedia: L10n.t("按图片 / 视频分目录", "Group by Images / Videos")
        }
    }
}

public struct ProjectKit: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var namingPreset: ProjectKitNamingPreset
    public var customTemplate: String
    public var isArchived: Bool
    public let createdAt: Date
    public var updatedAt: Date
    public var itemCount: Int
    public var totalBytes: Int64

    public init(
        id: UUID = UUID(),
        name: String,
        namingPreset: ProjectKitNamingPreset = .orderedProject,
        customTemplate: String = "{index}_{project}_{label}",
        isArchived: Bool = false,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        itemCount: Int = 0,
        totalBytes: Int64 = 0
    ) {
        self.id = id
        self.name = name
        self.namingPreset = namingPreset
        self.customTemplate = customTemplate
        self.isArchived = isArchived
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.itemCount = itemCount
        self.totalBytes = totalBytes
    }

    public var activeTemplate: String {
        if namingPreset == .custom {
            let trimmed = customTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? ProjectKitNamingPreset.orderedProject.defaultTemplate : trimmed
        }
        return namingPreset.defaultTemplate
    }
}

public struct ProjectKitItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kitID: UUID
    public let assetID: UUID
    public var sortOrder: Int
    public var label: String
    public var note: String
    public let createdAt: Date
    public let asset: LibraryAsset

    public init(
        id: UUID = UUID(),
        kitID: UUID,
        assetID: UUID,
        sortOrder: Int,
        label: String = "",
        note: String = "",
        createdAt: Date = .now,
        asset: LibraryAsset
    ) {
        self.id = id
        self.kitID = kitID
        self.assetID = assetID
        self.sortOrder = sortOrder
        self.label = label
        self.note = note
        self.createdAt = createdAt
        self.asset = asset
    }

    public var fileExtension: String {
        let ext = (asset.fileName as NSString).pathExtension.lowercased()
        if !ext.isEmpty { return ext }
        return asset.kind == .recording ? "mp4" : "png"
    }

    public var isVideo: Bool {
        let ext = fileExtension
        return asset.kind == .recording && ext != "gif"
    }

    public var isImageOrGIF: Bool {
        let ext = fileExtension
        return ["png", "jpg", "jpeg", "webp", "gif", "heic", "tiff", "bmp"].contains(ext)
    }
}

public enum ProjectKitExporter {
    public struct ExportedEntry: Sendable, Equatable {
        public let position: Int
        public let item: ProjectKitItem
        public let fileName: String
        public let relativePath: String
    }

    /// Strips filesystem-unsafe characters and trims redundant separators.
    public static func sanitizeSegment(_ raw: String) -> String {
        let illegal = CharacterSet(charactersIn: "/:\\*?\"<>|\n\r\t")
        let stripped = raw.unicodeScalars.map { illegal.contains($0) ? " " : String($0) }.joined()
        let collapsed = stripped
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        return collapsed.trimmingCharacters(in: CharacterSet(charactersIn: "._- "))
    }

    /// Formats a clean, deterministic export filename for an item at 1-based `position`.
    public static func formatFilename(
        kit: ProjectKit,
        item: ProjectKitItem,
        position: Int,
        totalCount: Int = 99
    ) -> String {
        let digits = totalCount >= 100 ? 3 : 2
        let indexStr = String(format: "%0\(digits)d", max(1, position))
        let projectStr = sanitizeSegment(kit.name)
        let explicitLabel = sanitizeSegment(item.label)
        let typeStr = defaultTypeLabel(for: item)
        let appStr = sanitizeSegment(item.asset.sourceApp ?? "")

        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd"
        let dateStr = df.string(from: item.createdAt)

        // When label is empty in default presets, fall back to kind + app (e.g. 截图_Safari) for orderedProject,
        // or omit cleanly for compactDash / dateArchived so filenames stay tidy.
        let resolvedLabel: String
        if !explicitLabel.isEmpty {
            resolvedLabel = explicitLabel
        } else if kit.namingPreset == .orderedProject {
            resolvedLabel = appStr.isEmpty ? typeStr : "\(typeStr)_\(appStr)"
        } else {
            resolvedLabel = ""
        }

        var stem = kit.activeTemplate
            .replacingOccurrences(of: "{index}", with: indexStr)
            .replacingOccurrences(of: "{project}", with: projectStr.isEmpty ? L10n.t("项目物料", "ProjectKit") : projectStr)
            .replacingOccurrences(of: "{label}", with: resolvedLabel)
            .replacingOccurrences(of: "{type}", with: typeStr)
            .replacingOccurrences(of: "{date}", with: dateStr)
            .replacingOccurrences(of: "{app}", with: appStr)

        // Collapse duplicate separators introduced when an optional placeholder like {label} or {app} is empty.
        while stem.contains("__") { stem = stem.replacingOccurrences(of: "__", with: "_") }
        while stem.contains("--") { stem = stem.replacingOccurrences(of: "--", with: "-") }
        stem = stem.replacingOccurrences(of: "_-", with: "_")
        stem = stem.replacingOccurrences(of: "-_", with: "_")
        stem = stem.trimmingCharacters(in: CharacterSet(charactersIn: "._- "))
        if stem.isEmpty {
            stem = "\(indexStr)_\(typeStr)"
        }
        return "\(stem).\(item.fileExtension)"
    }

    private static func defaultTypeLabel(for item: ProjectKitItem) -> String {
        let ext = item.fileExtension
        if ext == "gif" { return "GIF" }
        return item.asset.kind.title
    }

    private static func subdirName(for item: ProjectKitItem) -> String {
        let ext = item.fileExtension
        if ext == "gif" || item.isImageOrGIF { return "images" }
        if item.isVideo || ["mp4", "mov", "m4v"].contains(ext) { return "videos" }
        return "files"
    }

    /// Exports all kit assets into a clean folder with sequential filenames and optional Markdown manifest.
    @discardableResult
    public static func exportFolder(
        kit: ProjectKit,
        items: [ProjectKitItem],
        store: LibraryStore,
        to destinationFolder: URL,
        layout: ProjectKitExportLayout = .flat,
        includeMarkdownManifest: Bool = true
    ) throws -> [ExportedEntry] {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationFolder.path) {
            try fm.removeItem(at: destinationFolder)
        }
        try fm.createDirectory(at: destinationFolder, withIntermediateDirectories: true)

        var usedRelPaths = Set<String>()
        var entries: [ExportedEntry] = []

        for (offset, item) in items.enumerated() {
            let position = offset + 1
            let sourceURL = store.assetURL(for: item.asset)
            guard fm.fileExists(atPath: sourceURL.path) else { continue }

            let baseName = formatFilename(kit: kit, item: item, position: position, totalCount: items.count)
            let folderPrefix = layout == .groupedByMedia ? "\(subdirName(for: item))/" : ""

            var candidateName = baseName
            var relPath = folderPrefix + candidateName
            var dedup = 2
            while usedRelPaths.contains(relPath.lowercased()) {
                let stem = (baseName as NSString).deletingPathExtension
                let ext = (baseName as NSString).pathExtension
                candidateName = "\(stem)-\(dedup).\(ext)"
                relPath = folderPrefix + candidateName
                dedup += 1
            }
            usedRelPaths.insert(relPath.lowercased())

            let targetURL = destinationFolder.appending(path: relPath)
            let parentDir = targetURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: parentDir.path) {
                try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            }
            try fm.copyItem(at: sourceURL, to: targetURL)
            entries.append(ExportedEntry(position: position, item: item, fileName: candidateName, relativePath: relPath))
        }

        if includeMarkdownManifest {
            let md = generateMarkdownManifest(kit: kit, entries: entries)
            let mdURL = destinationFolder.appending(path: "README.md")
            try Data(md.utf8).write(to: mdURL, options: .atomic)
        }

        return entries
    }

    /// Exports all kit assets into a clean ZIP archive preserving folder hierarchy and optional Markdown manifest.
    @discardableResult
    public static func exportZip(
        kit: ProjectKit,
        items: [ProjectKitItem],
        store: LibraryStore,
        to destinationZip: URL,
        layout: ProjectKitExportLayout = .flat,
        includeMarkdownManifest: Bool = true
    ) throws -> [ExportedEntry] {
        let fm = FileManager.default
        let stagingRoot = fm.temporaryDirectory.appending(path: "capture-air-kit-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: stagingRoot) }

        let folderTitle = sanitizeSegment(kit.name).isEmpty ? L10n.t("项目物料包", "ProjectKit") : sanitizeSegment(kit.name)
        let stagedFolder = stagingRoot.appending(path: folderTitle, directoryHint: .isDirectory)
        let entries = try exportFolder(
            kit: kit,
            items: items,
            store: store,
            to: stagedFolder,
            layout: layout,
            includeMarkdownManifest: includeMarkdownManifest
        )

        if fm.fileExists(atPath: destinationZip.path) {
            try fm.removeItem(at: destinationZip)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", stagedFolder.path, destinationZip.path]
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw LibraryStoreError.fileWriteFailed(L10n.t("无法创建 ZIP 物料包（ditto 退出码 \(proc.terminationStatus)）。", "Failed to create ZIP archive (ditto exit \(proc.terminationStatus))."))
        }
        return entries
    }

    /// Generates an ordered, ready-to-paste Markdown manifest referencing all exported assets.
    public static func generateMarkdownManifest(kit: ProjectKit, entries: [ExportedEntry]) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"

        var lines: [String] = [
            "# \(kit.name)",
            "",
            L10n.t(
                "> 导出时间：\(df.string(from: .now)) ｜ 共 \(entries.count) 份物料 ｜ 由「拾屏 Capture Air」项目物料集自动整理",
                "> Exported: \(df.string(from: .now)) | \(entries.count) assets | Organized by Capture Air Project Kits"
            ),
            "",
            L10n.t("## 物料清单", "## Asset Manifest"),
            "",
            L10n.t("| 序号 | 名称 / 备注 | 类型 | 文件 |", "| # | Name / Label | Type | File |"),
            "| --- | --- | --- | --- |"
        ]

        for entry in entries {
            let idx = String(format: "%02d", entry.position)
            let displayTitle = entry.item.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? entry.item.asset.title
                : entry.item.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let kindLabel = defaultTypeLabel(for: entry.item)
            lines.append("| \(idx) | \(displayTitle.replacingOccurrences(of: "|", with: "\\|")) | \(kindLabel) | `\(entry.relativePath)` |")
        }

        lines.append("")
        lines.append(L10n.t("## 图文详情", "## Visual Details"))
        lines.append("")

        for entry in entries {
            let idx = String(format: "%02d", entry.position)
            let displayTitle = entry.item.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? entry.fileName
                : entry.item.label.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append("### \(idx). \(displayTitle)")
            lines.append("")
            let note = entry.item.note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty {
                lines.append(note)
                lines.append("")
            }
            let encodedPath = entry.relativePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entry.relativePath
            if entry.item.isImageOrGIF {
                lines.append("![\(displayTitle)](\(encodedPath))")
            } else {
                lines.append("📎 [\(entry.fileName)](\(encodedPath))")
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }
}
