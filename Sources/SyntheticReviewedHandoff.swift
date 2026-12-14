#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Test-only exact-byte boundary. The expected digest is supplied separately
/// by the fixture owner; this is not an authentication or production approval mechanism.
struct SyntheticReviewedHandoff {
    struct Fields: Codable, Equatable {
        let street: String
        let house: String
        let category: String
        let description: String
        let reporter: String
    }

    struct Manifest: Codable, Equatable {
        let originalSHA256: String
        let outgoingSHA256: String
        let fields: Fields

        func canonicalBytes() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(self)
        }
    }

    enum Failure: Error { case mismatchedFixture }
    let package: Data
    let approvedSHA256: String

    func journalKey(original: PhotoEvidence, prepared: PreparedOutgoingEvidence,
                    fields: Fields) throws -> String {
        guard package.count <= 4096, fields.reporter == "synthetic-reporter",
              submissionPhotoDigest(Array(package)) == approvedSHA256 else { throw Failure.mismatchedFixture }
        let manifest = try JSONDecoder().decode(Manifest.self, from: package)
        // Re-encoding also rejects unknown/duplicate keys and alternate representations.
        guard try manifest.canonicalBytes() == package, manifest.fields == fields,
              manifest.originalSHA256 == original.originalSHA256 else { throw Failure.mismatchedFixture }
        _ = try prepared.jpegForSubmission(original: original, reviewedSHA256: manifest.outgoingSHA256)
        return "synthetic-original-" + manifest.originalSHA256
    }
}
#endif
