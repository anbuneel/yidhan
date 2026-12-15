import SwiftUI
import YidhanCore

/// The sign-out confirmation: shown when this phone holds work the server does not
/// (`AppSession.requestSignOut`). The system alert, as "Delete permanently?" uses, with
/// Cancel as the default and "Sign out anyway" destructive.
struct SignOutConfirmationAlert: ViewModifier {
    let confirmation: UnsentWork?
    let onConfirm: () -> Void
    let onCancel: () -> Void

    func body(content: Content) -> some View {
        content.alert(
            SignOutCopy.title,
            isPresented: Binding(
                get: { confirmation != nil },
                // Only the two buttons end it. Clearing here could run before "Sign out
                // anyway" and turn it into a cancel.
                set: { _ in }
            ),
            presenting: confirmation
        ) { _ in
            Button(SignOutCopy.signOutAnyway, role: .destructive, action: onConfirm)
            Button(SignOutCopy.cancel, role: .cancel, action: onCancel)
        } message: { work in
            Text(verbatim: SignOutCopy.message(for: work))
        }
    }
}

extension View {
    func signOutConfirmation(_ confirmation: UnsentWork?, onConfirm: @escaping () -> Void, onCancel: @escaping () -> Void) -> some View {
        modifier(SignOutConfirmationAlert(confirmation: confirmation, onConfirm: onConfirm, onCancel: onCancel))
    }
}
