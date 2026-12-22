import Foundation
import CryptoKit
@testable import ParkingReporter

/// Deterministic test-only backend for the PackageCrypto boundary. NOT cryptographic:
/// it exists so packaging/receiver logic, framing, tamper handling and golden sizes can be
/// tested without a reviewed library. A production backend must come from the pinned reviewed
/// library documented in docs/INTEROP.md, with separately enrolled keys.
final class MockPackageCrypto: PackageCrypto {
    enum Mode { case receiver, device }

    // Frame: "MOCKENC1" | sha256(context + plaintext) | plaintext. Tampering breaks the digest.
    func encrypt(plaintext: Data, context: Data) throws -> Data {
        var out = Data("MOCKENC1".utf8)
        out.append(contentsOf: SHA256.hash(data: context + plaintext))
        out.append(plaintext)
        return out
    }

    func decrypt(ciphertext: Data, context: Data) throws -> Data {
        guard ciphertext.count >= 40, ciphertext.prefix(8) == Data("MOCKENC1".utf8) else {
            throw PackageCryptoError(message: "Bad frame")
        }
        let body = ciphertext.subdata(in: 40..<ciphertext.count)
        guard Data(SHA256.hash(data: context + body)) == ciphertext.subdata(in: 8..<40) else {
            throw PackageCryptoError(message: "Tampered ciphertext")
        }
        return body
    }

    // Signature: "MOCKSIG" | sha256(device secret + data). Tampering with data breaks verification.
    func sign(data: Data) throws -> Data {
        var out = Data("MOCKSIG".utf8)
        out.append(contentsOf: SHA256.hash(data: Data("synthetic-device-secret".utf8) + data))
        return out
    }

    func verify(signature: Data, data: Data) throws {
        guard try signature == sign(data: data) else {
            throw PackageCryptoError(message: "Bad signature")
        }
    }
}
