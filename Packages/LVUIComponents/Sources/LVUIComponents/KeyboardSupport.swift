import SwiftUI
import UIKit

@MainActor
public enum KeyboardHelper {
    public static func dismiss() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    public static func isInputView(_ view: UIView?) -> Bool {
        var candidate = view
        while let current = candidate {
            if current is UITextField || current is UITextView || current is any UITextInput {
                return true
            }
            candidate = current.superview
        }
        return false
    }
}

/// Keeps the focused input visible when the software keyboard changes the available space.
public final class KeyboardAwareScrollView: UIScrollView {
    public override init(frame: CGRect) {
        super.init(frame: frame)
        observeEditing()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        observeEditing()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func observeEditing() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(revealFocusedInput), name: UIResponder.keyboardDidShowNotification, object: nil)
        center.addObserver(self, selector: #selector(revealFocusedInput), name: UITextField.textDidBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(revealFocusedInput), name: UITextView.textDidBeginEditingNotification, object: nil)
    }

    @objc private func revealFocusedInput() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, let input = self.focusedInput(in: self) else { return }
            window.layoutIfNeeded()
            let inputRect = self.convert(input.bounds, from: input).insetBy(dx: 0, dy: -12)
            self.scrollRectToVisible(inputRect, animated: true)
        }
    }

    private func focusedInput(in view: UIView) -> UIView? {
        if view.isFirstResponder && (view is UITextField || view is UITextView) { return view }
        for child in view.subviews {
            if let input = focusedInput(in: child) { return input }
        }
        return nil
    }
}

public extension UIViewController {
    func enableTapToDismissKeyboard() {
        view.addGestureRecognizer(KeyboardDismissTapGesture { [weak self] in
            self?.view.endEditing(true)
        })
    }
}

/// Keeps text input focused and leaves taps on surrounding controls intact.
public final class KeyboardDismissTapGesture: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    private let allowsSimultaneousRecognition: Bool
    private let shouldDismiss: (UIView?) -> Bool
    private let dismiss: () -> Void

    public init(
        allowsSimultaneousRecognition: Bool = false,
        shouldDismiss: @escaping (UIView?) -> Bool = { _ in true },
        dismiss: @escaping () -> Void
    ) {
        self.allowsSimultaneousRecognition = allowsSimultaneousRecognition
        self.shouldDismiss = shouldDismiss
        self.dismiss = dismiss
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delegate = self
        addTarget(self, action: #selector(dismissKeyboard))
    }

    @objc private func dismissKeyboard() { dismiss() }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard !KeyboardHelper.isInputView(touch.view) else { return false }
        return shouldDismiss(touch.view)
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        allowsSimultaneousRecognition
    }
}

public extension View {
    /// Dismisses the keyboard when the user taps anywhere in the view.
    func hideKeyboardOnTap() -> some View {
        simultaneousGesture(TapGesture().onEnded { KeyboardHelper.dismiss() })
    }

    /// Dismisses the keyboard as soon as the view scrolls.
    func hideKeyboardOnScroll() -> some View {
        scrollDismissesKeyboard(.interactively)
    }
}
