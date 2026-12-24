import SwiftUI

/// Two confirmations before something that can't be undone: a dialog that explains what
/// will happen, then an alert that asks one last time. Cancel at either step and nothing happens.
struct OneWayDoor: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let explanation: String
    let finalTitle: String
    let finalMessage: String
    let actionLabel: String
    let action: () -> Void

    @State private var isOnFinalStep = false

    func body(content: Content) -> some View {
        content
            .confirmationDialog(title, isPresented: $isPresented, titleVisibility: .visible) {
                Button("Continue", role: .destructive) {
                    // Let the first popup finish closing before the second one opens.
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        isOnFinalStep = true
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(explanation)
            }
            .alert(finalTitle, isPresented: $isOnFinalStep) {
                Button(actionLabel, role: .destructive, action: action)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(finalMessage)
            }
    }
}

extension View {
    func oneWayDoor(
        isPresented: Binding<Bool>,
        title: String,
        explanation: String,
        finalTitle: String = "Are you sure?",
        finalMessage: String = "This can't be undone.",
        actionLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        modifier(OneWayDoor(isPresented: isPresented, title: title, explanation: explanation,
                            finalTitle: finalTitle, finalMessage: finalMessage, actionLabel: actionLabel,
                            action: action))
    }
}
