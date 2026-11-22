import Foundation

/// The built-in description templates and the shipped mapping from city categories to them.
/// Port of Android core/BuiltInTemplates.kt. The Hebrew wording was approved verbatim by the
/// owner on the authenticated channel, 2026-11-13 06:13 IST ("מאשר את הניסוחים"), after the
/// exact texts were presented for approval; see the observation record of that conversation.
enum BuiltInTemplates {
    static let redWhiteCurb = "red_white_curb"
    static let sidewalkParking = "sidewalk_parking"
    static let disabledBay = "disabled_bay"
    static let generic = "generic"

    private static func t(_ v: String) -> TemplatePart { .text(v) }
    private static func s(_ slot: TemplateSlot) -> TemplatePart { .slot(slot) }

    /// "רכב {vehicle}, " appears only when the registry lookup returned a vehicle.
    private static let vehicleLead: TemplatePart = .optional([t("רכב "), s(.vehicle), t(", ")])

    /// "ברחוב {street} {house} " drops with the street; the house number drops alone.
    private static let whereGroup: TemplatePart = .optional(
        [t("ברחוב "), s(.street), .optional([t(" "), s(.house)]), t(" ")]
    )

    private static func mainSentences(_ middle: String, _ request: String) -> [TemplateSentence] {
        [
            TemplateSentence("where", [vehicleLead, t("מספר רישוי "), s(.plate), t(", \(middle) "), whereGroup, t("בירושלים.")]),
            TemplateSentence("request", [t(request)]),
        ]
    }

    /// The ids of the sentences shared by every template that depend on verified facts.
    static let stateSentenceIds: Set<String> = ["no_disabled_permit", "licence_expired"]

    /// Sentences added to every template by state. Each is a removable chip: deleting it keeps it deleted.
    private static let stateSentences: [TemplateSentence] = [
        TemplateSentence(
            "no_disabled_permit",
            [t("לפי הנתונים הפומביים של משרד התחבורה לא נמצא תו חניה לנכה על מספר הרישוי הזה.")],
            onlyWhenPermit: .checkedNone
        ),
        TemplateSentence(
            "licence_expired",
            [
                t("לפי נתוני משרד התחבורה, תוקף רישיון הרכב הרשום הסתיים ביום "), s(.licenseExpiry),
                .optional([t(" והמבחן האחרון הרשום נערך ביום "), s(.lastTest)]), t("."),
            ]
        ),
    ]

    static let templates: [DescriptionTemplate] = [
        DescriptionTemplate(tag: redWhiteCurb, version: 1,
                            sentences: mainSentences("חונה בצמוד לאבן שפה המסומנת באדום-לבן", "אבקש לשלוח פקח לבדיקת החניה האסורה ולאכיפה בהתאם לדין.") + stateSentences),
        DescriptionTemplate(tag: sidewalkParking, version: 1,
                            sentences: mainSentences("חונה על המדרכה", "אבקש לשלוח פקח לבדיקת החניה האסורה ולאכיפה בהתאם לדין.") + stateSentences),
        DescriptionTemplate(tag: disabledBay, version: 1,
                            sentences: mainSentences("חונה בחניית נכים", "אבקש לשלוח פקח לבדוק אם קיים תו חניה לנכה בתוקף ולאכוף בהתאם לדין.") + stateSentences),
        DescriptionTemplate(tag: generic, version: 1,
                            sentences: mainSentences("חונה", "אבקש לשלוח פקח לבדיקה ולאכיפה בהתאם לדין.") + stateSentences),
    ]

    static func byTag(_ tag: String) -> DescriptionTemplate? { templates.first { $0.tag == tag } }

    /// City code first, the recorded name beside it so a renamed category is flagged. Codes and names
    /// from the bundled taxonomy snapshot Resources/taxonomy/municipal_subjects.json.
    static let shippedMapping: [TemplateMappingEntry] = [
        TemplateMappingEntry("1144", "חנייה אסורה- אדום לבן / אין עצירה", redWhiteCurb),
        TemplateMappingEntry("1145", "חנייה אסורה - חנייה על מדרכה", sidewalkParking),
        TemplateMappingEntry("1153", "חנייה אסורה - חניית רכב במקום המיועד לנכה", disabledBay),
    ]
}
