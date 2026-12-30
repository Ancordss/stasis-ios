import SwiftUI
import UIKit

/// Invisible text field that captures the software and hardware keyboard and
/// translates input into `TEXT` / `KEY` events without forwarding accumulated text.
struct KeyboardCaptureView: UIViewRepresentable {
    let isFocused: Bool
    let onText: (String) -> Void
    let onKey: (UInt32) -> Void
    let onEndEditing: () -> Void

    func makeUIView(context: Context) -> KeyboardCaptureTextField {
        let field = KeyboardCaptureTextField()
        field.configure()
        field.onText = onText
        field.onKey = onKey
        field.onEndEditing = onEndEditing
        field.setFocused(isFocused)
        return field
    }

    func updateUIView(_ uiView: KeyboardCaptureTextField, context: Context) {
        uiView.onText = onText
        uiView.onKey = onKey
        uiView.onEndEditing = onEndEditing
        uiView.setFocused(isFocused)
    }
}

@MainActor
final class KeyboardCaptureTextField: UITextField, UITextFieldDelegate {
    var onText: ((String) -> Void)?
    var onKey: ((UInt32) -> Void)?
    var onEndEditing: (() -> Void)?

    private var wantsFocus = false
    private static let sentinel = "\u{200B}"
    private static let keyCommandsByInput: [String: UInt32] = {
        var map: [String: UInt32] = [
            UIKeyCommand.inputUpArrow: KeyboardMapping.keycodeDPadUp,
            UIKeyCommand.inputDownArrow: KeyboardMapping.keycodeDPadDown,
            UIKeyCommand.inputLeftArrow: KeyboardMapping.keycodeDPadLeft,
            UIKeyCommand.inputRightArrow: KeyboardMapping.keycodeDPadRight,
            "\t": KeyboardMapping.keycodeTab,
        ]
        return map
    }()

    func configure() {
        delegate = self
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        keyboardType = .default
        returnKeyType = .default
        textContentType = nil
        tintColor = .clear
        textColor = .clear
        backgroundColor = .clear
        borderStyle = .none
        isAccessibilityElement = false
        text = Self.sentinel
    }

    func setFocused(_ focused: Bool) {
        wantsFocus = focused
        if focused {
            if !isFirstResponder, window != nil {
                _ = becomeFirstResponder()
            }
        } else if isFirstResponder {
            _ = resignFirstResponder()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, wantsFocus, !isFirstResponder {
            _ = becomeFirstResponder()
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        Self.keyCommandsByInput.keys.map { input in
            let command = UIKeyCommand(
                input: input,
                modifierFlags: [],
                action: #selector(handleHardwareKeyCommand(_:))
            )
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    @objc private func handleHardwareKeyCommand(_ command: UIKeyCommand) {
        guard let input = command.input,
              let keycode = Self.keyCommandsByInput[input] else { return }
        onKey?(keycode)
    }

    // MARK: UITextFieldDelegate

    func textFieldDidBeginEditing(_ textField: UITextField) {
        text = Self.sentinel
        if let end = textRange(from: endOfDocument, to: endOfDocument) {
            selectedTextRange = end
        }
    }

    func textField(
        _ textField: UITextField,
        shouldChangeCharactersIn range: NSRange,
        replacementString string: String
    ) -> Bool {
        if string.isEmpty {
            if range.length > 0 {
                onKey?(KeyboardMapping.keycodeDelete)
            }
            return false
        }

        if string == "\t" {
            onKey?(KeyboardMapping.keycodeTab)
            return false
        }

        if string.contains("\n") {
            let parts = string.components(separatedBy: "\n")
            for (index, part) in parts.enumerated() {
                if !part.isEmpty {
                    onText?(part)
                }
                if index < parts.count - 1 {
                    onKey?(KeyboardMapping.keycodeEnter)
                }
            }
            return false
        }

        onText?(string)
        return false
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        onKey?(KeyboardMapping.keycodeEnter)
        return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        onEndEditing?()
    }
}
