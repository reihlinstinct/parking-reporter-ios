import Foundation

/// Offline reference validator only (port of Android intake/OfflineReceiver.kt).
/// No HTTP, key provisioning or report filing. Malformed, schema-missing or wrong-type JSON
/// always becomes the same PackageError as every other rejection; crypto failures propagate.
enum OfflineReceiver {
    struct Received {
        let report: PyValue
        let jpeg: Data
    }

    private static func reject(_ message: String) -> PackageError { PackageError.rejected(message) }

    /// Parses text and requires it to already be canonical: duplicate keys collapse to the last
    /// value (like org.json) and any noncanonical encoding fails the round-trip comparison.
    private static func parseCanonical(_ text: String) throws -> PyValue {
        let parsed: PyValue
        do { parsed = try PythonJson.loads(text) } catch { throw reject("Malformed package JSON") }
        guard case .object(let pairs) = parsed else { throw reject("Malformed package JSON") }
        var collapsed: [String: PyValue] = [:]
        for (key, value) in pairs { collapsed[key] = value } // last wins, like org.json
        let again: String
        do { again = try EncryptedPackage.canonical(.object(Array(collapsed))) } catch { throw reject("Unsupported canonical value") }
        guard again == text else { throw reject("Noncanonical package JSON") }
        return .object(Array(collapsed))
    }

    private static func exact(_ json: PyValue, _ names: Set<String>) throws {
        guard case .object(let pairs) = json, Set(pairs.map { $0.0 }) == names, pairs.count == names.count else {
            throw reject("Unexpected package fields")
        }
    }

    private static func schema(_ json: PyValue) throws {
        guard case .int(2) = json.value("schema") else { throw reject("Bad schema") }
    }

    private static func requireString(_ json: PyValue, _ field: String, _ range: ClosedRange<Int>) throws -> String {
        guard let value = json.value(field)?.stringValue, range.contains(value.count) else { throw reject("Bad field \(field)") }
        return value
    }

    private static func requireInt(_ json: PyValue, _ field: String) throws -> Int64 {
        guard let value = json.value(field) else { throw reject("Bad field \(field)") }
        switch value {
        case .int(let i): return i
        case .double(let d) where d == d.rounded() && abs(d) < 9.0e15: return Int64(d)
        default: throw reject("Bad field \(field)")
        }
    }

    private static func key(_ value: String) throws {
        guard value.range(of: "^[a-zA-Z0-9_-]{1,80}$", options: .regularExpression) != nil else { throw reject("Bad key id") }
    }

    private static func validateReport(_ report: PyValue) throws {
        for field in ["original_sha256", "outgoing_sha256", "review_digest"] {
            let value = try requireString(report, field, 64...64)
            guard value.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw reject("Bad digest field") }
        }
        for field in ["id", "address", "subject", "exact_text", "time"] {
            _ = try requireString(report, field, 1...4000)
        }
        guard PackageTime.validPackageTime(try requireString(report, "time", 1...4000)) else { throw reject("Bad package time") }
        _ = try requireString(report, "plate", 0...8)
        let reporter = report.value("reporter") ?? .null
        try exact(reporter, ["first", "last", "phone", "id", "email"])
        if case .object(let pairs) = reporter {
            for (field, value) in pairs {
                guard let text = value.stringValue, !text.trimmingCharacters(in: .whitespaces).isEmpty, text.count <= 256 else {
                    throw reject("Bad reporter field \(field)")
                }
            }
        }
        guard let latitude = report.value("latitude"), let longitude = report.value("longitude") else { throw reject("Missing coordinates") }
        switch (latitude, longitude) {
        case (.int, .int), (.int, .double), (.double, .int), (.double, .double): break
        default: throw reject("Bad coordinates")
        }
        // Package data never selects its own plate policy. This offline reference receiver has no
        // trusted fresh catalog/override store, so use the stable TopicIdentity baseline. A dynamic
        // sender override needs a separate, receiver-owned policy channel.
        let subject = report.value("subject")?.stringValue ?? ""
        let draft = PackageReviewDraft(
            evidence: try PackageEvidence(stableId: requireString(report, "id", 1...4000),
                                          originalSha256: requireString(report, "original_sha256", 64...64),
                                          capturedAtIso: nil, latitude: nil, longitude: nil),
            plate: report.value("plate")?.stringValue ?? "",
            address: report.value("address")?.stringValue ?? "",
            subject: subject,
            exactHebrewText: report.value("exact_text")?.stringValue ?? "",
            unresolved: [],
            confirmedTime: report.value("time")?.stringValue,
            confirmedLatitude: latitude.numberValue,
            confirmedLongitude: longitude.numberValue,
            plateRequired: nil,
            plateClass: .regular,
            subjectKnownShape: PackageTopicIdentity.isKnownShape(subject),
            subjectNeedsPlate: PackageTopicIdentity.needsPlate(subject))
        guard draft.isReady() else { throw reject("Report not ready") }
    }

    static func open(manifestText: String, chunks: [String], completionText: String, expectedIssue: Int64,
                     expectedReceiver: String, expectedDevice: String, crypto: PackageCrypto) throws -> Received {
        guard expectedIssue > 0, manifestText.count <= 2000, completionText.count <= 2000 else { throw reject("Bad expectations") }
        try key(expectedReceiver); try key(expectedDevice)
        let manifest = try parseCanonical(manifestText); try schema(manifest)
        try exact(manifest, ["schema", "package", "key", "device", "bytes", "count", "sha256"])
        let id = try requireString(manifest, "package", 1...80); try key(id)
        let manifestReceiver = try requireString(manifest, "key", 1...80)
        let manifestDevice = try requireString(manifest, "device", 1...80)
        guard manifestReceiver == expectedReceiver, manifestDevice == expectedDevice else { throw reject("Wrong receiver or device") }
        let count = try requireInt(manifest, "count")
        let size = try requireInt(manifest, "bytes")
        let digest = try requireString(manifest, "sha256", 64...64)
        guard count >= 1, count <= 48, size >= 1, size <= Int64(EncryptedPackage.maxBytes), Int64(chunks.count) == count else { throw reject("Bad manifest sizes") }
        guard count == (size + Int64(EncryptedPackage.chunkBytes) - 1) / Int64(EncryptedPackage.chunkBytes) else { throw reject("Bad chunk count") }
        guard digest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw reject("Bad manifest digest") }
        let completion = try parseCanonical(completionText); try schema(completion)
        try exact(completion, ["schema", "package", "issue", "count", "sha256", "complete"])
        let completionIssue = try requireInt(completion, "issue")
        let completionCount = try requireInt(completion, "count")
        guard completion.value("complete")?.boolValue == true,
              completion.value("package")?.stringValue == id,
              completionIssue == expectedIssue,
              completionCount == count,
              completion.value("sha256")?.stringValue == digest else { throw reject("Bad completion") }
        var parts = [Int: Data]()
        for text in chunks {
            guard text.count <= 48_000 else { throw reject("Chunk too large") }
            let chunk = try parseCanonical(text); try schema(chunk)
            try exact(chunk, ["schema", "package", "issue", "index", "count", "sha256", "data"])
            let chunkIssue = try requireInt(chunk, "issue")
            let chunkCount = try requireInt(chunk, "count")
            guard chunk.value("package")?.stringValue == id,
                  chunkIssue == expectedIssue,
                  chunkCount == count,
                  chunk.value("sha256")?.stringValue == digest else { throw reject("Bad chunk header") }
            let index = try requireInt(chunk, "index")
            guard index >= 0, index < count, parts[Int(index)] == nil else { throw reject("Bad chunk index") }
            let encoded = try requireString(chunk, "data", 0...42_668)
            guard let decoded = Data(base64Encoded: encoded) else { throw reject("Bad chunk data") }
            let expectedSize = index == count - 1 ? Int(size - index * Int64(EncryptedPackage.chunkBytes)) : EncryptedPackage.chunkBytes
            guard decoded.count == expectedSize else { throw reject("Bad chunk size") }
            parts[Int(index)] = decoded
        }
        var ciphertext = Data()
        for index in 0..<Int(count) {
            guard let part = parts[index] else { throw reject("Missing chunk") }
            ciphertext.append(part)
        }
        guard EncryptedPackage.sha256(ciphertext) == digest else { throw reject("Package digest mismatch") }
        var signed = try crypto.decrypt(ciphertext: ciphertext, context: EncryptedPackage.context)
        guard signed.count >= 16, signed.count <= EncryptedPackage.maxBytes else { throw reject("Bad signed size") }
        let sigSize = Int(signed.bigEndianInt32(at: 0))
        guard sigSize >= 1, sigSize <= 256, signed.count - 4 > sigSize + 10 else { throw reject("Bad signature size") }
        let signature = signed.subdata(in: 4..<(4 + sigSize))
        var plain = signed.subdata(in: (4 + sigSize)..<signed.count)
        signed.resetBytes(in: signed.startIndex..<signed.endIndex)
        try crypto.verify(signature: signature, data: EncryptedPackage.context + plain)
        guard plain.count >= 10, String(decoding: plain.prefix(6), as: UTF8.self) == "PRPKG2" else { throw reject("Bad magic") }
        let headerSize = Int(plain.bigEndianInt32(at: 6))
        guard headerSize >= 1, headerSize <= EncryptedPackage.maxHeaderBytes, plain.count - 10 > headerSize else { throw reject("Bad header size") }
        let headerBytes = plain.subdata(in: 10..<(10 + headerSize))
        guard let headerText = String(data: headerBytes, encoding: .utf8) else { throw reject("Malformed package UTF-8") }
        let header = try parseCanonical(headerText)
        try exact(header, ["report", "approval_digest"])
        let report = header.value("report") ?? .null
        try exact(report, ["schema", "id", "original_sha256", "outgoing_sha256", "review_digest", "plate",
                           "address", "subject", "exact_text", "time", "latitude", "longitude", "reporter"])
        let reportSchema = try requireInt(report, "schema")
        let reportId = try requireString(report, "id", 1...80)
        guard reportSchema == 1, reportId == id else { throw reject("Bad report") }
        let expectedApproval = try EncryptedPackage.approvalDigest(report)
        guard header.value("approval_digest")?.stringValue == expectedApproval else { throw reject("Approval mismatch") }
        let jpeg = plain.subdata(in: (10 + headerSize)..<plain.count)
        plain.resetBytes(in: plain.startIndex..<plain.endIndex)
        guard jpeg.count >= 4, jpeg.count <= 1_100_000,
              jpeg[jpeg.startIndex] == 0xFF, jpeg[jpeg.index(after: jpeg.startIndex)] == 0xD8,
              jpeg[jpeg.index(before: jpeg.endIndex) - 1] == 0xFF, jpeg[jpeg.index(before: jpeg.endIndex)] == 0xD9 else {
            throw reject("Bounded JPEG required")
        }
        guard report.value("outgoing_sha256")?.stringValue == EncryptedPackage.sha256(jpeg) else { throw reject("Photo digest mismatch") }
        try validateReport(report)
        return Received(report: report, jpeg: jpeg)
    }
}

/// Minimal port of Android TopicIdentity: topic identity is the municipal code. The alias table
/// covers the established categories; the full taxonomy arrives with the catalog (#96).
enum PackageTopicIdentity {
    private static let aliasCodes: [String: String] = [
        "sidewalk_parking": "1145",
        "broken_sign": "17841",
        "faded_crosswalk": "1137",
        "bollard_request": "1280",
    ]

    static func code(_ subject: String) -> String? {
        if let code = aliasCodes[subject] { return code }
        if subject.hasPrefix("municipal:") {
            let suffix = subject.dropFirst("municipal:".count)
            if !suffix.isEmpty, suffix.allSatisfy({ $0 >= "0" && $0 <= "9" }) { return String(suffix) }
        }
        return nil
    }

    // Both captured vehicle-enforcement topics need the reviewed plate.
    static func needsPlate(_ subject: String) -> Bool { code(subject) == "1144" || code(subject) == "1145" }
    static func isKnownShape(_ subject: String) -> Bool { code(subject) != nil }
}

extension PyValue {
    var numberValue: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .double(let d): return d
        default: return nil
        }
    }
}
