import SwiftUI
import UIKit

// UITextField's delegate rejects invalid edits before its native text storage changes.
// A SwiftUI Binding setter alone can refuse model updates yet leave rejected text on screen.
struct PlateInputField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }
    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = placeholder
        field.accessibilityLabel = placeholder
        field.delegate = context.coordinator
        field.keyboardType = .default
        field.autocapitalizationType = .allCharacters
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.textAlignment = .left
        field.semanticContentAttribute = .forceLeftToRight
        field.font = UIFont.preferredFont(forTextStyle: .title3)
        field.adjustsFontForContentSizeCategory = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }
    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.text = $text
        field.placeholder = placeholder
        field.accessibilityLabel = placeholder
        if field.text != text { field.text = text }
    }
    final class Coordinator: NSObject, UITextFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func textField(_ field: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            let current = field.text ?? ""
            guard range.location <= (current as NSString).length,
                  NSMaxRange(range) <= (current as NSString).length else { return false }
            return PlateDetect.allowed((current as NSString).replacingCharacters(in: range, with: string))
        }
        @objc func changed(_ field: UITextField) {
            let value = field.text ?? ""
            if PlateDetect.allowed(value) { text.wrappedValue = value }
            else { field.text = text.wrappedValue }
        }
    }
}
