import SwiftUI

/// Displays the actual frozen report and exact outgoing JPEG. This approval only
/// permits local export. A later protected broker must independently check case
/// approval, reporter identity, historical exclusions and workflow source pins.
struct WorkflowReportReviewView: View {
    let review: WorkflowReportReview
    let categoryTitle: String
    let language: ReviewLanguage
    let approve: (WorkflowReportApproval) -> Void
    let cancel: () -> Void
    private var image: UIImage? { try? review.prepared.imageForReview() }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(language.text("בדיקה לייצוא מקומי בלבד. שום דיווח לא יישלח.", "Review for local export only. No report will be sent."))
                        .font(.headline).accessibilityIdentifier("workflow-local-only")
                    if let image = image {
                        Image(uiImage: image).resizable().scaledToFit()
                            .accessibilityLabel(language.text("תצוגת JPEG מדויקת", "Exact JPEG preview"))
                    }
                    Text(categoryTitle).font(.headline)
                    Text(review.fields.subjectCode).font(.caption.monospaced())
                    Text(review.fields.locationDescription)
                    if let plate = review.fields.plate, !plate.isEmpty {
                        Text(plate).font(.title3.monospaced()).environment(\.layoutDirection, .leftToRight)
                    }
                    Text(review.fields.text).accessibilityIdentifier("workflow-exact-text")
                    Text("ITM: \(review.fields.coordinateX), \(review.fields.coordinateY)")
                        .font(.caption.monospaced()).environment(\.layoutDirection, .leftToRight)
                    Text(language.text("פרטי השולח, האישור להגשה ומניעת כפילויות ייבדקו בנפרד במסלול ההגשה הקיים. ייצוא אינו אישור שהעירייה קיבלה דיווח.", "Reporter identity, filing approval and duplicate protection must be checked separately in the existing workflow. Export does not mean the municipality received a report."))
                        .font(.caption).foregroundColor(.secondary)
                    Button(language.text("בדקתי, שמירה מקומית", "Reviewed, save locally")) { approve(review.approve()) }
                        .buttonStyle(.borderedProminent).frame(minHeight: 44)
                        .disabled(image == nil).accessibilityIdentifier("workflow-approve-local-export")
                }.padding()
            }.navigationTitle(language.text("בדיקת דיווח מלא", "Review full report"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button(language.text("ביטול", "Cancel")) { cancel() } }
        }.navigationViewStyle(.stack).environment(\.layoutDirection, language.direction)
    }
}
