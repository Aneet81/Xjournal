import Foundation
import Supabase

/// Existing cloud wire types, independent of Settings and workflow owners.
enum CloudRecordContracts {
    enum SyncScope { case foreground, background }
    struct RemoteRow: Decodable { var record_key: String; var day_key: String?; var conversation_key: String?; var payload: [String:AnyJSON]; var revision:Int }
    struct Acknowledgement: Decodable { var table: String; var record_key: String; var revision:Int }
    struct Upload: Encodable { let records:[SupabaseRecord] }
    struct TurnUpload: Encodable {
        let session_payload: [String: AnyJSON]
        let expected_revision: Int
        init(_ checkpoint: TurnCheckpoint) throws {
            // Match the existing snapshot contract: numeric Foundation dates, regardless of the SDK's ISO encoder.
            if checkpoint.storageVersion == 4 {
                session_payload = try SupabaseRecord.make("session_conversations", checkpoint.session_payload.conversationID.lowercased(),
                    day:checkpoint.session_payload.dayKey,conversation:checkpoint.session_payload.conversationID,
                    value: SessionTranscript(session: checkpoint.session_payload)).payload
            } else {
                // Only an already-persisted old request replays its original compact format.
                session_payload = try SupabaseRecord.make("session_conversations", checkpoint.session_payload.conversationID.lowercased(),
                    day:checkpoint.session_payload.dayKey,conversation:checkpoint.session_payload.conversationID,
                    value: StoredConversation(checkpoint.session_payload)).payload
            }
            expected_revision = checkpoint.expected_revision
        }
    }
    struct AnalysisHandoverSource: Codable {
        let session_id: String
        let source_revision: Int
        let day_key: String
    }
    struct HWMTBackendSchedule: Codable {
        var enabled: Bool
        var managed: Bool
        var minute_of_day: Int
        var time_zone: String
        var updated_at: String?
        var word_threshold: Int
        var first_day: String
        var ai_consent_version: Int?
        var ai_consent_at: String?
        var ai_consent_id: String?
        var local_recovery_pending: Bool? = nil
        var hasAIConsent: Bool { ai_consent_version == AISharingConsent.version && ai_consent_at != nil && ai_consent_id.flatMap(UUID.init(uuidString:)) != nil }
    }
}
