import AVFoundation
import Foundation
import XCTest
@testable import MirrorJournal

final class PrivacyBackupTests: XCTestCase {
    private func folder() -> URL { FileManager.default.temporaryDirectory.appending(path:"privacy-" + UUID().uuidString) }
    func testNewAudioHasExplicitProtectionAndCannotOverwriteExistingAudio() throws {
        let directory=folder(), url=directory.appending(path:"synthetic.caf")
        let format=try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:24000,channels:1))
        var requested: FileProtectionType?
        var file: AVAudioFile?=try ProtectedAudioFile.create(at:url,settings:format.settings) { attributes, path in
            requested=attributes[.protectionKey] as? FileProtectionType
            try FileManager.default.setAttributes(attributes,ofItemAtPath:path)
        }
        let buffer=try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:24)); buffer.frameLength=24
        try file?.write(from:buffer); file=nil
        let saved=try Data(contentsOf:url), attributes=try FileManager.default.attributesOfItem(atPath:url.path)
        XCTAssertEqual(requested,.completeUntilFirstUserAuthentication)
        #if !targetEnvironment(simulator)
        XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType,.completeUntilFirstUserAuthentication)
        #endif
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue,0o600)
        XCTAssertThrowsError(try ProtectedAudioFile.create(at:url,settings:format.settings))
        XCTAssertEqual(try Data(contentsOf:url),saved)
    }
    func testNewAudioRefusesSymlinkPathsAndKeepsTarget() throws {
        let directory=folder(); try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let target=directory.appending(path:"original.caf"), link=directory.appending(path:"link.caf")
        let saved=Data("synthetic original".utf8); try saved.write(to:target)
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:target)
        let format=try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:24000,channels:1))
        XCTAssertThrowsError(try ProtectedAudioFile.create(at:link,settings:format.settings))
        XCTAssertEqual(try Data(contentsOf:target),saved)
        let alias=folder(); try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:directory)
        XCTAssertThrowsError(try ProtectedAudioFile.create(at:alias.appending(path:"new.caf"),settings:format.settings))
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.appending(path:"new.caf").path))
    }
    func testAudioProtectionFailureCannotReturnAnUnprotectedCaptureWriter() throws {
        let url=folder().appending(path:"synthetic.caf")
        let format=try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:24000,channels:1))
        XCTAssertThrowsError(try ProtectedAudioFile.create(at:url,settings:format.settings) { _,_ in throw NSError(domain:"SyntheticProtectionFailure",code:1) })
        XCTAssertTrue(FileManager.default.fileExists(atPath:url.path),"Keep the new empty file rather than deleting any data")
    }

}
