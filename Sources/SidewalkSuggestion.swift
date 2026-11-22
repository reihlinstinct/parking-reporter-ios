import Foundation
import CryptoKit

/// Pure decision math of Android recognition/SidewalkSuggestion.kt. iOS ships no model and has no
/// side-loading path in this PR: `score` is intentionally unavailable, so the feature abstains.
/// The Android pin, threshold and output-semantics comments claim verification by a model owner;
/// those claims are unverified, and nothing here relies on them: a future iOS model enablement must
/// re-verify approved bytes, preprocessing, label order, output semantics and thresholds first.
enum SidewalkSuggestion {
    static let threshold: Float = 0.10
    static let inputSize = 224
    static let resizeShortSide = 256
    /// Category the suggestion points at: the municipal subject code of sidewalk parking.
    static let sidewalkSubjectCode = "1145"

    private static let imagenetMean: [Float] = [0.485, 0.456, 0.406]
    private static let imagenetStd: [Float] = [0.229, 0.224, 0.225]

    /// Show only for a score at or above the threshold, and not when sidewalk parking is already chosen.
    static func shouldSuggest(_ score: Float?, selectedCode: String?) -> Bool {
        guard let score = score, score.isFinite, score >= threshold else { return false }
        return selectedCode != sidewalkSubjectCode
    }

    /// Turns the model output into a probability: a logit is squashed, a probability is kept.
    /// Nil when not finite, or when a probability head returns a value outside 0..1.
    static func probability(_ raw: Float, isLogit: Bool) -> Float? {
        guard raw.isFinite else { return nil }
        if !isLogit { return (0...1).contains(raw) ? raw : nil }
        return Float(1.0 / (1.0 + exp(-Double(raw))))
    }

    static func pinMatches(_ actualSha256: String, pin: String) -> Bool {
        guard pin.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil else { return false }
        return actualSha256.lowercased() == pin.lowercased()
    }

    static func sha256(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// Model files are about 45 MB; refuse anything absurd before reading it into memory.
    static let maxModelBytes = 120 * 1024 * 1024

    /// Short side 256, center crop 224 done by the caller; here: scale to 0..1, ImageNet mean/std.
    static func normalize(_ argb: [UInt32], channelsFirst: Bool) -> [Float] {
        precondition(argb.count == inputSize * inputSize)
        var out = [Float](repeating: 0, count: argb.count * 3)
        let plane = argb.count
        for i in argb.indices {
            let p = argb[i]
            let channels: [Float] = [Float((p >> 16) & 0xFF) / 255, Float((p >> 8) & 0xFF) / 255, Float(p & 0xFF) / 255]
            for c in 0..<3 {
                let v = (channels[c] - imagenetMean[c]) / imagenetStd[c]
                if channelsFirst { out[c * plane + i] = v } else { out[i * 3 + c] = v }
            }
        }
        return out
    }
}
