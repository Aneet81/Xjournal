import SwiftUI

struct AISharingConsentView: View {
    @Environment(AISharingConsent.self) private var consent
    @Environment(\.dismiss) private var dismiss
    var onAllowed: (() -> Void)?
    @State private var error: String?
    @State private var retryWithdrawal = false
    var body: some View {
        Form {
            Section("OpenAI on this phone") {
                Text("Voice conversations stream your microphone audio to OpenAI. Journal organization, reflection and recall send conversation text and relevant saved journal or profile context, which may include sensitive personal information. OpenAI returns spoken replies and journal results.")
                Text("This permission covers these AI features on this phone. Typing, reading and saving journals do not require it. Microphone permission and Supabase backup approval are separate.")
                Text("You can stop future sharing here. Data already sent cannot be recalled by this switch. OpenAI may retain data under its API data policies.")
                Link("OpenAI API data policies", destination: URL(string: "https://developers.openai.com/api/docs/guides/your-data")!)
                if consent.allowed {
                    Button("Stop sharing from this phone", role: .destructive) { choose(false) }.accessibilityIdentifier("stop-ai-sharing")
                } else {
                    Button("Allow sharing with OpenAI") { choose(true) }
                        .accessibilityIdentifier("allow-ai-sharing")
                    Button("Not now") { dismiss() }
                }
                if retryWithdrawal { Button("Retry stopping sharing") { choose(false) } }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
            Section("Scheduled analysis") {
                Text("Server HWMT analysis is separate. Its permission and schedule are managed in Settings → AI usage and apply even when the phone is closed.").font(.footnote)
            }
        }
        .navigationTitle("AI sharing").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
    }
    private func choose(_ allowed: Bool) {
        do { try consent.choose(allowed); error = nil; retryWithdrawal = false; if allowed { dismiss(); onAllowed?() } }
        catch { self.error = error.localizedDescription; retryWithdrawal = !allowed }
    }
}
