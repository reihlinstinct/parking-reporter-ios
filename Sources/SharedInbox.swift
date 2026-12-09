import Foundation
import ImageIO
import Security

/// Staging inbox for share-sheet photos. The share extension writes bounded original image bytes into the
/// app-group inbox for explicit import when the app is opened; the app validates the name,
/// loads the bytes and removes the file. This file is compiled into BOTH the app and the share
/// extension targets.
enum SharedInboxError: Error {
    case tooLarge
    case unavailable
}

enum SharedInbox {

    /// A staged name is a fixed-shape token: `shared-<32 lowercase hex>.original` (legacy .jpg accepted). No separators,
    /// no traversal, no other extension.
    static let filenamePattern = #"^shared-[a-f0-9]{32}\.(jpg|original)$"#
    /// Bound on staged bytes (larger than any reviewed outgoing photo; the import path re-bounds).
    static let maximumBytes = 20_000_000

    static func isValidFilename(_ name: String) -> Bool {
        name.range(of: filenamePattern, options: .regularExpression) != nil
    }

    static func directory(container: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: "group.org.sidewalks.ParkingReporter")) -> URL? {
        guard let container = container else { return nil }
        let inbox = container.appendingPathComponent("shared-inbox", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete])
            try FileManager.default.setAttributes([.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete], ofItemAtPath: inbox.path)
            var protected = inbox
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try protected.setResourceValues(values)
        } catch { return nil }
        return inbox
    }

    /// Cryptographically random staged name; the caller holds only the name, never a path.
    /// An RNG failure throws: nothing is ever staged under a predictable name.
    static func stagedName() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw SharedInboxError.unavailable
        }
        return "shared-" + bytes.map { String(format: "%02x", $0) }.joined() + ".original"
    }

    /// A byte-bounded payload can still decode to gigabytes of pixels, so the
    /// intake path also bounds pixel dimensions BEFORE any full decode.
    static let maximumPixels = 50_000_000

    /// Provider-supplied bytes with a HARD allocation bound: the attribute
    /// check refuses declared-oversized files up front, and the read itself
    /// takes at most maximumBytes+1 bytes, so a file that grows or is
    /// replaced between the checks still cannot allocate beyond the cap
    /// (Pally 6011727822 and its mapped-read residual: Data(contentsOf:)
    /// is an unbounded allocation, .mappedIfSafe only best-effort).
    static func boundedData(fromFile file: URL) -> Data? {
        if let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int,
           size == 0 || size > maximumBytes { return nil }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maximumBytes + 1),
              !data.isEmpty, data.count <= maximumBytes else { return nil }
        return data
    }

    /// Overflow-safe pixel budget check: width * height would trap on a
    /// crafted header with extreme dimensions (Pally 6011876658), so the
    /// comparison is done by division, never by multiplying untrusted
    /// header values.
    static func withinPixelBudget(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= maximumPixels / height
    }

    /// Pixel dimensions from the image header alone, never a full decode.
    static func pixelDimensions(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    /// Stage bytes under a fresh random name; returns the filename for the deep link.
    static func stage(original: Data, container: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: "group.org.sidewalks.ParkingReporter")) throws -> String {
        guard !original.isEmpty, original.count <= maximumBytes else { throw SharedInboxError.tooLarge }
        guard let inbox = directory(container: container) else { throw SharedInboxError.unavailable }
        sweepStale(container: container)
        let name = try stagedName()
        // Foundation rejects .atomic combined with .withoutOverwriting (runtime fatal), so
        // keep both guarantees separately: a complete temp write, then one rename that is
        // atomic on the same volume and fails instead of clobbering an existing name.
        let finalURL = inbox.appendingPathComponent(name)
        let tempURL = inbox.appendingPathComponent(".\(UUID().uuidString).tmp")
        do {
            try original.write(to: tempURL, options: [.completeFileProtection])
            try FileManager.default.moveItem(at: tempURL, to: finalURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
        return name
    }

    /// Only a plain regular file is ever read: a symlink or other non-regular
    /// entry in the inbox is refused, as `pending` already does.
    static func isPlainRegularFile(_ file: URL) -> Bool {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    /// Inventory only, oldest staged first. Opening the app does not consume evidence or reset a draft.
    static func pending(container: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: "group.org.sidewalks.ParkingReporter")) -> [String] {
        guard let inbox = directory(container: container) else { return [] }
        sweepStale(container: container)
        let files = (try? FileManager.default.contentsOfDirectory(at: inbox,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey])) ?? []
        // Names are random, so name order says nothing. Dated files come oldest first (the share that
        // has waited longest). A file whose date cannot be read is treated as having no date, and
        // falls back to name order, after the dated ones, so the result is stable and never favours it.
        let entries = files.compactMap { (file: URL) -> (name: String, modified: Date?)? in
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey])
            guard isValidFilename(file.lastPathComponent), values?.isRegularFile == true, values?.isSymbolicLink != true else { return nil }
            return (name: file.lastPathComponent, modified: values?.contentModificationDate)
        }
        return inventoryOrder(entries)
    }

    /// Inventory order: dated entries oldest first, ties by name; entries with no readable date
    /// come after the dated ones, in name order. Pure, so the unreadable-date case is testable.
    static func inventoryOrder(_ entries: [(name: String, modified: Date?)]) -> [String] {
        entries.sorted { a, b in
            switch (a.modified, b.modified) {
            case let (x?, y?): return x != y ? x < y : a.name < b.name
            case (nil, nil): return a.name < b.name
            case (_?, nil): return true
            case (nil, _?): return false
            }
        }.map { $0.name }
    }

    /// Read without consuming. Remove only after the app owns a protected exact copy.
    static func read(filename: String, container: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: "group.org.sidewalks.ParkingReporter")) -> Data? {
        guard isValidFilename(filename), let inbox = directory(container: container) else { return nil }
        let file = inbox.appendingPathComponent(filename)
        guard isPlainRegularFile(file) else { return nil }
        return boundedData(fromFile: file)
    }

    /// Load and remove a staged photo. Only strict filenames resolve, always inside the inbox.
    /// A failed removal is not silent forever: the bounded sweep on every
    /// inbox use collects leftovers older than `staleAfter`.
    static func load(filename: String, container: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: "group.org.sidewalks.ParkingReporter")) -> Data? {
        guard isValidFilename(filename), let inbox = directory(container: container) else { return nil }
        sweepStale(container: container)
        let file = inbox.appendingPathComponent(filename)
        guard isPlainRegularFile(file), let data = boundedData(fromFile: file), !data.isEmpty, data.count <= maximumBytes else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        try? FileManager.default.removeItem(at: file)
        return data
    }

    /// Whether the staged original may be removed after a share import. Only a CURRENT-generation
    /// import whose protected copy also passed preview validation takes ownership of the bytes.
    /// A read or import failure, a stale result (a newer import or reset superseded it) and a
    /// preview failure all keep the staged original, so the person can try again.
    static func shouldDiscardStagedOriginal(importSucceeded: Bool, generationCurrent: Bool,
                                            previewValidated: Bool) -> Bool {
        importSucceeded && generationCurrent && previewValidated
    }

    /// Remove a staged file by its strict name (a failed share hands nothing
    /// to the app, so its staged bytes are discarded, never left to rot).
    static func discard(_ name: String, container: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: "group.org.sidewalks.ParkingReporter")) {
        guard isValidFilename(name), let inbox = directory(container: container) else { return }
        try? FileManager.default.removeItem(at: inbox.appendingPathComponent(name))
    }

    /// Staged files older than this are leftovers from failed opens.
    static let staleAfter: TimeInterval = 7 * 24 * 3600

    /// Bounded stale-file cleanup, run on every inbox use: removes only
    /// strict-named staged files and orphaned `.<uuid>.tmp` staging files
    /// (left when a process dies between the temp write and the atomic
    /// move) older than `staleAfter`. This is
    /// opportunistic, NOT a guaranteed seven-day TTL: it runs only when
    /// the inbox is used again, and a removal failure is retried on the
    /// next use rather than reported (staged bytes are random-named images
    /// whose worst case is bounded disk, never a functional risk).
    static func sweepStale(container: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: "group.org.sidewalks.ParkingReporter"),
        now: Date = Date()) {
        guard let inbox = directory(container: container),
              let files = try? FileManager.default.contentsOfDirectory(
                  at: inbox, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else { return }
        let cutoff = now.addingTimeInterval(-staleAfter)
        for file in files {
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            let owned = isValidFilename(file.lastPathComponent)
                || (values?.isRegularFile == true && isOrphanedTemp(file.lastPathComponent))
            guard owned else { continue }
            let modified = values?.contentModificationDate ?? .distantPast
            if modified < cutoff { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Exactly the reserved temp shape stage() generates before the atomic move:
    /// dot + canonical UUID + .tmp. Anything else (other temp files, look-alike
    /// names, directories) is not ours and is never swept.
    private static func isOrphanedTemp(_ name: String) -> Bool {
        guard name.hasPrefix("."), name.hasSuffix(".tmp") else { return false }
        return UUID(uuidString: String(name.dropFirst().dropLast(4))) != nil
    }
}
