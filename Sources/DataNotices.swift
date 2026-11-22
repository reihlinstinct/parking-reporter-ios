import Foundation

/// A third-party license or data-source notice for something this app
/// actually ships (issue #91). Notices are offline-readable: the text is in
/// code next to the localized UI strings, and links open externally only
/// when tapped.
struct DataNotice: Equatable {
    let id: String
    /// Bundle-root resource names (no extension) this notice covers, so a
    /// test can prove every shipped dataset has a notice. Empty when the
    /// notice covers shipped code rather than data.
    let resources: [String]
    let title: String
    let body: String
    /// External reference links; labels are the URLs themselves, always LTR.
    let links: [String]
}

enum DataNotices {
    /// Bundle-root data resources the app ships. Kept next to the notices so
    /// the coverage test fails when a dataset is added without a notice.
    static let shippedDataResources = ["address-index", "municipal_subjects", "topic_aliases"]

    static func all(_ language: ReviewLanguage) -> [DataNotice] {
        [
            DataNotice(
                id: "osm-address-points",
                resources: ["address-index"],
                title: language.text("נקודות כתובות (OpenStreetMap)", "Address points (OpenStreetMap)"),
                body: language.text(
                    "מספרי הבתים במאגר הכתובות הלא-מקוון מקורם ב-© OpenStreetMap contributors, ברישיון ODbL 1.0, ונאספו בתחום השיפוט של עיריית ירושלים.",
                    "House numbers in the offline address dataset come from © OpenStreetMap contributors, licensed under ODbL 1.0, collected within the Jerusalem municipality boundary."
                ),
                links: ["https://www.openstreetmap.org/copyright", "https://opendatacommons.org/licenses/odbl/1-0/"]
            ),
            DataNotice(
                id: "street-registry",
                resources: ["address-index"],
                title: language.text("קודי ושמות רחובות", "Street codes and names"),
                body: language.text(
                    "קודי ושמות הרחובות מקורם ברשימת הרחובות הלאומית של רשות האוכלוסין וההגירה באתר data.gov.il, בכפוף לתנאי השימוש של האתר.",
                    "Street codes and names come from the national street registry of the Population and Immigration Authority on data.gov.il, under that site's terms of use."
                ),
                links: ["https://data.gov.il/terms-of-use"]
            ),
            DataNotice(
                id: "subject-catalog",
                resources: ["municipal_subjects", "topic_aliases"],
                title: language.text("קטלוג נושאי הדיווח", "Report subject catalog"),
                body: language.text(
                    "קטלוג הנושאים הלא-מקוון הוא עותק מוצמד של קטלוג הנושאים של מוקד 106 ירושלים, שנלכד ב-05.10.2026 ואומת מול הקטלוג המקוון ב-08.11.2026. הוא אינו מתעדכן בזמן אמת.",
                    "The offline subject catalog is a pinned snapshot of the Jerusalem 106 hotline subject catalog, captured on 2026-10-05 and verified against the live catalog on 2026-11-08. It does not update in real time."
                ),
                links: []
            ),
            DataNotice(
                id: "third-party-code",
                resources: [],
                title: language.text("קוד צד שלישי", "Third-party code"),
                body: language.text(
                    "האפליקציה בנויה על מסגרות המערכת של Apple בלבד ואינה כוללת ספריות קוד של צד שלישי.",
                    "This app builds on Apple system frameworks only and bundles no third-party code libraries."
                ),
                links: []
            ),
        ]
    }
}
