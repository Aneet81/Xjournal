import Foundation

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
    let rating: Int?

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
        submissionID = "\(entry.dayKey)-\(Int(entry.updatedAt.timeIntervalSince1970 * 1_000))"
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
        rating = entry.rating
    }
}

enum CloudSyncService {
    static func sync(_ entry: DailyEntry) async throws {
        guard let configuration = try KeychainStore.readCloudSync(),
              let url = URL(string: configuration.url)
        else { throw CloudSyncError.notConfigured }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 20
        request.httpBody = try JSONEncoder().encode(JournalSyncPayload(entry: entry, token: configuration.token))

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else { throw CloudSyncError.server }

        let result = try JSONDecoder().decode(CloudSyncResponse.self, from: data)
        guard result.ok else { throw CloudSyncError.server }
    }
}

private struct CloudSyncResponse: Decodable { let ok: Bool }

enum CloudSyncError: LocalizedError {
    case notConfigured
    case server

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Cloud backup is not configured yet."
        case .server: "The Google Sheet could not be updated."
        }
    }
}
