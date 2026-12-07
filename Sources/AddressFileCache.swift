import Foundation
import CryptoKit

/// Exact-byte pins of the address datasets. A stale or modified database
/// cannot silently change address resolution.
enum AddressDataPin {
    /// sha256 of the bundled version-1 lookup file (the optional whole-file import).
    static let expectedFileSha256 = "5eaa83a9eb9253798109555bf2f6ea6ab6ec941a86e86c15c6761b2e5ee046d4"
    /// sha256 of the bundled address-index.json shard index.
    static let expectedIndexSha256 = "3d56c9386db6d48d655ce72141bc224da1233f6ba90374ba7f2471f084ef5dd8"
    /// Fixed reviewed repository, not a user-controlled endpoint. Per-file index hashes pin bytes.
    static let shardBaseURL = "https://raw.githubusercontent.com/reihlinstinct/parking-reporter-app/main/tools/address-lookup/data/v1/"

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Verify original bytes in a bounded read, before parsing or resolving any address.
    static func verifyPinned(_ stream: InputStream, expected: String) throws {
        guard try digest(stream, bound: Int.max) == expected else { throw AddressError.mismatch }
    }

    static func digest(_ stream: InputStream, bound: Int) throws -> String {
        stream.open()
        defer { stream.close() }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 8192)
        var total = 0
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw stream.streamError ?? AddressError.unavailable("Address data read failed") }
            if count == 0 { break }
            total += count
            guard total <= bound else { throw AddressError.tooLarge }
            hasher.update(data: Data(buffer[0..<count]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Public static dataset only. Never sends an address, coordinate or reporter
/// field. Faithful port of Android municipal/AddressFileCache.kt: bounded,
/// hash-verified, atomic replacement.
final class AddressFileCache {
    static let maxBytes = 4 * 1024 * 1024
    private let directory: URL
    private let name: String
    private let expectedSha256: String
    private let openSnapshot: (URL) throws -> InputStream
    private let lock = NSLock()

    init(directory: URL, name: String = "addresses-v1.json",
         expectedSha256: String = AddressDataPin.expectedFileSha256,
         openSnapshot: @escaping (URL) throws -> InputStream = { InputStream(url: $0)! }) throws {
        let namePattern = try! NSRegularExpression(pattern: "^[a-z0-9-]+\\.json$")
        let hashPattern = try! NSRegularExpression(pattern: "^[a-f0-9]{64}$")
        guard Self.full(namePattern, name), Self.full(hashPattern, expectedSha256) else {
            throw AddressError.invalidInput("Malformed address cache pin.")
        }
        self.directory = directory
        self.name = name
        self.expectedSha256 = expectedSha256
        self.openSnapshot = openSnapshot
    }

    private static func full(_ regex: NSRegularExpression, _ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        guard let match = regex.firstMatch(in: value, range: range) else { return false }
        return match.range.location == 0 && match.range.length == value.utf16.count
    }

    private var cached: URL { directory.appendingPathComponent(name) }

    /// A corrupt/partial file never counts as an offline cache hit.
    func available() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return (try? verifiedFileLocked()) != nil
    }

    func verifiedFile() throws -> URL {
        lock.lock(); defer { lock.unlock() }
        return try verifiedFileLocked()
    }

    private func verifiedFileLocked() throws -> URL {
        let attributes = try? FileManager.default.attributesOfItem(atPath: cached.path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? -1
        guard size >= 1, size <= Self.maxBytes else { throw AddressError.unavailable("Address data unavailable") }
        guard let stream = InputStream(url: cached) else { throw AddressError.unavailable("Address data unavailable") }
        try verify(stream)
        return cached
    }

    /// One bounded open supplies the exact verified bytes consumed by the caller. A later file
    /// replacement cannot substitute unchecked bytes after this read.
    func verifiedBytes() throws -> Data {
        lock.lock(); defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: cached.path) else {
            throw AddressError.unavailable("Address data unavailable")
        }
        return try snapshot(openSnapshot(cached))
    }

    private func snapshot(_ input: InputStream) throws -> Data {
        input.open()
        defer { input.close() }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = input.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw input.streamError ?? AddressError.unavailable("Address data read failed") }
            if count == 0 { break }
            output.append(contentsOf: buffer[0..<count])
            guard output.count <= Self.maxBytes else { throw AddressError.tooLarge }
        }
        try verify(InputStream(data: output))
        return output
    }

    /// Validation precedes replacement. Failed network/import leaves the last good cache intact.
    func store(_ input: InputStream) throws {
        lock.lock(); defer { lock.unlock() }
        let manager = FileManager.default
        if !manager.fileExists(atPath: directory.path) {
            guard (try? manager.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else {
                throw AddressError.unavailable("Address cache unavailable")
            }
        }
        let temporary = directory.appendingPathComponent("address-\(UUID().uuidString).pending")
        defer { try? manager.removeItem(at: temporary) }
        do {
            _ = manager.createFile(atPath: temporary.path, contents: nil)
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            var total = 0
            input.open()
            do {
                var buffer = [UInt8](repeating: 0, count: 8192)
                while true {
                    let count = input.read(&buffer, maxLength: buffer.count)
                    if count < 0 { throw input.streamError ?? AddressError.unavailable("Address data read failed") }
                    if count == 0 { break }
                    total += count
                    guard total <= Self.maxBytes else { throw AddressError.tooLarge }
                    try handle.write(contentsOf: Data(buffer[0..<count]))
                }
            }
            input.close()
            guard let check = InputStream(url: temporary) else { throw AddressError.unavailable("Address data unavailable") }
            try verify(check)
            if manager.fileExists(atPath: cached.path) {
                _ = try manager.replaceItemAt(cached, withItemAt: temporary)
            } else {
                try manager.moveItem(at: temporary, to: cached)
            }
        }
    }

    private func verify(_ input: InputStream) throws {
        guard try AddressDataPin.digest(input, bound: Self.maxBytes) == expectedSha256 else {
            throw AddressError.mismatch
        }
    }

    func clear() throws {
        lock.lock(); defer { lock.unlock() }
        let manager = FileManager.default
        if manager.fileExists(atPath: cached.path) {
            guard (try? manager.removeItem(at: cached)) != nil else {
                throw AddressError.unavailable("Address cache removal failed")
            }
        }
    }
}

