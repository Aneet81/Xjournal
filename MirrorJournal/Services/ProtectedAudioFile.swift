import AVFoundation
import Foundation

/// New recordings only. Preserve any existing path; set protection before installing the input tap.
enum ProtectedAudioFile {
    static func create(at url: URL, settings: [String: Any],
                       setAttributes: ([FileAttributeKey: Any], String) throws -> Void = { try FileManager.default.setAttributes($0, ofItemAtPath: $1) }) throws -> AVAudioFile {
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        guard try manager.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory,
              !manager.fileExists(atPath: url.path),
              (try? manager.destinationOfSymbolicLink(atPath: url.path)) == nil else {
            throw JournalRecordingError.message("The recording path is already occupied or unsafe. Existing files are kept; start a new talk.")
        }
        let file = try AVAudioFile(forWriting: url, settings: settings)
        // This class permits capture/recovery after the first unlock, including later screen locks.
        try setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                                   .posixPermissions: 0o600], url.path)
        return file
    }
}
