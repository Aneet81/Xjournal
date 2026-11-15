import Foundation
import CryptoKit

struct CloudSyncConfiguration: Equatable {
    let url: String
    let token: String
}

struct JournalSyncPayload: Encodable, Equatable {
    let token: String
    let submissionID: String
    let date: String
    let wakeUp: String
    let studyHours: String
    let workHours: String
    let didRight: String
    let learned: String
    let forTomorrow: String
    let journal: String
    let didWrong: String
    let bedtime: String
    let rating: Double?

    enum CodingKeys: String, CodingKey {
        case token, date, learned, journal, bedtime, rating
        case submissionID = "submission_id"
        case wakeUp = "wake_up"
        case studyHours = "study_hours"
        case workHours = "work_hours"
        case didRight = "did_right"
        case forTomorrow = "for_tomorrow"
        case didWrong = "did_wrong"
    }

    init(entry: DailyEntry, token: String) {
        self.token = token
        // A timestamp alone can collide when two edits share a millisecond.
        // Identical retries keep their ID; changed snapshots cannot share it.
        let revision = [String(entry.updatedAt.timeIntervalSince1970), entry.wakeUp,
                        entry.studyHours, entry.workHours, entry.didRight, entry.learned,
                        entry.forTomorrow, entry.journal, entry.didWrong, entry.bedtime,
                        entry.ratingText]
        let revisionData = Data(revision.map { "\($0.utf8.count):\($0)" }.joined().utf8)
        let digest = SHA256.hash(data: revisionData).map { String(format: "%02x", $0) }.joined()
        submissionID = "\(entry.dayKey)-\(digest)"
        date = entry.dayKey
        wakeUp = entry.wakeUp
        studyHours = entry.studyHours
        workHours = entry.workHours
        didRight = entry.didRight
        learned = entry.learned
        forTomorrow = entry.forTomorrow
        journal = entry.journal
        didWrong = entry.didWrong
        bedtime = entry.bedtime
        rating = entry.ratingNumber ?? entry.rating.map(Double.init)
    }
}

enum CloudSyncService {
    static func sync(_ payload: JournalSyncPayload, configuration: CloudSyncConfiguration,
                     session: URLSession = .shared) async throws -> CloudSyncReceipt {
        guard let url = URL(string: configuration.url), url.scheme == "https" else {
            throw CloudSyncError.notConfigured
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 20
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else { throw CloudSyncError.server }

        return try decodeReceipt(data, expectedDate: payload.date)
    }

    static func decodeReceipt(_ data: Data, expectedDate: String) throws -> CloudSyncReceipt {
        let result = try JSONDecoder().decode(CloudSyncResponse.self, from: data)
        guard result.ok else {
            throw CloudSyncError.rejected(result.error ?? "The Google Sheet rejected the entry.")
        }
        guard result.date == expectedDate else {
            throw CloudSyncError.invalidReceipt
        }
        return CloudSyncReceipt(date: expectedDate, row: result.row)
    }
}

struct CloudSyncReceipt: Equatable {
    let date: String
    let row: Int?
}

private struct CloudSyncResponse: Decodable {
    let ok: Bool
    let error: String?
    let date: String?
    let row: Int?
}

enum CloudSyncError: LocalizedError {
    case notConfigured
    case server
    case rejected(String)
    case invalidReceipt

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Cloud backup is not configured yet."
        case .server: "The Google Sheet could not be updated."
        case .rejected(let message):
            message.lowercased().contains("unauthorized")
                ? "Sync token mismatch · open cloud settings"
                : "Sheet sync failed: \(message)"
        case .invalidReceipt: "Google Sheet did not confirm the submitted date. The entry remains pending."
        }
    }
}
