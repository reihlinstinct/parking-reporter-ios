import SwiftUI

struct OutgoingPhotoReviewView: View {
    let evidence: PreparedOutgoingEvidence
    let language: ReviewLanguage
    let onApprove: (String) -> Void
    let onCancel: () -> Void
    private let image: UIImage?
    init(evidence: PreparedOutgoingEvidence, language: ReviewLanguage,
         onApprove: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.evidence=evidence;self.language=language;self.onApprove=onApprove;self.onCancel=onCancel
        image=try? evidence.imageForReview()
    }
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    if let image=image {
                        Image(uiImage:image).resizable().scaledToFit().frame(maxWidth:.infinity)
                            .accessibilityLabel(language.text("תצוגת JPEG מדויקת", "Exact JPEG preview"))
                    } else {
                        Text(language.text("לא ניתן להציג את ה-JPEG. אי אפשר לאשר אותו.", "Could not display the JPEG. It cannot be approved."))
                    }
                    Text(language.text("בדקו את ה-JPEG שהוכן לשליחה בעתיד. המקור נשמר בנפרד.", "Review the JPEG prepared for later sending. The original is kept separately."))
                    Text(language.text("גודל JPEG: ", "JPEG size: ")+"\(evidence.width) × \(evidence.height) · \(evidence.jpegForReview().count) B").font(.caption)
                    Button(language.text("בדקתי את ה-JPEG הזה", "I reviewed this JPEG")) { onApprove(evidence.outgoingSHA256) }
                        .buttonStyle(.borderedProminent).disabled(image == nil).frame(minHeight:44)
                }.padding()
            }.navigationTitle(language.text("בדיקת JPEG לשליחה", "Review outgoing JPEG"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button(language.text("ביטול", "Cancel")) { onCancel() } }
        }.navigationViewStyle(.stack).environment(\.layoutDirection,language.direction)
    }
}
