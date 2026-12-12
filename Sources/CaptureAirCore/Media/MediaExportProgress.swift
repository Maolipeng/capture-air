import Foundation

public enum MediaExportProgress: Equatable, Sendable {
    case preparing
    case processing(fraction: Double?)
    case finalizing
}

/// Keeps any existing export in place until its complete replacement is ready.
package enum MediaExportFile {
    package static func stagingURL(for destination: URL) -> URL {
        let extensionPart = destination.pathExtension.isEmpty ? "" : ".\(destination.pathExtension)"
        return destination.deletingLastPathComponent().appending(path: ".capture-air-\(UUID())\(extensionPart)")
    }

    package static func publish(_ staging: URL, to destination: URL) throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: destination.path, isDirectory: &isDirectory) {
            guard !isDirectory.boolValue else {
                throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSFilePathErrorKey: destination.path])
            }
            _ = try fm.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
    }

    package static func write(_ data: Data, to destination: URL) throws {
        let staging = stagingURL(for: destination)
        defer { try? FileManager.default.removeItem(at: staging) }
        try Task.checkCancellation()
        try data.write(to: staging)
        try publish(staging, to: destination)
    }

    package static func copy(
        from source: URL, to destination: URL, progress: @Sendable (MediaExportProgress) -> Void
    ) throws {
        let staging = stagingURL(for: destination)
        defer { try? FileManager.default.removeItem(at: staging) }
        try Task.checkCancellation()
        _ = FileManager.default.createFile(atPath: staging.path, contents: nil)
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: staging)
        defer { try? writer.close() }
        let total = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        var copied = 0
        var lastPercent = -1
        while let chunk = try reader.read(upToCount: 2 * 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            try writer.write(contentsOf: chunk)
            copied += chunk.count
            if total > 0 {
                let fraction = min(1, Double(copied) / Double(total))
                let percent = Int(fraction * 100)
                if percent != lastPercent {
                    progress(.processing(fraction: fraction))
                    lastPercent = percent
                }
            }
        }
        try writer.close()
        progress(.finalizing)
        try publish(staging, to: destination)
    }
}
