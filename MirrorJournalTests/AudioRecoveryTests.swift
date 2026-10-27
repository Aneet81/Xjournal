import AVFoundation
import XCTest
@testable import MirrorJournal

final class AudioRecoveryTests: XCTestCase {
    func testRecoveryRequiresCompleteValidSourceList() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertThrowsError(try AudioRecoveryFiles.urls(names: [], directory: directory))
        XCTAssertThrowsError(try AudioRecoveryFiles.urls(names: ["../outside.caf"], directory: directory))
        XCTAssertThrowsError(try AudioRecoveryFiles.urls(names: ["missing.caf"], directory: directory))
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        _ = try AVAudioFile(forWriting: directory.appending(path: "existing.caf"), settings: format.settings)
        XCTAssertEqual(try AudioRecoveryFiles.urls(names: ["existing.caf"], directory: directory).count, 1)
        XCTAssertThrowsError(try AudioRecoveryFiles.urls(names: ["existing.caf", "missing.caf"], directory: directory))
    }

    @available(iOS 26.0, *)
    func testFileRecoveryConversionReadsEveryBufferWithoutChangingOriginal() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "recovery-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
            buffer.frameLength = 44_100
            for index in 0..<44_100 { buffer.floatChannelData![0][index] = Float(sin(Double(index) * 0.06)) * 0.2 }
            try file.write(from: buffer)
        }
        let original = try Data(contentsOf: url)
        let output = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let reader = try SavedAudioReader(file: AVAudioFile(forReading: url), output: output)
        var frames = 0
        var buffers = 0
        while let input = try reader.next() {
            frames += Int(input.buffer.frameLength)
            XCTAssertEqual(input.buffer.format.sampleRate, 16_000)
            buffers += 1
            XCTAssertLessThan(buffers, 30, "EOF must terminate")
        }
        XCTAssertGreaterThan(buffers, 1)
        XCTAssertEqual(Double(frames), 16_000, accuracy: 32)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertNil(try reader.next())
    }
}
