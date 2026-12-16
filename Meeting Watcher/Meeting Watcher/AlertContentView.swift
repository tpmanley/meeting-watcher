import SwiftUI

struct AlertContentView: View {
    let meetings: [CalendarMeeting]
    let onJoin: (CalendarMeeting) -> Void
    let onSnooze: (CalendarMeeting) -> Void
    let onDismiss: (CalendarMeeting) -> Void
    let onDismissAll: () -> Void

    @State private var pulse = false

    private var isMultiple: Bool { meetings.count > 1 }

    var body: some View {
        VStack(spacing: 28) {
            Text(isMultiple ? "MULTIPLE MEETINGS IN PROGRESS" : "MEETING IN PROGRESS")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(.red)
                .tracking(4)
                .opacity(pulse ? 1.0 : 0.5)
                .onAppear {
                    withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                        pulse.toggle()
                    }
                }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 32) {
                    ForEach(meetings) { meeting in
                        MeetingChoiceView(
                            meeting: meeting,
                            compact: isMultiple,
                            onJoin: { onJoin(meeting) },
                            onSnooze: { onSnooze(meeting) },
                            onDismiss: { onDismiss(meeting) }
                        )
                    }
                }
                .padding(.vertical, 8)
            }
            .frame(maxHeight: 560)

            if isMultiple {
                Button(action: onDismissAll) {
                    Text("Dismiss All")
                        .font(.system(size: 20, weight: .semibold))
                        .padding(.horizontal, 32)
                        .padding(.vertical, 16)
                        .background(Color.white.opacity(0.15))
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One meeting's title/time/join-button block. `compact` shrinks the type
/// scale when there's more than one on screen at once, so a handful of
/// concurrent meetings still fit without the overlay overflowing.
private struct MeetingChoiceView: View {
    let meeting: CalendarMeeting
    let compact: Bool
    let onJoin: () -> Void
    let onSnooze: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text(meeting.title)
                .font(.system(size: compact ? 32 : 48, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 60)

            Text("\(meeting.start > Date() ? "Starts" : "Started") at \(meeting.start.formatted(date: .omitted, time: .shortened))")
                .font(.system(size: compact ? 16 : 20))
                .foregroundColor(.white.opacity(0.7))

            if let room = meeting.room {
                Text(room)
                    .font(.system(size: compact ? 16 : 20))
                    .foregroundColor(.white.opacity(0.7))
            }

            if let joinButtonLabel = meeting.provider.joinButtonLabel {
                Button(action: onJoin) {
                    Text(joinButtonLabel)
                        .font(.system(size: compact ? 18 : 20, weight: .semibold))
                        .padding(.horizontal, compact ? 28 : 32)
                        .padding(.vertical, compact ? 14 : 16)
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 16) {
                secondaryButton("Remind me in 2 min", action: onSnooze)
                secondaryButton("Dismiss", action: onDismiss)
            }
        }
    }

    private func secondaryButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: compact ? 16 : 20, weight: .semibold))
                .padding(.horizontal, compact ? 20 : 28)
                .padding(.vertical, compact ? 10 : 14)
                .background(Color.white.opacity(0.15))
                .foregroundColor(.white)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}
