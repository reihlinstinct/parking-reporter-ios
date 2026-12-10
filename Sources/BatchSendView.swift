import SwiftUI

/// Live submit path, slice 5d-2: the explicit confirm and result screen.
/// The only send action is the confirm button; there is no retry button.
struct BatchSendView: View {
    let language: ReviewLanguage
    @ObservedObject var controller: BatchSendController
    @ObservedObject private var coordinator: LiveSendCoordinator
    private let autoPrepare: Bool

    init(language: ReviewLanguage, controller: BatchSendController, autoPrepare: Bool = false) {
        self.autoPrepare = autoPrepare
        self.language = language
        self.controller = controller
        self.coordinator = controller.coordinator
    }

    var body: some View {
        List {
            switch coordinator.phase {
            case .idle:
                Section {
                    Button(language.text("הכנת הדיווחים לשליחה", "Prepare reports to send")) {
                        Task { await controller.prepare() }
                    }
                    .disabled(controller.preparing)
                    .accessibilityIdentifier("send-prepare")
                    Text(language.text("ההכנה מורידה מ-GitHub קובצי כתובות ציבוריים של האזור. GitHub רואה את כתובת ה-IP שלך ואת הקבצים המבוקשים, שמשקפים את הרחוב שהקלדת. דבר לא נשלח לעירייה לפני אישור.",
                                       "Preparing downloads public address files for your area from GitHub. GitHub can see your IP address and which files you request, which reflects the street you typed. Nothing goes to the municipality before you confirm."))
                        .font(.caption).foregroundColor(.secondary)
                        .accessibilityIdentifier("send-prepare-privacy")
                }
                if let failure = controller.failure {
                    Text(failure == .notReady
                         ? language.text("לכל רכב נדרשים קטגוריה, תיאור, רחוב ומספר בית.", "Every vehicle needs a category, description, street and house number.")
                         : language.text("ההכנה נכשלה. דבר לא נשלח.", "Could not prepare the reports. Nothing was sent."))
                        .font(.caption).foregroundColor(.orange)
                        .accessibilityIdentifier("send-prepare-failed")
                }
            case .awaitingConfirmation:
                Section(header: Text(language.text("הדיווחים יישלחו לעירייה. כל דיווח נשלח פעם אחת ולא יישלח שוב אוטומטית.",
                                                   "These reports will be sent to the municipality. Each one is sent once and is never retried automatically."))) {
                    ForEach(controller.summaries) { item in
                        VStack(alignment: .leading) {
                            Text(Localizer.shared.string("batch.vehicle_n", language, ["n": String(item.id + 1)])).font(.headline)
                            Text(item.subjectLabel.isEmpty ? item.category.title(language) : item.subjectLabel)
                            Text(item.address).font(.caption)
                            Text(item.description).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                Section {
                    Button(language.text("אישור ושליחה", "Confirm and send")) {
                        Task { await controller.confirm() }
                    }
                    .disabled(controller.confirming)
                    .accessibilityIdentifier("send-confirm")
                    Button(language.text("ביטול", "Cancel"), role: .cancel) { controller.cancel() }
                        .accessibilityIdentifier("send-cancel")
                }
            case .sending:
                Section { ProgressView().accessibilityIdentifier("send-progress") }
            case .finished(let outcomes):
                Section {
                    ForEach(Array(outcomes.enumerated()), id: \.offset) { index, outcome in
                        HStack {
                            Text(Localizer.shared.string("batch.vehicle_n", language, ["n": String(index + 1)]))
                            Spacer()
                            Text(label(outcome)).font(.caption)
                                .accessibilityIdentifier("send-result-\(index)")
                        }
                    }
                }
            }
            if controller.sendFailed {
                Text(language.text("השליחה נכשלה. בדקו ב״הדיווחים שלי״ מה נשלח לפני ניסיון חוזר.", "The send failed. Check My reports for what was sent before trying again."))
                    .font(.caption).foregroundColor(.orange)
                    .accessibilityIdentifier("send-failed")
            }
        }
        .navigationTitle(language.text("שליחת הדיווחים", "Send reports"))
        .task {
            // Preview screenshots only: stage (never confirm) so the confirm screen can be captured.
            if autoPrepare, case .idle = coordinator.phase { await controller.prepare() }
        }
    }

    private func label(_ outcome: BatchOutcome) -> String {
        switch outcome {
        case .submitted, .alreadySubmitted: return language.text("נשלח", "Sent")
        case .held: return language.text("לא נשלח, יש לבדוק לפני ניסיון חוזר", "Held: not sent, check before trying again")
        case .notAttempted: return language.text("לא נשלח", "Not sent")
        }
    }
}
