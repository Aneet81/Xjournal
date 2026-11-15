import SwiftUI

struct APIKeySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var errorMessage: String?

    var body: some View {
        #if DEBUG
        Group {
            Form {
                Section("OpenAI API key") {
                    SecureField("Paste key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Stored in Keychain. Live voice and journal processing use OpenAI credit.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Secure API Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        #else
        Text("AI access uses your signed-in account.")
        #endif
    }

    private func save() {
        do {
            try KeychainStore.saveAPIKey(key)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
