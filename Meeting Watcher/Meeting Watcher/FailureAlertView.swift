import SwiftUI

struct FailureAlertView: View {
    let kind: CalendarFailureTracker.Kind
    let errorMessage: String
    let onFix: () -> Void
    let onRemindLater: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 72))
                .foregroundStyle(.orange)
            Text(kind == .authExpired ? "Disconnected from Google Calendar" : "Can’t check your calendar")
                .font(.system(size: 44, weight: .bold))
            Text("You won’t be alerted about new or changed meetings until this is fixed.")
                .font(.title2)
            Text(errorMessage)
                .font(.body)
                .foregroundStyle(.secondary)

            HStack(spacing: 16) {
                Button(kind == .authExpired ? "Reconnect" : "Try Again", action: onFix)
                    .buttonStyle(.borderedProminent)
                Button("Remind Me in 1 Hour", action: onRemindLater)
                Button("Dismiss", action: onDismiss)
            }
            .controlSize(.extraLarge)
            .padding(.top, 12)
        }
        .multilineTextAlignment(.center)
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }
}
