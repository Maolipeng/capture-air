import Darwin
import Foundation

public enum MediaExportProgress: Equatable, Sendable {
    case preparing
    case processing(fraction: Double?)
    case finalizing
}

/// Keeps any existing export in place until its complete replacement is ready.
package enum MediaExportFile {
    package static func checkVolume(for url: URL) throws {
        let components = url.standardizedFileURL.pathComponents
        guard components.count >= 3, components[1] == "Volumes" else { return }
        let root = URL(fileURLWithPath: "/Volumes", isDirectory: true).appending(path: components[2])
        let mounted = (try? root.resolvingSymlinksInPath().resourceValues(forKeys: [.isVolumeKey]).isVolume) == true
        guard mounted else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENODEV), userInfo: [NSFilePathErrorKey: root.path])
        }
    }

    package static func failureMessage(_ error: Error) -> String {
        var current = error as NSError
        while true {
            let cocoa = current.domain == NSCocoaErrorDomain ? CocoaError.Code(rawValue: current.code) : nil
            let posix = current.domain == NSPOSIXErrorDomain ? POSIXErrorCode(rawValue: Int32(truncatingIfNeeded: current.code)) : nil
            if cocoa == .fileWriteOutOfSpace || posix == .ENOSPC || posix == .EDQUOT {
                return L10n.t("磁盘空间不足。请释放空间或另选保存位置。", "The disk is full. Free some space or choose a different location.")
            }
            if posix == .ENODEV || posix == .ENXIO || posix == .ESTALE {
                return L10n.t("目标磁盘已断开。请重新连接后重试，或另选位置。", "The destination disk is offline. Reconnect it or choose a different location.")
            }
            if cocoa == .fileWriteNoPermission || cocoa == .fileWriteVolumeReadOnly || [.EACCES, .EPERM, .EROFS].contains(posix) {
                return L10n.t("目标位置无法写入。请检查权限或另选位置。", "The destination is unwritable. Check permissions or choose a different location.")
            }
            if cocoa == .fileNoSuchFile || cocoa == .fileReadNoSuchFile || posix == .ENOENT {
                return L10n.t("找不到源文件或目标文件夹。请检查路径后重试。", "The source file or destination folder is missing. Verify the path and retry.")
            }
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError, underlying !== current else {
                return error.localizedDescription
            }
            current = underlying
        }
    }

    package static func stagingURL(for destination: URL) -> URL {
        let extensionPart = destination.pathExtension.isEmpty ? "" : ".\(destination.pathExtension)"
        return destination.deletingLastPathComponent().appending(path: ".capture-air-\(UUID())\(extensionPart)")
    }

    package static func publish(_ staging: URL, to destination: URL, overwrite: Bool = true) throws {
        try Task.checkCancellation()
        try checkVolume(for: destination)
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if overwrite, fm.fileExists(atPath: destination.path, isDirectory: &isDirectory), isDirectory.boolValue {
            throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSFilePathErrorKey: destination.path])
        }
        let errorCode = staging.withUnsafeFileSystemRepresentation { source in
            destination.withUnsafeFileSystemRepresentation { target in
                guard let source, let target else { return EINVAL }
                let status = overwrite ? rename(source, target) : renamex_np(source, target, UInt32(RENAME_EXCL))
                return status == 0 ? 0 : errno
            }
        }
        if errorCode == EEXIST {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination.path])
        }
        if errorCode != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errorCode), userInfo: [NSFilePathErrorKey: destination.path])
        }
    }

    package static func write(_ data: Data, to destination: URL, overwrite: Bool = true) throws {
        try checkVolume(for: destination)
        let staging = stagingURL(for: destination)
        defer { try? FileManager.default.removeItem(at: staging) }
        try Task.checkCancellation()
        try data.write(to: staging)
        try publish(staging, to: destination, overwrite: overwrite)
    }

    package static func copy(
        from source: URL, to destination: URL, progress: @Sendable (MediaExportProgress) -> Void
    ) throws {
        try checkVolume(for: destination)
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
