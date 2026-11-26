import Foundation
import Observation
import Supabase

/// Sole owner of SDK login identity and generation. Cloud workflows may observe but not mutate authority.
@MainActor @Observable
final class SupabaseAccountSession {
    let client: SupabaseClient?
    private let defaults: UserDefaults
    private let diagnostics: AppDiagnostics
    private(set) var userID: UUID? { didSet { bindAIConsent() } }
    private(set) var email: String?
    private(set) var generation = UUID() { didSet { bindAIConsent() } }
    private(set) var signOutRevision = UUID()
    private var aiConsentSuspended = false
    var aiSharingConsent: AISharingConsent? { didSet { bindAIConsent() } }
    var aiSharingScope: String? { aiConsentSuspended || userID == nil ? nil : profileScope }
    private var approvalKey: String { "supabase.approved." + (userID?.uuidString ?? "none") }
    var onInvalidated: () -> Void = {}
    var onAccepted: () async -> Void = {}
    var onStatus: (String) -> Void = { _ in }
    init(client: SupabaseClient?, defaults: UserDefaults, diagnostics: AppDiagnostics) {
        self.client = client; self.defaults = defaults; self.diagnostics = diagnostics
    }
    private func bindAIConsent() { aiSharingConsent?.bind(aiSharingScope, session: memoryScope) }
    var profileScope: String? {
        if let userID { return "account:" + userID.uuidString }
        return defaults.string(forKey: "supabase.localOwner") == nil ? "device" : nil
    }
    var layoutOwner: UUID? {
        Self.layoutOwner(verified: userID, cached: client?.auth.currentSession?.user.id,
                         lastVerified: defaults.string(forKey: "myUI.verifiedOwner"),
                         signedOut: defaults.bool(forKey: "offlineRecording.signedOut"))
    }
    static func layoutOwner(verified: UUID?, cached: UUID?, lastVerified: String?, signedOut: Bool) -> UUID? {
        guard !signedOut else { return nil }
        if let verified { return cached == verified ? verified : nil }
        guard let cached, cached.uuidString == lastVerified else { return nil }
        return cached
    }

    var offlineRecordingScope: String? {
        guard !defaults.bool(forKey: "offlineRecording.signedOut") else { return nil }
        if let current = client?.auth.currentSession?.user.id {
            guard userID == nil || userID == current,
                  defaults.string(forKey: "supabase.localOwner").map({ $0 == current.uuidString }) ?? (current == userID)
            else { return nil }
            return "account:" + current.uuidString
        }
        guard userID == nil else { return nil }
        return nil
    }
    /// Local journal access is independent of network availability, but explicit sign-out locks it.
    /// A cold offline launch may use only the cached SDK identity matching the bound store.
    var journalAccessScope: String? {
        guard !defaults.bool(forKey: "offlineRecording.signedOut") else { return nil }
        if let userID {
            guard client?.auth.currentSession?.user.id == userID else { return nil }
            return "account:" + userID.uuidString
        }
        guard let cached = client?.auth.currentSession?.user.id,
              defaults.string(forKey: "supabase.localOwner") == cached.uuidString else { return nil }
        return "account:" + cached.uuidString
    }

    var diagnosticsScope: String? {
        if let userID {return "account:"+userID.uuidString}
        if let raw=defaults.string(forKey:"supabase.localOwner"),let id=UUID(uuidString:raw) {return "account:"+id.uuidString}
        return "device"
    }
    var memoryScope: String? { userID.map { $0.uuidString + generation.uuidString } }
    var hasCombinedConsent: Bool {
        guard let userID, let consent = aiSharingConsent else { return false }
        return consent.owner == "account:" + userID.uuidString && consent.journalServicesApproved
    }
    var enabled: Bool { hasCombinedConsent && defaults.bool(forKey:approvalKey) }

    func configure() async {
        diagnostics.bindOwner(diagnosticsScope)
        guard let client, !defaults.bool(forKey: "offlineRecording.signedOut") else { return }
        do { let session = try await client.auth.session; try await accept(session.user.id, email: session.user.email) }
        catch { if userID == nil { onStatus("Sign in to Supabase") } }
    }
    private func invalidateOwnerView() {
        generation = UUID(); userID = nil; email = nil
        diagnostics.bindOwner(diagnosticsScope)
        onInvalidated()
    }
    func requireOwner(_ owner: UUID, token: UUID) async throws {
        guard let client else { throw SupabaseBackupError.configuration }
        guard userID == owner, generation == token else { throw SupabaseBackupError.differentOwner }
        let session: Session
        do { session=try await client.auth.session }
        catch {
            if userID == owner, generation == token { invalidateOwnerView() }
            throw error
        }
        // A stale callback must not invalidate a newer, independently verified owner view.
        guard userID == owner, generation == token else { throw SupabaseBackupError.differentOwner }
        guard session.user.id == owner else { invalidateOwnerView(); throw SupabaseBackupError.differentOwner }
    }
    func aiGatewayToken() async throws -> String {
        guard let owner = userID, let client else { throw SupabaseBackupError.configuration }
        let token = generation
        try await requireOwner(owner, token: token)
        let session = try await client.auth.session
        guard userID == owner, generation == token, session.user.id == owner else { throw SupabaseBackupError.differentOwner }
        return session.accessToken
    }
    private func accept(_ id:UUID,email:String?, explicitSignIn: Bool = false) async throws {
        guard let client else { throw SupabaseBackupError.configuration }
        guard explicitSignIn || !defaults.bool(forKey: "offlineRecording.signedOut") else { throw SupabaseBackupError.differentOwner }
        if userID != id { invalidateOwnerView() }
        let token=generation
        let session=try await client.auth.session
        guard generation == token else { throw SupabaseBackupError.differentOwner }
        guard session.user.id == id else { invalidateOwnerView(); throw SupabaseBackupError.differentOwner }
        // Legacy RPC name: approved account membership, not the product owner or an admin role.
        let owner:Bool=try await client.rpc("is_journal_owner").execute().value
        let current=try await client.auth.session
        guard generation == token else { throw SupabaseBackupError.differentOwner }
        guard owner, current.user.id == id,
              defaults.string(forKey:"supabase.localOwner").map({ $0 == id.uuidString }) ?? true else {
            defaults.removeObject(forKey: "myUI.verifiedOwner")
            invalidateOwnerView(); throw SupabaseBackupError.differentOwner
        }
        defaults.set(id.uuidString, forKey: "myUI.verifiedOwner")
        if explicitSignIn { defaults.removeObject(forKey: "offlineRecording.signedOut") }
        aiConsentSuspended=false
        // Bind retained local data before exposing journal access, independently of upload consent.
        // Otherwise a second account could adopt pre-backup entries after the first signs out.
        defaults.set(id.uuidString, forKey: "supabase.localOwner")
        self.userID=id; self.email=email; onStatus(enabled ? "Ready" : "Review existing records before backup")
        diagnostics.bindOwner(diagnosticsScope)
        await onAccepted()
    }
    func sendCode(_ address: String) async throws {
        guard let client else { throw SupabaseBackupError.configuration }
        try await client.auth.signInWithOTP(email: address.trimmingCharacters(in: .whitespacesAndNewlines), redirectTo: URL(string: "journalvoice://auth"), shouldCreateUser: true)
        onStatus("Check your email for the sign-in link or code")
    }
    func verifyCode(_ code: String, email: String) async throws {
        guard let client else { throw SupabaseBackupError.configuration }
        let logout = signOutRevision
        _ = try await client.auth.verifyOTP(email: email, token: code, type: .email)
        let session = try await client.auth.session
        guard logout == signOutRevision else { throw SupabaseBackupError.differentOwner }
        try await accept(session.user.id, email: session.user.email, explicitSignIn: true)
    }
    func handle(_ url: URL) async throws {
        guard let client else { throw SupabaseBackupError.configuration }
        let logout = signOutRevision
        let session = try await client.auth.session(from: url)
        guard logout == signOutRevision else { throw SupabaseBackupError.differentOwner }
        try await accept(session.user.id, email: session.user.email, explicitSignIn: true)
    }
    func signOut() async {
        defaults.removeObject(forKey: "myUI.verifiedOwner")
        defaults.set(true, forKey: "offlineRecording.signedOut")
        aiConsentSuspended = true; bindAIConsent()
        // Stop local authority before the SDK's remote logout awaits; never delete pending data.
        let signingOutClient = client
        signOutRevision = UUID()
        invalidateOwnerView()
        let token = generation
        onStatus("Signed out · local journal kept")
        do {
            try await signingOutClient?.auth.signOut()
        } catch {
            guard generation == token, userID == nil else { return }
            onStatus("Signed out on this phone · remote sign-out not confirmed")
        }
    }
}
