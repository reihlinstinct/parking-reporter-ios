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
    /// Non-bundled datasets (fetched and cached at runtime) this notice
    /// covers, so a test can prove downloaded inputs have notices too.
    let loadedData: [String]
    let title: String
    let body: String
    /// External reference links; labels are the URLs themselves, always LTR.
    let links: [String]
}

enum DataNotices {
    /// Bundle-root data resources the app ships. Kept next to the notices so
    /// the coverage test fails when a dataset is added without a notice.
    static let shippedDataResources = ["address-index", "municipal_subjects", "topic_aliases"]

    /// Runtime-fetched datasets (not bundle resources) that must also carry a
    /// notice. The region shards are fetched and hash-verified on demand by
    /// AddressRepository, so no bundle-resource test can cover them.
    static let loadedDatasets = ["cbs-region-shards"]

    static func all(_ language: ReviewLanguage) -> [DataNotice] {
        [
            DataNotice(
                id: "osm-address-points",
                resources: ["address-index"],
                loadedData: [],
                title: language.text("נקודות כתובות (OpenStreetMap)", "Address points (OpenStreetMap)"),
                body: language.text(
                    "מספרי הבתים במאגר הכתובות הלא-מקוון מזוהים על ידי הפרויקט כמקורם ב-© OpenStreetMap contributors, ברישיון ODbL 1.0, בתחום השיפוט של עיריית ירושלים. המחולל המקורי של קובץ הנתונים המוצמד ותמונות המקור המדויקות שלו לא שוחזרו, ולכן הייחוס משקף את זיהוי הבעלים ולא מוצא ששוחזר באופן בלתי תלוי.",
                    "House numbers in the offline address dataset are identified by the project as coming from © OpenStreetMap contributors, licensed under ODbL 1.0, within the Jerusalem municipality boundary. The pinned dataset's original generator and exact source snapshots were not recovered, so this attribution reflects the owner's identification rather than independently recovered provenance."
                ),
                links: ["https://www.openstreetmap.org/copyright", "https://opendatacommons.org/licenses/odbl/1-0/"]
            ),
            DataNotice(
                id: "street-registry",
                resources: ["address-index"],
                loadedData: [],
                title: language.text("קודי ושמות רחובות", "Street codes and names"),
                body: language.text(
                    "קודי ושמות הרחובות מזוהים כמקורם ברשימת הרחובות הלאומית של רשות האוכלוסין וההגירה באתר data.gov.il, בכפוף לתנאי השימוש של האתר. המחולל המקורי של קובץ הנתונים המוצמד לא שוחזר, ולכן מקור קלט הרחובות אינו מאומת באופן בלתי תלוי.",
                    "Street codes and names are identified as coming from the national street registry of the Population and Immigration Authority on data.gov.il, under that site's terms of use. The pinned dataset's original generator was not recovered, so the street-input provenance is not independently verified."
                ),
                links: ["https://data.gov.il/terms-of-use"]
            ),
            DataNotice(
                id: "subject-catalog",
                resources: ["municipal_subjects", "topic_aliases"],
                loadedData: [],
                title: language.text("קטלוג נושאי הדיווח", "Report subject catalog"),
                body: language.text(
                    "קטלוג הנושאים הלא-מקוון הוא עותק מוצמד של קטלוג הנושאים של מוקד 106 ירושלים, שנלכד ב-05.10.2026 ואומת מול הקטלוג המקוון ב-08.11.2026. הוא אינו מתעדכן בזמן אמת.",
                    "The offline subject catalog is a pinned snapshot of the Jerusalem 106 hotline subject catalog, captured on 2026-10-05 and verified against the live catalog on 2026-11-08. It does not update in real time."
                ),
                links: []
            ),
            DataNotice(
                id: "cbs-geography",
                resources: [],
                loadedData: ["cbs-region-shards"],
                title: language.text("גבולות אזורים סטטיסטיים (הלמ\"ס)", "Statistical area boundaries (CBS)"),
                body: language.text(
                    "שיוך הכתובת לאזור מתבסס על קובץ האזורים הסטטיסטיים 2022 של הלשכה המרכזית לסטטיסטיקה (הלמ\"ס), שהתקבל ב-19.11.2026, בכפוף לרישיון השימוש הפתוח של הלמ\"ס. נעשה שימוש בפיתוח טכני גלוי: תת-הקבוצה של ירושלים, המרה ל-WGS84 והסרת שדות דמוגרפיים. ייתכן שהגבולות אינם תואמים את התחום המוניציפלי העדכני. הלמ\"ס אינה נותנת חסות לאפליקציה.",
                    "Assigning an address to a region uses the Israel Central Bureau of Statistics (CBS) Statistical Areas 2022 file, accessed 19 November 2026, under the CBS Open License. A disclosed technical derivative is used: the Jerusalem subset, WGS84 conversion and removal of demographic fields. The boundaries may not match the current municipal boundary. CBS does not sponsor or endorse this app."
                ),
                links: [
                    "https://www.cbs.gov.il/he/Pages/%D7%A8%D7%99%D7%A9%D7%99%D7%95%D7%9F-%D7%A9%D7%99%D7%9E%D7%95%D7%A9.aspx",
                    "https://www.cbs.gov.il/he/publications/DocLib/2022/%D7%A7%D7%98%D7%9C%D7%95%D7%92/1.%20%D7%99%D7%99%D7%A9%D7%95%D7%91%D7%99%D7%9D%20%D7%95%D7%97%D7%9C%D7%95%D7%A7%D7%95%D7%AA%20%D7%92%D7%90%D7%95%D7%92%D7%A8%D7%A4%D7%99%D7%95%D7%AA/census_2022_statistical_areas_2022.gdb.zip",
                ]
            ),
            DataNotice(
                id: "third-party-code",
                resources: [],
                loadedData: [],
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
