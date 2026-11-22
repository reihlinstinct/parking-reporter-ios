import Foundation
import Darwin

struct StoredPhotoEvidence: Equatable {
    let evidence: PhotoEvidence
    let originalURL: URL
}

/// Owns protected copies, never picker URLs. Existing UUID paths are never overwritten.
struct PhotoEvidenceStore {
    enum Failure: Error { case unsafeDirectory, cannotOpen, alreadyExists, evidenceMismatch }
    private let directory: URL?
    init(directory: URL? = nil) { self.directory = directory }

    private func root() throws -> URL {
        let base = try directory ?? FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("original-evidence-v1", isDirectory: true)
        let manager = FileManager.default
        if manager.fileExists(atPath: base.path) {
            let attributes = try manager.attributesOfItem(atPath: base.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw Failure.unsafeDirectory }
        } else {
            try manager.createDirectory(at: base, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete])
        }
        try manager.setAttributes([.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete], ofItemAtPath: base.path)
        var url = base
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        return base
    }

    private func target(_ id: UUID) throws -> URL {
        try root().appendingPathComponent(id.uuidString.lowercased()+".original")
    }

    static func boundedRead(_ url: URL) throws -> Data {
        // O_NOFOLLOW prevents a substituted leaf from becoming another private file.
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw Failure.cannotOpen }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var status = stat()
        guard fstat(descriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else { throw Failure.cannotOpen }
        guard status.st_size >= 0, status.st_size <= off_t(PhotoEvidence.maximumBytes) else { throw PhotoEvidence.Failure.tooLarge }
        var bytes = Data()
        while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
            guard chunk.count <= PhotoEvidence.maximumBytes - bytes.count else { throw PhotoEvidence.Failure.tooLarge }
            bytes.append(chunk)
        }
        return bytes
    }

    func importFile(_ source: URL, id: UUID = UUID()) throws -> StoredPhotoEvidence {
        try importBytes(Self.boundedRead(source), id: id)
    }

    func importBytes(_ bytes: Data, id: UUID = UUID()) throws -> StoredPhotoEvidence {
        // Decode/validate before a private file is created. Metadata extraction does not rewrite bytes.
        let evidence = try PhotoEvidence(bytes: bytes, id: id)
        let url = try target(id)
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else {
            if errno == EEXIST { throw Failure.alreadyExists }
            throw Failure.cannotOpen
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        do {
            // Protection and backup exclusion are established before any image bytes are written.
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            var protectedURL = url
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try protectedURL.setResourceValues(values)
            try handle.write(contentsOf: bytes)
            try handle.synchronize()
            try handle.close()
            return StoredPhotoEvidence(evidence: evidence, originalURL: url)
        } catch {
            // Only this successfully exclusive-created path is ours to remove.
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func load(id: UUID, expectedSHA256: String) throws -> StoredPhotoEvidence {
        let url = try target(id)
        let evidence = try PhotoEvidence(bytes: Self.boundedRead(url), id: id)
        guard evidence.originalSHA256 == expectedSHA256 else { throw Failure.evidenceMismatch }
        return StoredPhotoEvidence(evidence: evidence, originalURL: url)
    }

    /// Call only after successfully reading the complete saved-draft inventory.
    /// A failed inventory read must never be represented by an empty set.
    func sweepUnreferenced(keepingIDs: Set<UUID>) throws {
        let base = try root()
        for url in try FileManager.default.contentsOfDirectory(at: base,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
            guard url.pathExtension == "original",
                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  !keepingIDs.contains(id) else { continue }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            try FileManager.default.removeItem(at: url)
        }
    }

    /// For a cancelled/stale import only. A future saved-draft repository takes ownership instead.
    func discardUnreferencedImport(_ photo: StoredPhotoEvidence) throws {
        let expected = try target(photo.evidence.id)
        guard photo.originalURL.standardizedFileURL == expected.standardizedFileURL else { throw Failure.evidenceMismatch }
        if !FileManager.default.fileExists(atPath: expected.path) { return }
        _ = try load(id: photo.evidence.id, expectedSHA256: photo.evidence.originalSHA256)
        try FileManager.default.removeItem(at: expected)
    }
}
