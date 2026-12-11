import CryptoKit
import Foundation

/// Reads only the fixed paths in the format, relative to an opened package directory.
struct EvidencePackage {
    static let manifestName = "manifest.json"
    static let annotationsName = "annotations.json"
    static let originalsName = "originals"
    static let timestampsName = "timestamps"
    static let requestName = "request.tsq"
    static let maximumTimestamps = 32
    private static let replyNames = ["response.tsr", "token.tst", "external.tsr", "external.tst"]

    /// The first stamp retains the original layout. Additional stamps have independent folders.
    struct TimestampLocation: Sendable {
        var directoryName: String?
        var id: String { directoryName ?? "legacy" }
        var relativePath: String {
            directoryName.map { "\(EvidencePackage.timestampsName)/\($0)" } ?? EvidencePackage.timestampsName
        }
    }

    struct TimestampEntry {
        let location: TimestampLocation
        let material: Result<TimestampMaterial, EvidenceError>
    }

    struct TimestampMaterial {
        let query: Data?
        let reply: Data
        let name: String

        init(query: Data?, reply: Data) throws {
            let isToken = try EvidenceTimestampProtocol.isBareToken(reply)
            let stem = query == nil ? "external" : (isToken ? "token" : "response")
            self.init(query: query, reply: reply, name: stem + (isToken ? ".tst" : ".tsr"))
        }

        fileprivate init(query: Data?, reply: Data, name: String) {
            self.query = query
            self.reply = reply
            self.name = name
        }

        func write(to directory: URL) throws {
            try query?.write(to: directory.appending(path: EvidencePackage.requestName), options: .withoutOverwriting)
            try reply.write(to: directory.appending(path: name), options: .withoutOverwriting)
        }
    }

    private let directory: FileHandle

    init(_ url: URL) throws {
        guard url.isFileURL else { throw EvidenceError.invalidPackage }
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw EvidenceError.invalidPackage }
        directory = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    func manifest() throws -> (EvidenceManifest, Data) {
        let bytes = try read(Self.manifestName, from: directory, limit: EvidenceManifest.maximumSize)
        return (try EvidenceManifest.decode(bytes), bytes)
    }

    func annotations() -> EvidenceAnnotations? {
        guard Self.contains(Self.annotationsName, in: directory),
              let bytes = try? read(Self.annotationsName, from: directory, limit: EvidenceAnnotations.maximumSize) else {
            return nil
        }
        return try? EvidenceAnnotations.decode(bytes)
    }

    func hasTimestampDirectory() -> Bool {
        var attributes = stat()
        return fstatat(directory.fileDescriptor, Self.timestampsName, &attributes, AT_SYMLINK_NOFOLLOW) == 0
    }

    func timestampEntries() throws -> [TimestampEntry] {
        guard let timestamps = try openDirectory(Self.timestampsName, optional: true) else { return [] }
        let additional = try Self.timestampDirectories(in: timestamps)
        let hasLegacy = Self.replyNames.contains { Self.contains($0, in: timestamps) }
            || Self.contains(Self.requestName, in: timestamps)
        var entries: [TimestampEntry] = []
        if hasLegacy || additional.isEmpty {
            entries.append(try timestampEntry(.init(), in: timestamps))
        }
        for name in additional {
            let location = TimestampLocation(directoryName: name)
            let fd = openat(timestamps.fileDescriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if fd >= 0 {
                let folder = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                entries.append(try timestampEntry(location, in: folder))
            } else {
                entries.append(TimestampEntry(location: location, material: .failure(.incompleteTimestamp)))
            }
        }
        guard entries.count <= Self.maximumTimestamps else { throw EvidenceError.tooManyTimestamps }
        return entries
    }

    private static func timestampDirectories(in folder: FileHandle) throws -> [String] {
        let descriptor = dup(folder.fileDescriptor)
        guard descriptor >= 0 else { throw EvidenceError.invalidPackage }
        guard let stream = fdopendir(descriptor) else {
            close(descriptor)
            throw EvidenceError.invalidPackage
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw EvidenceError.invalidPackage }
                break
            }
            try Task.checkCancellation()
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: length + 1) {
                    String(cString: $0)
                }
            }
            if UUID(uuidString: name)?.uuidString == name {
                names.append(name)
                guard names.count <= maximumTimestamps else { throw EvidenceError.tooManyTimestamps }
            }
        }
        return names.sorted()
    }

    private func timestampEntry(_ location: TimestampLocation, in folder: FileHandle) throws -> TimestampEntry {
        let material: Result<TimestampMaterial, EvidenceError>
        do {
            let names = Self.replyNames.filter { Self.contains($0, in: folder) }
            guard names.count == 1, let name = names.first else { throw EvidenceError.incompleteTimestamp }
            let query: Data?
            if name.hasPrefix("external.") {
                guard !Self.contains(Self.requestName, in: folder) else { throw EvidenceError.incompleteTimestamp }
                query = nil
            } else {
                query = try read(Self.requestName, from: folder, limit: 4096)
            }
            let reply = try read(name, from: folder, limit: EvidenceTimestampProtocol.maximumReplySize)
            material = .success(TimestampMaterial(query: query, reply: reply, name: name))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            material = .failure(.incompleteTimestamp)
        }
        return TimestampEntry(location: location, material: material)
    }

    func verifyFiles(_ manifest: EvidenceManifest, copyingTo destination: URL? = nil) throws {
        guard let originals = try openDirectory(Self.originalsName, optional: true) else {
            throw EvidenceError.missingFile(manifest.files[0].name)
        }
        for file in manifest.files {
            try Task.checkCancellation()
            let name = String(file.path.dropFirst(Self.originalsName.count + 1))
            let descriptor = openat(originals.fileDescriptor, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            if descriptor < 0 {
                if errno == ENOENT { throw EvidenceError.missingFile(file.name) }
                throw EvidenceError.invalidPackage
            }
            let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            let copy = destination?.appending(path: file.path)
            let result = try Self.digest(input, displayName: file.name, maximumSize: file.size, copyingTo: copy)
            guard result.size == file.size, result.hash == file.sha256 else {
                throw EvidenceError.changedFile(file.name)
            }
        }
    }

    static func archiveFile(_ original: URL, to destination: URL) throws -> (size: UInt64, hash: String) {
        let descriptor = open(original.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw EvidenceError.invalidInput(original.lastPathComponent) }
        let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        return try digest(input, displayName: original.lastPathComponent, copyingTo: destination)
    }

    static func readExternalFile(_ url: URL, maximumSize: Int) throws -> Data {
        guard url.isFileURL else { throw EvidenceError.invalidInput(url.lastPathComponent) }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw EvidenceError.invalidInput(url.lastPathComponent) }
        return try readFile(descriptor, name: url.lastPathComponent, limit: maximumSize)
    }

    private func openDirectory(_ name: String, optional: Bool) throws -> FileHandle? {
        let descriptor = openat(directory.fileDescriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if optional, descriptor < 0, errno == ENOENT { return nil }
        guard descriptor >= 0 else { throw EvidenceError.invalidPackage }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private func read(_ name: String, from folder: FileHandle, limit: Int) throws -> Data {
        let descriptor = openat(folder.fileDescriptor, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw EvidenceError.invalidPackage }
        return try Self.readFile(descriptor, name: name, limit: limit)
    }

    private static func contains(_ name: String, in folder: FileHandle) -> Bool {
        var attributes = stat()
        return fstatat(folder.fileDescriptor, name, &attributes, AT_SYMLINK_NOFOLLOW) == 0
    }

    private static func readFile(_ descriptor: Int32, name: String, limit: Int) throws -> Data {
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var bytes = Data()
        try stream(handle, displayName: name, maximumSize: UInt64(limit)) { bytes.append($0) }
        return bytes
    }

    private static func digest(
        _ input: FileHandle, displayName: String, maximumSize: UInt64 = .max, copyingTo destination: URL?
    ) throws -> (size: UInt64, hash: String) {
        let output: FileHandle?
        if let destination {
            let descriptor = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        } else {
            output = nil
        }
        var size: UInt64 = 0
        var hash = SHA256()
        try stream(input, displayName: displayName, maximumSize: maximumSize) { chunk in
            size += UInt64(chunk.count)
            hash.update(data: chunk)
            try output?.write(contentsOf: chunk)
        }
        try output?.synchronize()
        try output?.close()
        return (size, Data(hash.finalize()).evidenceHex)
    }

    private static func stream(
        _ input: FileHandle, displayName: String, maximumSize: UInt64, consume: (Data) throws -> Void
    ) throws {
        let descriptor = input.fileDescriptor
        var initial = stat()
        guard fstat(descriptor, &initial) == 0, initial.st_mode & S_IFMT == S_IFREG, initial.st_size >= 0 else {
            throw EvidenceError.invalidInput(displayName)
        }
        let size = UInt64(initial.st_size)
        guard size <= maximumSize else { throw EvidenceError.changedFile(displayName) }

        var total: UInt64 = 0
        while total < size {
            try Task.checkCancellation()
            let count = Int(min(1024 * 1024, size - total))
            // Foundation can retain bridged buffers until the surrounding autorelease pool drains.
            let consumed = try autoreleasepool {
                guard let chunk = try input.read(upToCount: count), !chunk.isEmpty else {
                    throw EvidenceError.changedFile(displayName)
                }
                try consume(chunk)
                return chunk.count
            }
            total += UInt64(consumed)
        }

        var final = stat()
        guard fstat(descriptor, &final) == 0, initial.st_size == final.st_size,
              initial.st_mtimespec.tv_sec == final.st_mtimespec.tv_sec,
              initial.st_mtimespec.tv_nsec == final.st_mtimespec.tv_nsec else {
            throw EvidenceError.changedFile(displayName)
        }
    }
}
