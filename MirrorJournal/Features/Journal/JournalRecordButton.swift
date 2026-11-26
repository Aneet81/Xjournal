import SwiftUI

struct JournalRecordButton: View {
    var accent = MicAccent.original
    private var micColor: Color {
        switch accent {
        case .original: .primary
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        }
    }
    var isRecording = false
    var isBusy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color(uiColor: .secondarySystemBackground))
                    .frame(width: 88, height: 88)
                Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    .frame(width: 88, height: 88)
                Circle().trim(from: 0.06, to: 0.91)
                    .stroke(Color.primary.opacity(0.3), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Circle().fill(isRecording ? Color.red : Color.accentColor)
                    .frame(width: 5, height: 5).offset(y: -50)
                if isBusy {
                    ProgressView()
                } else {
                    Image(systemName: isRecording ? "stop.fill" : "mic.fill")
                        .font(.system(size: isRecording ? 25 : 30, weight: .semibold))
                        .foregroundStyle(isRecording ? Color.primary : micColor)
                }
            }.frame(width: 100, height: 100).contentShape(Circle())
        }
        .buttonStyle(RecordDiscStyle())
        .disabled(isBusy)
        .accessibilityLabel(isRecording ? "Stop recording" : "Record journal")
    }
}

private struct RecordDiscStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(
                reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.75), value: configuration.isPressed)
    }
}
