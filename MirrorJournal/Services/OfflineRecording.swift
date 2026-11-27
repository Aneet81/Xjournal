import AVFoundation
import Foundation
import Network
import Observation
import Speech
import SwiftData

@Model
final class OfflineRecording {
    @Attribute(.unique) var id: UUID
    var dayKey: String
    var startedAt: Date
    var owner: String
    var failures = 0
    var nextAttempt = Date.distantPast
    var applied = false

    init(owner: String, date: Date = .now) {
        id = UUID()
        self.owner = owner
        startedAt = date
        dayKey = DateKeys.dayKey(for: date)
    }
    var filename: String { id.uuidString + ".caf" }
}

@MainActor @Observable
final class OfflineRecordingQueue {
    private(set) var active = false
    private(set) var connectionAvailable: Bool?
    var online: Bool { connectionAvailable == true }
    private(set) var message: String?
    private(set) var held = false
    private var startToken: UUID?
    private var recordingOwner: String?
    private var audio: LiveVoiceAudio?
    private var closing = false
    private var processing = false
    private var monitor: NWPathMonitor?
    static var directory: URL { URL.applicationSupportDirectory.appending(path: "OfflineRecordings", directoryHint: .isDirectory) }

    #if DEBUG && targetEnvironment(simulator)
    func useConnectedFixture() { connectionAvailable = true }
    #endif

    func monitorNetwork() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.connectionAvailable = online }
        }
        monitor.start(queue: DispatchQueue(label: "journal.offline.connectivity"))
    }

    func start(context: ModelContext, scope: () -> String?,
               permission: () async -> Bool = { await AVAudioApplication.requestRecordPermission() },
               makeAudio: (URL) -> LiveVoiceAudio = { LiveVoiceAudio(audioURL: $0) }) async {
        guard !active, let owner = scope() else { return }
        let token = UUID()
        startToken = token
        recordingOwner = owner
        active = true
        message = "Opening microphone…"
        let allowed = await permission()
        guard startToken == token else { return }
        guard scope() == owner else { await stop(); return }
        guard allowed else {
            active = false
            message = "Allow microphone access in Settings to record."
            return
        }
        let job = OfflineRecording(owner: owner)
        let writer = ModelContext(context.container)
        writer.insert(job)
        do { try writer.save() } catch {
            active = false
            message = "Could not save the recording information. Check available storage."
            return
        }
        let audio = makeAudio(Self.directory.appending(path: job.filename))
        self.audio = audio
        do {
            for try await data in audio.startCapture() {
                guard !data.isEmpty else { continue }
                guard self.audio === audio else { break }
                if message != "Recording on this phone" { message = "Recording on this phone" }
            }
            if self.audio === audio { await stop(interrupted: true) }
        } catch {
            guard self.audio === audio else { return }
            await stop(interrupted: true, failure: error)
        }
    }

    func scopeChanged(_ scope: String?) async {
        if active, recordingOwner != scope { await stop(interrupted: true) }
        held = false
        message = nil
    }

    func stop(interrupted: Bool = false, failure: Error? = nil) async {
        startToken = nil
        guard let audio else {
            if closing { return }
            active = false
            message = nil
            return
        }
        closing = true
        self.audio = nil
        await withCheckedContinuation { continuation in
            audio.stop { _ in continuation.resume() }
        }
        closing = false
        active = false
        let hasAudio = audio.capturedFrames > 0
        if let failure {
            message = Self.captureFailureMessage(failure, hasAudio: hasAudio)
            return
        }
        guard hasAudio else {
            message = "No microphone audio was saved. Check microphone access and try again."
            return
        }
        message = interrupted ? "Recording interrupted. Saved audio will be checked." : "Recording saved on this phone. Waiting to add it to your journal."
    }

    static func captureFailureMessage(_ error: Error, hasAudio: Bool) -> String {
        let failure = error as NSError
        let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError
        let diskFull = [failure, cause].compactMap { $0 }.contains {
            ($0.domain == NSCocoaErrorDomain && $0.code == CocoaError.fileWriteOutOfSpace.rawValue) ||
            ($0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOSPC))
        }
        if diskFull {
            return hasAudio
                ? "Storage is full. The audio saved so far will be checked."
                : "Storage is full. Free some space before recording again."
        }
        return hasAudio
            ? "Recording interrupted. Saved audio will be checked."
            : "Recording stopped before any audio was saved. Try recording again."
    }

    static func append(_ text: String, job: OfflineRecording, context: ModelContext) throws {
        guard !job.applied else { return }
        try context.save() // Preserve pending manual edits before the atomic addition.
        let key = job.dayKey
        guard let date = DateKeys.date(forDayKey: key), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw JournalRecordingError.message("The recording needs review.")
        }
        let existing = try context.fetch(FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == key })).first
        let entry = existing ?? DailyEntry(date: date)
        if existing == nil { context.insert(entry) }
        guard ManualJournalEdit.recordEdit("journal", entry: entry) else { throw TypedJournalOrganization.Failure.invalidState }
        entry.journal += (entry.journal.isEmpty ? "" : "\n") + text
        entry.updatedAt = .now
        entry.needsCloudSync = true
        job.applied = true
        do { try context.save() } catch { context.rollback(); throw error }
    }

    func process(container: ModelContainer, owner: () -> String?, retry: Bool = false,
                 authorized: () -> Bool = { true },
                 connected: (() -> Bool)? = nil,
                 transcribe: (URL) async throws -> String = OfflineRecordingQueue.transcribe) async {
        guard !active, !processing, let scope = owner() else { return }
        processing = true
        defer { processing = false }
        let context = container.mainContext
        let reachable = connected ?? { self.online }
        do {
            let jobs = try context.fetch(FetchDescriptor<OfflineRecording>(
                predicate: #Predicate { !$0.applied && $0.owner == scope },
                sortBy: [SortDescriptor(\.startedAt)]))
            held = jobs.contains { $0.failures >= 3 }
            if !jobs.isEmpty && !reachable() {
                message = "Recording on this phone · waiting for a connection"
            }
            guard authorized() else {
                if !jobs.isEmpty { message = "Recording saved on this phone · waiting for your account" }
                return
            }
            for job in jobs {
                guard authorized(), reachable(), !active, !Task.isCancelled, owner() == scope else { return }
                guard retry || (job.failures < 3 && job.nextAttempt <= .now) else { continue }
                let text: String
                do {
                    text = try await transcribe(Self.directory.appending(path: job.filename))
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw JournalRecordingError.message("No speech recognized.")
                    }
                } catch {
                    guard authorized(), reachable(), !active, !Task.isCancelled, owner() == scope else { return }
                    job.failures += 1
                    job.nextAttempt = Date.now.addingTimeInterval(job.failures == 1 ? 30 : 120)
                    try context.save()
                    held = held || job.failures >= 3
                    message = held ? "Transcription paused. Your recording is kept." : "Transcription will retry."
                    continue
                }
                guard authorized(), owner() == scope, !active, !Task.isCancelled else { return }
                // Fetch the latest editable entry only after transcription has returned.
                try Self.append(text, job: job, context: context)
                message = "Recording added to " + job.dayKey
            }
            held = jobs.contains { !$0.applied && $0.failures >= 3 }
        } catch {
            message = "Could not save the offline entry. Your recording is kept."
        }
    }

    nonisolated static func transcribe(_ url: URL) async throws -> String {
        if #available(iOS 26, *) {
            return try await SavedAudioTranscriber.recover(names: [url.lastPathComponent], directory: url.deletingLastPathComponent())
        }
        return try await recognizeFile(url)
    }

    private static func recognizeFile(_ url: URL) async throws -> String {
        let permission = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard permission == .authorized, let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.supportsOnDeviceRecognition else {
            throw JournalRecordingError.message("On-device transcription is unavailable.")
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let pipe = AsyncThrowingStream<String, Error>.makeStream()
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let error { pipe.continuation.finish(throwing: error) }
            else if let result, result.isFinal {
                pipe.continuation.yield(result.bestTranscription.formattedString)
                pipe.continuation.finish()
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(900))
            pipe.continuation.finish(throwing: JournalRecordingError.message("Transcription timed out."))
        }
        defer { task.cancel(); timeout.cancel() }
        for try await text in pipe.stream { return text }
        throw CancellationError()
    }
}
