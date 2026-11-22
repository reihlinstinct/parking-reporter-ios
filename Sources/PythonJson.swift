import Foundation

/// Deterministic JSON value model and codec, ported from Android
/// `municipal/PythonJson.kt` (parking-reporter-app main 2bb9aa9), which is
/// byte-identical to CPython `json.dumps(value, ensure_ascii=False)` with
/// default separators (", " between items, ": " after keys).
///
/// The municipal 106 contract requires byte-identical request bodies
/// (golden vectors are shared with the Android repo), so Foundation's
/// JSONSerialization is never used on this path. Objects preserve insertion
/// order, exactly like Python dicts and the Android LinkedHashMap payloads.
///
/// Issue #94. Synthetic data only; no live submission is enabled here.
indirect enum PyValue: Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([PyValue])
    /// Insertion-ordered object; duplicate keys are possible while parsing
    /// (last wins when looked up, like json.loads) but must never be written.
    case object([(String, PyValue)])

    /// Last-wins lookup, like json.loads into a dict.
    func value(_ key: String) -> PyValue? {
        guard case .object(let pairs) = self else { return nil }
        for (k, v) in pairs.reversed() where k == key { return v }
        return nil
    }

    /// Returns the object with the key's value replaced in place (like
    /// LinkedHashMap.put on an existing key) or appended when absent.
    func setting(_ key: String, _ value: PyValue) -> PyValue {
        guard case .object(let pairs) = self else { return self }
        var out = pairs
        if let index = out.firstIndex(where: { $0.0 == key }) {
            out[index] = (key, value)
        } else {
            out.append((key, value))
        }
        return .object(out)
    }

    var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    var intValue: Int64? {
        switch self {
        case .int(let i): return i
        case .double(let d): return d.truncatingToInt64
        default: return nil
        }
    }

    /// Tuples are not Equatable, so the object case cannot use synthesized conformance.
    static func == (lhs: PyValue, rhs: PyValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case (.bool(let a), .bool(let b)): return a == b
        case (.int(let a), .int(let b)): return a == b
        case (.double(let a), .double(let b)): return a == b
        case (.string(let a), .string(let b)): return a == b
        case (.array(let a), .array(let b)): return a == b
        case (.object(let a), .object(let b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: return false
        }
    }
}

private extension Double {
    var truncatingToInt64: Int64? {
        guard isFinite, rounded() == self, self >= -9.007199254740992e15, self <= 9.007199254740992e15 else { return nil }
        return Int64(self)
    }
}

enum PythonJson {

    static func writeBytes(_ value: PyValue) -> [UInt8] { Array(dumps(value).utf8) }

    static func dumps(_ value: PyValue) -> String {
        var out = ""
        writeValue(&out, value)
        return out
    }

    private static func writeValue(_ out: inout String, _ value: PyValue) {
        switch value {
        case .null: out.append("null")
        case .bool(let b): out.append(b ? "true" : "false")
        case .int(let i): out.append(String(i))
        case .double(let d):
            // Payloads never carry doubles (the Android writer refuses them);
            // keep a deterministic rendering for completeness.
            if let i = d.truncatingToInt64 { out.append(String(i)) } else { out.append(String(d)) }
        case .string(let s): writeString(&out, s)
        case .object(let pairs):
            out.append("{")
            var first = true
            for (key, entryValue) in pairs {
                if !first { out.append(", ") }
                first = false
                writeString(&out, key)
                out.append(": ")
                writeValue(&out, entryValue)
            }
            out.append("}")
        case .array(let items):
            out.append("[")
            var first = true
            for item in items {
                if !first { out.append(", ") }
                first = false
                writeValue(&out, item)
            }
            out.append("]")
        }
    }

    /// Python json.dumps string escaping with ensure_ascii=False: quotes and
    /// backslashes escaped, the usual control-character shortcuts, other
    /// control characters as \u00xx (lowercase), everything else raw.
    private static func writeString(_ out: inout String, _ value: String) {
        out.append("\"")
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out.append("\\\"")
            case "\\": out.append("\\\\")
            case "\u{08}": out.append("\\b")
            case "\u{09}": out.append("\\t")
            case "\u{0A}": out.append("\\n")
            case "\u{0C}": out.append("\\f")
            case "\u{0D}": out.append("\\r")
            default:
                if scalar.value < 0x20 {
                    out.append(String(format: "\\u%04x", scalar.value))
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out.append("\"")
    }

    /// Strict reader: the inverse of `dumps` for the value shapes submission
    /// states and municipal responses carry. Rejects trailing data, like the
    /// Android reader.
    static func loads(_ text: String) throws -> PyValue {
        var reader = Reader(text)
        let value = try reader.readValue()
        reader.skipWhitespace()
        guard reader.atEnd() else { throw MunicipalError.input("Trailing data in JSON.") }
        return value
    }

    static func loadBytes(_ bytes: [UInt8]) throws -> PyValue {
        guard let text = String(bytes: bytes, encoding: .utf8) else {
            throw MunicipalError.input("Response is not valid UTF-8.")
        }
        return try loads(text)
    }

    private struct Reader {
        private let scalars: [Unicode.Scalar]
        private var pos = 0

        init(_ text: String) { scalars = Array(text.unicodeScalars) }

        mutating func atEnd() -> Bool { pos >= scalars.count }
        mutating func skipWhitespace() {
            // JSON whitespace is exactly space, tab, LF and CR (RFC 8259
            // section 2, same as Python json). Nothing else, however
            // Unicode-classifyable: no VT, FF or NBSP.
            while pos < scalars.count,
                  scalars[pos] == " " || scalars[pos] == "\t" || scalars[pos] == "\n" || scalars[pos] == "\r" { pos += 1 }
        }
        private func peek() throws -> Unicode.Scalar {
            guard pos < scalars.count else { throw MunicipalError.input("Unexpected end of JSON.") }
            return scalars[pos]
        }
        private mutating func expect(_ c: Unicode.Scalar) throws {
            guard pos < scalars.count, scalars[pos] == c else {
                throw MunicipalError.input("Malformed JSON near offset \(pos).")
            }
            pos += 1
        }

        mutating func readValue() throws -> PyValue {
            skipWhitespace()
            switch try peek() {
            case "{": return try readObject()
            case "[": return try readArray()
            case "\"": return .string(try readString())
            case "t": return try readLiteral("true", .bool(true))
            case "f": return try readLiteral("false", .bool(false))
            case "n": return try readLiteral("null", .null)
            default: return try readNumber()
            }
        }

        private mutating func readObject() throws -> PyValue {
            try expect("{")
            var pairs: [(String, PyValue)] = []
            skipWhitespace()
            if (try? peek()) == "}" { pos += 1; return .object(pairs) }
            while true {
                skipWhitespace()
                let key = try readString()
                skipWhitespace()
                try expect(":")
                pairs.append((key, try readValue()))
                skipWhitespace()
                if (try? peek()) == "," { pos += 1; continue }
                try expect("}")
                return .object(pairs)
            }
        }

        private mutating func readArray() throws -> PyValue {
            try expect("[")
            var items: [PyValue] = []
            skipWhitespace()
            if (try? peek()) == "]" { pos += 1; return .array(items) }
            while true {
                items.append(try readValue())
                skipWhitespace()
                if (try? peek()) == "," { pos += 1; continue }
                try expect("]")
                return .array(items)
            }
        }

        private mutating func readString() throws -> String {
            try expect("\"")
            var out = String.UnicodeScalarView()
            while true {
                guard pos < scalars.count else { throw MunicipalError.input("Unterminated string in JSON.") }
                let c = scalars[pos]; pos += 1
                switch c {
                case "\"":
                    return String(out)
                case "\\":
                    guard pos < scalars.count else { throw MunicipalError.input("Bad escape in JSON.") }
                    let e = scalars[pos]; pos += 1
                    switch e {
                    case "\"", "\\", "/": out.append(e)
                    case "b": out.append("\u{08}")
                    case "f": out.append("\u{0C}")
                    case "n": out.append("\u{0A}")
                    case "r": out.append("\u{0D}")
                    case "t": out.append("\u{09}")
                    case "u":
                        let code = try readHex4()
                        if (0xD800...0xDBFF).contains(code) {
                            // High surrogate: only a low-surrogate escape
                            // may follow, and the pair combines (like
                            // Python json). Lone surrogates, which Python
                            // returns as-is, are unrepresentable in a Swift
                            // String and are rejected instead.
                            guard pos + 1 < scalars.count, scalars[pos] == "\\", scalars[pos + 1] == "u" else {
                                throw MunicipalError.input("Bad unicode escape in JSON.")
                            }
                            pos += 2
                            let low = try readHex4()
                            guard (0xDC00...0xDFFF).contains(low),
                                  let scalar = Unicode.Scalar(0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)) else {
                                throw MunicipalError.input("Bad unicode escape in JSON.")
                            }
                            out.append(scalar)
                        } else if (0xDC00...0xDFFF).contains(code) {
                            throw MunicipalError.input("Bad unicode escape in JSON.")
                        } else {
                            guard let scalar = Unicode.Scalar(code) else {
                                throw MunicipalError.input("Bad unicode escape in JSON.")
                            }
                            out.append(scalar)
                        }
                    default:
                        throw MunicipalError.input("Bad escape in JSON.")
                    }
                default:
                    // Control characters must be escaped (RFC 8259 section
                    // 7, same as Python json).
                    guard c.value >= 0x20 else {
                        throw MunicipalError.input("Unescaped control character in JSON string.")
                    }
                    out.append(c)
                }
            }
        }

        private mutating func readHex4() throws -> UInt32 {
            guard pos + 4 <= scalars.count else { throw MunicipalError.input("Bad unicode escape in JSON.") }
            var code: UInt32 = 0
            for i in 0..<4 {
                guard let digit = scalars[pos + i].hexDigitValue() else {
                    throw MunicipalError.input("Bad unicode escape in JSON.")
                }
                code = code * 16 + UInt32(digit)
            }
            pos += 4
            return code
        }

        private mutating func readLiteral(_ word: String, _ value: PyValue) throws -> PyValue {
            for expected in word.unicodeScalars {
                guard pos < scalars.count, scalars[pos] == expected else {
                    throw MunicipalError.input("Malformed JSON near offset \(pos).")
                }
                pos += 1
            }
            return value
        }

        private mutating func readNumber() throws -> PyValue {
            let start = pos
            if (try? peek()) == "-" { pos += 1 }
            let integerStart = pos
            while pos < scalars.count, scalars[pos] >= "0", scalars[pos] <= "9" { pos += 1 }
            let integerEnd = pos
            var hasFraction = false
            var fractionDigits = 0
            if pos < scalars.count, scalars[pos] == "." {
                hasFraction = true
                pos += 1
                while pos < scalars.count, scalars[pos] >= "0", scalars[pos] <= "9" { pos += 1; fractionDigits += 1 }
            }
            var hasExponent = false
            var exponentDigits = 0
            if pos < scalars.count, scalars[pos] == "e" || pos < scalars.count && scalars[pos] == "E" {
                hasExponent = true
                pos += 1
                if pos < scalars.count, scalars[pos] == "+" || pos < scalars.count && scalars[pos] == "-" { pos += 1 }
                while pos < scalars.count, scalars[pos] >= "0", scalars[pos] <= "9" { pos += 1; exponentDigits += 1 }
            }
            // JSON number grammar, same rejections as Python json.loads: an
            // integer part is required, leading zeros are forbidden ("01",
            // "-01", "00"), a point needs fraction digits ("1.") and an
            // exponent marker needs exponent digits ("1e", "1e+").
            guard integerEnd > integerStart,
                  !(integerEnd - integerStart > 1 && scalars[integerStart] == "0"),
                  !hasFraction || fractionDigits > 0,
                  !hasExponent || exponentDigits > 0,
                  !(pos == start + 1 && scalars[start] == "-") else {
                throw MunicipalError.input("Malformed number in JSON.")
            }
            let raw = String(String.UnicodeScalarView(scalars[start..<pos]))
            if pos == integerEnd {
                guard let i = Int64(raw) else { throw MunicipalError.input("Integer out of range in JSON.") }
                return .int(i)
            }
            guard let d = Double(raw) else { throw MunicipalError.input("Malformed number in JSON.") }
            return .double(d)
        }
    }
}

private extension Unicode.Scalar {
    func hexDigitValue() -> Int? {
        switch self {
        case "0"..."9": return Int(value - 48)
        case "a"..."f": return Int(value - 87)
        case "A"..."F": return Int(value - 55)
        default: return nil
        }
    }
}
