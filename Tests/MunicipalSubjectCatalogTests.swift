import XCTest
@testable import ParkingReporter

final class MunicipalSubjectCatalogTests: XCTestCase {
    private func row(_ code: String = "1144", _ flag: Bool? = nil, name: String = "topic", path: [String] = ["topic"]) -> MunicipalSubject {
        MunicipalSubject(code: code, name: name, path: path, plateRequired: flag)
    }
    private func data(_ subjects: [MunicipalSubject], version: Int = 1, fingerprint: String? = nil) throws -> Data {
        let rows: [[String: Any]] = subjects.map { row in
            var value: [String: Any] = ["code": row.code, "name": row.name, "path": row.path]
            if let flag = row.plateRequired { value["plateRequired"] = flag }
            return value
        }
        return try JSONSerialization.data(withJSONObject: ["version": version, "captured_at": "2026-01-01", "verified_live_at": "2026-01-02",
            "fingerprint_sha256": fingerprint ?? MunicipalSubjectCatalog.canonicalFingerprint(subjects), "subjects": rows])
    }
    func testBundledAndroidSnapshotAndKnownMapping() throws {
        let catalog = try MunicipalSubjectCatalog.bundled()
        XCTAssertEqual(catalog.subjects.count, 86)
        XCTAssertEqual(catalog.capturedAt, "2026-10-05"); XCTAssertEqual(catalog.verifiedLiveAt, "2026-11-08")
        XCTAssertEqual(catalog.fingerprint, MunicipalSubjectCatalog.bundledFingerprint)
        XCTAssertFalse(catalog.byCode("1145").isEmpty)
        for category in ReportCategory.allCases where category != .unknown {
            let code = try XCTUnwrap(category.municipalSubjectCode)
            XCTAssertFalse(catalog.byCode(code).isEmpty)
        }
        XCTAssertEqual(ReportCategory.sidewalkParking.municipalSubjectCode, "1145")
        XCTAssertEqual(ReportCategory.brokenSign.municipalSubjectCode, "17841")
        XCTAssertEqual(ReportCategory.fadedCrosswalk.municipalSubjectCode, "1137")
        XCTAssertNil(ReportCategory.unknown.municipalSubjectCode)
    }
    func testFingerprintAndVersionRefuse() throws {
        XCTAssertThrowsError(try MunicipalSubjectCatalog(data: data([row()], version: 2)))
        XCTAssertThrowsError(try MunicipalSubjectCatalog(data: data([row()], fingerprint: String(repeating: "0", count: 64))))
        XCTAssertThrowsError(try MunicipalSubjectCatalog(data: data([row()]), expectedFingerprint: String(repeating: "0", count: 64)))
        XCTAssertNoThrow(try MunicipalSubjectCatalog(data: data([row()]), expectedFingerprint: MunicipalSubjectCatalog.canonicalFingerprint([row()])))
    }
    func testRowAndSizeBoundsRefuse() throws {
        for rows in [[], [row("")], [row("１２３")], [row("12x")], [row(name: " \n")], [row(path: [])], [row(path: Array(repeating: "x", count: 17))]] {
            XCTAssertThrowsError(try MunicipalSubjectCatalog(data: data(rows)))
        }
        XCTAssertThrowsError(try MunicipalSubjectCatalog(data: Data(repeating: 32, count: 2 * 1024 * 1024 + 1)))
        XCTAssertThrowsError(try MunicipalSubjectCatalog(data: data(Array(repeating: row(), count: 10_001))))
        XCTAssertNoThrow(try MunicipalSubjectCatalog(data: data([row(path: Array(repeating: "x", count: 16))])))
    }
    func testMetadataStrictBooleanAndConflicts() throws {
        let bytes = try data([row("9", false)])
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let invalids: [Any] = ["false", 0, 1]
        for invalid in invalids {
            var changed = root
            changed["subjects"] = [["code": "9", "name": "x", "path": ["x"], "plateRequired": invalid]]
            XCTAssertThrowsError(try MunicipalSubjectCatalog(data: JSONSerialization.data(withJSONObject: changed)))
        }
        XCTAssertThrowsError(try MunicipalSubjectCatalog(data: data([row("9", true), row("9", false)])))
        XCTAssertNoThrow(try MunicipalSubjectCatalog(data: data([row("9"), row("9", false)])))
        XCTAssertNotEqual(MunicipalSubjectCatalog.canonicalFingerprint([row("9")]), MunicipalSubjectCatalog.canonicalFingerprint([row("9", false)]))
    }
    func testMetadataAdditiveOverridesAndRemovedCodes() throws {
        let topics = [row("1144"), row("1145", false), row("9", true), row("10")]
        XCTAssertTrue(try MunicipalPlatePolicy.required(code: "1144", topics: topics))
        XCTAssertFalse(try MunicipalPlatePolicy.required(code: "1145", topics: topics))
        XCTAssertTrue(try MunicipalPlatePolicy.required(code: "9", topics: topics))
        XCTAssertFalse(try MunicipalPlatePolicy.required(code: "10", topics: topics))
        XCTAssertTrue(try MunicipalPlatePolicy.required(code: "1145", topics: topics, enables: ["1145"]))
        XCTAssertTrue(try MunicipalPlatePolicy.required(code: "10", topics: topics, enables: ["10"]))
        XCTAssertFalse(try MunicipalPlatePolicy.required(code: "missing", topics: topics, enables: ["missing"]))
        XCTAssertFalse(try MunicipalPlatePolicy.required(code: nil, topics: topics))
        XCTAssertThrowsError(try MunicipalPlatePolicy.required(code: "9", topics: [row("9", true), row("9", false)]))
    }
    func testRenamingDoesNotMovePolicyAndDraftFollowsCategory() throws {
        XCTAssertTrue(try MunicipalPlatePolicy.required(code: "10", topics: [row("10", name: "renamed")], enables: ["10"]))
        XCTAssertFalse(try MunicipalPlatePolicy.required(code: "11", topics: [row("11", name: "renamed")], enables: ["10"]))
        var draft = CategoryReviewDraft(); XCTAssertNil(draft.municipalSubjectCode)
        draft.select(.sidewalkParking); XCTAssertEqual(draft.municipalSubjectCode, "1145")
        draft.select(.brokenSign); XCTAssertEqual(draft.municipalSubjectCode, "17841")
        draft.select(.unknown); XCTAssertNil(draft.municipalSubjectCode)
    }
    func testFingerprintOrderAndEscaping() {
        let rows = [row("2", name: "עברית\"\n\\\t\u{0001}", path: ["x\r\u{0008}\u{000C}"]), row("1", true)]
        XCTAssertEqual(MunicipalSubjectCatalog.canonicalFingerprint(rows), MunicipalSubjectCatalog.canonicalFingerprint(Array(rows.reversed())))
        // Expected hash is computed independently with Python json.dumps(ensure_ascii=False), sorted rows and SHA256.
        XCTAssertEqual(MunicipalSubjectCatalog.canonicalFingerprint(rows), "04595d27e9f4961a6a2ca4dd95c5044b22b7c63236d1aabfcb8788a8695595b4")
        let androidGolden = [
            row("1145", name: "חנייה אסורה - חנייה על מדרכה", path: ["חנייה", "חנייה אסורה - חנייה על מדרכה"]),
            row("9", name: "a\"b\\c", path: ["x", "a\"b\\c"])
        ]
        XCTAssertEqual(MunicipalSubjectCatalog.canonicalFingerprint(androidGolden), "e019d9f5c5b1616436beede1e7b606f5d38f91e7064937f4043052534ead53f8")
    }
}
