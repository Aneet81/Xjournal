import SwiftUI

/// Customer entry point; reuses the existing account authority and email-link/code flow.
struct AccountSignInView: View {
    @Environment(SupabaseBackup.self) private var backup
    @State private var email = ""
    @State private var code = ""
    @State private var requested = false
    private enum Input: Hashable { case email, code }
    @FocusState private var input: Input?
    private var address: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validEmail: Bool { address.contains("@") && !address.contains(where: \.isWhitespace) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Your journal. Your space.").font(.title2)
                    Text("Sign in to your SELF TALK account.")
                }
                Section {
                    TextField("Email", text: $email)
                        .textInputAutocapitalization(.never).keyboardType(.emailAddress)
                        .textContentType(.emailAddress).autocorrectionDisabled()
                        .accessibilityIdentifier("account-email").focused($input, equals: .email)
                    Button("Send sign-in email") {
                        Task { await backup.sendCode(address); requested = true }
                    }.disabled(!validEmail || !backup.configured || backup.isBusy)
                    if requested { Text("Open the link in your email on this phone, or enter a code if your email includes one.").font(.caption) }
                }
                Section("Have an email code?") {
                    TextField("Email code", text: $code).keyboardType(.numberPad)
                        .textContentType(.oneTimeCode).accessibilityIdentifier("account-code").focused($input, equals: .code)
                    Button("Verify code") {
                        Task { await backup.verifyCode(code.trimmingCharacters(in: .whitespacesAndNewlines), email: address) }
                    }.disabled(!validEmail || code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !backup.configured || backup.isBusy)
                }
                Section {
                    if backup.isBusy { ProgressView() }
                    Text(backup.configured ? backup.status : "Sign-in is unavailable in this build.").font(.caption).accessibilityIdentifier("account-status")
                    Text("Beta access is by invitation. Your saved journal stays on this phone when you sign out.").font(.caption)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { input = nil } } }
            .navigationTitle("SELF TALK")
            .accessibilityIdentifier("account-sign-in")
        }
    }
}
