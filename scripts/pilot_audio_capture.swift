// Local-only retest evidence. No network, video output, speech synthesis or app integration.
import Foundation
import AVFoundation
import ScreenCaptureKit
import CoreGraphics
import CoreMedia
import Darwin

enum CaptureFailure: Error { case invalidArguments, path, permission, target, sample, writer, limit }

final class AudioFile {
    let url: URL
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private(set) var samples = 0
    private(set) var firstPTS: Double?
    private(set) var lastPTS: Double?
    init(_ url: URL) { self.url = url }
    func append(_ sample: CMSampleBuffer) throws {
        guard sample.isValid, CMSampleBufferDataIsReady(sample),
              let description = sample.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description) else { throw CaptureFailure.sample }
        let pts = sample.presentationTimeStamp
        if writer == nil {
            let w = try AVAssetWriter(outputURL: url, fileType: .m4a)
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: asbd.pointee.mSampleRate,
                AVNumberOfChannelsKey: Int(asbd.pointee.mChannelsPerFrame), AVEncoderBitRateKey: 96000])
            i.expectsMediaDataInRealTime = true
            guard w.canAdd(i) else { throw CaptureFailure.writer }
            w.add(i); guard w.startWriting() else { throw CaptureFailure.writer }
            w.startSession(atSourceTime: pts); writer = w; input = i; firstPTS = pts.seconds
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        guard let writer, let input, writer.status == .writing,
              input.isReadyForMoreMediaData, input.append(sample) else { throw CaptureFailure.writer }
        samples += sample.numSamples; lastPTS = pts.seconds
    }
    func finish() async throws {
        guard let writer, let input else { throw CaptureFailure.sample }
        input.markAsFinished()
        await withCheckedContinuation { continuation in writer.finishWriting { continuation.resume() } }
        guard writer.status == .completed else { throw CaptureFailure.writer }
    }
    var receipt: [String: Any] { ["samples":samples,"firstPTS":firstPTS ?? -1,"lastPTS":lastPTS ?? -1] }
}

final class Capture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "private-pilot-audio")
    let microphone: AudioFile
    let output: AudioFile
    private let lock = NSLock()
    private var stopping = false
    private var failure = false
    var failed: Bool { lock.lock(); defer { lock.unlock() }; return failure }
    func fail() { lock.lock(); failure = true; stopping = true; lock.unlock() }
    init(directory: URL) {
        microphone = AudioFile(directory.appendingPathComponent("microphone.m4a"))
        output = AudioFile(directory.appendingPathComponent("simulator-output.m4a"))
    }
    func stop() { lock.lock(); stopping = true; lock.unlock() }
    var stopped: Bool { lock.lock(); defer { lock.unlock() }; return stopping }
    func stream(_ stream: SCStream, didStopWithError error: Error) { fail() }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !stopped else { return }
        do {
            if type == .audio { try output.append(sample) }
            else if type == .microphone { try microphone.append(sample) }
        } catch { fail() }
    }
}

@main struct PilotAudioCapture {
    static func isPrivateTemp(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        // Foundation may use either spelling depending on whether the target exists.
        return resolved.hasPrefix("/private/tmp/") || resolved.hasPrefix("/tmp/")
    }
    static func privateDirectory(_ path: String) throws -> URL {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard isPrivateTemp(url), !FileManager.default.fileExists(atPath: url.path) else { throw CaptureFailure.path }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions:0o700])
        guard (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == false else { throw CaptureFailure.invalidArguments }
        return url
    }
    static func writeReceipt(_ value: [String:Any], directory: URL) throws {
        let url = directory.appendingPathComponent("capture.json")
        try JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys]).write(to:url,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }
    static func sample(at frame: Int64) throws -> CMSampleBuffer {
        let rate = 48000.0, count = 480
        let format = AVAudioFormat(standardFormatWithSampleRate:rate,channels:1)!
        let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        for i in 0..<count { buffer.floatChannelData![0][i] = Float(sin(Double(frame + Int64(i))*2*Double.pi*440/rate)*0.2) }
        var description: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator:kCFAllocatorDefault,asbd:format.streamDescription,layoutSize:0,layout:nil,magicCookieSize:0,magicCookie:nil,extensions:nil,formatDescriptionOut:&description) == noErr else { throw CaptureFailure.sample }
        var timing = CMSampleTimingInfo(duration:CMTime(value:1,timescale:48000),presentationTimeStamp:CMTime(value:frame,timescale:48000),decodeTimeStamp:.invalid)
        var result: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator:kCFAllocatorDefault,dataBuffer:nil,dataReady:false,makeDataReadyCallback:nil,refcon:nil,formatDescription:description,sampleCount:count,sampleTimingEntryCount:1,sampleTimingArray:&timing,sampleSizeEntryCount:0,sampleSizeArray:nil,sampleBufferOut:&result) == noErr,
              let result, CMSampleBufferSetDataBufferFromAudioBufferList(result,blockBufferAllocator:kCFAllocatorDefault,blockBufferMemoryAllocator:kCFAllocatorDefault,flags:0,bufferList:buffer.audioBufferList) == noErr,
              CMSampleBufferSetDataReady(result) == noErr else { throw CaptureFailure.sample }
        return result
    }
    static func selfTest(_ path: String) async throws {
        let directory = try privateDirectory(path), file = AudioFile(directory.appendingPathComponent("synthetic.m4a"))
        for n in 0..<30 {
            try file.append(sample(at:Int64(n*480)))
            try await Task.sleep(for:.milliseconds(10))
        }
        try await file.finish()
        let decoded = try AVAudioFile(forReading:file.url), buffer = AVAudioPCMBuffer(pcmFormat:decoded.processingFormat,frameCapacity:AVAudioFrameCount(decoded.length))!
        try decoded.read(into:buffer)
        let peak = (0..<Int(buffer.frameLength)).map { abs(buffer.floatChannelData![0][$0]) }.max() ?? 0
        guard buffer.frameLength >= 14000, peak > 0.1 else { throw CaptureFailure.sample }
        try writeReceipt(["mode":"synthetic_self_test","frames":Int(buffer.frameLength),"nonSilent":true,"hardwareCaptureTested":false],directory:directory)
        print("Synthetic audio encoding/readback passed; no microphone, system audio or network captured.")
    }
    static func inspect(_ path: String) throws {
        let directory = URL(fileURLWithPath:path).standardizedFileURL
        guard isPrivateTemp(directory) else { throw CaptureFailure.invalidArguments }
        for name in ["microphone.m4a","simulator-output.m4a"] {
            let file = try AVAudioFile(forReading:directory.appendingPathComponent(name))
            let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:4096)!
            var peak:Float = 0, square:Double = 0, count:Int64 = 0
            while file.framePosition < file.length {
                try file.read(into:buffer)
                guard buffer.frameLength > 0 else { throw CaptureFailure.sample }
                guard let data=buffer.floatChannelData else { throw CaptureFailure.sample }
                for index in 0..<Int(buffer.frameLength) { let value=data[0][index];peak=max(peak,abs(value));square += Double(value*value) }
                count += Int64(buffer.frameLength)
            }
            guard count>0 else { throw CaptureFailure.sample }
            // Level/duration only: no speech recognition, contents or transcript output.
            print("track=\(name) duration=\(Double(count)/file.processingFormat.sampleRate) peak=\(peak) rms=\(sqrt(square/Double(count)))")
        }
    }
    static func run() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--check"] {
            let permitted = CGPreflightScreenCaptureAccess(), microphone = AVCaptureDevice.authorizationStatus(for:.audio) == .authorized
            print("screenAudioPermission=\(permitted) microphonePermission=\(microphone)")
            if permitted {
                let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:false)
                for app in content.applications where ["com.apple.iphonesimulator","com.apple.dt.Devices","com.aneet.mirrorjournal"].contains(app.bundleIdentifier) {
                    print("candidatePID=\(app.processID) bundle=\(app.bundleIdentifier)")
                }
            }
            return
        }
        if args.count == 2, args[0] == "--self-test" { try await selfTest(args[1]); return }
        if args.count == 2, args[0] == "--inspect" { try inspect(args[1]); return }
        guard args.count == 6, args[0] == "--record", args[2] == "--seconds", args[4] == "--pid",
              let seconds = Int(args[3]), (1...210).contains(seconds), let pid = Int32(args[5]) else { throw CaptureFailure.invalidArguments }
        guard CGPreflightScreenCaptureAccess(), AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else { throw CaptureFailure.permission }
        let content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:false)
        guard let display = content.displays.first,
              let app = content.applications.first(where:{$0.processID == pid && ["com.apple.iphonesimulator","com.apple.dt.Devices","com.aneet.mirrorjournal"].contains($0.bundleIdentifier)}) else { throw CaptureFailure.target }
        let directory = try privateDirectory(args[1]), capture = Capture(directory:directory)
        let config = SCStreamConfiguration()
        config.capturesAudio = true; config.captureMicrophone = true; config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000; config.channelCount = 2; config.width = 2; config.height = 2
        config.minimumFrameInterval = CMTime(value:1,timescale:1)
        let filter = SCContentFilter(display:display,including:[app],exceptingWindows:[])
        let stream = SCStream(filter:filter,configuration:config,delegate:capture)
        try stream.addStreamOutput(capture,type:.audio,sampleHandlerQueue:capture.queue)
        try stream.addStreamOutput(capture,type:.microphone,sampleHandlerQueue:capture.queue)
        signal(SIGINT,SIG_IGN); signal(SIGTERM,SIG_IGN)
        let signals = [SIGINT,SIGTERM].map { code -> DispatchSourceSignal in
            let source = DispatchSource.makeSignalSource(signal:code,queue:.global()); source.setEventHandler { capture.stop() }; source.resume(); return source
        }
        let hostClockAtStart = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        let started = Date(), deadline = ContinuousClock.now.advanced(by:.seconds(seconds))
        // A blocked platform stop/start must not keep recording beyond the bounded cleanup grace.
        let watchdog = DispatchSource.makeTimerSource(queue:.global())
        watchdog.schedule(deadline:.now()+Double(seconds)+5)
        watchdog.setEventHandler { _exit(2) }; watchdog.resume()
        defer { watchdog.cancel() }
        try await stream.startCapture()
        print("Private audio capture started; two local tracks, no video; hard limit \(seconds)s. SIGINT stops early.")
        while !capture.stopped && ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(100)) }
        capture.stop(); try await stream.stopCapture()
        await withCheckedContinuation { continuation in capture.queue.async { continuation.resume() } }
        for source in signals { source.cancel() }
        try await capture.microphone.finish(); try await capture.output.finish()
        try writeReceipt(["startedAt":ISO8601DateFormatter().string(from:started),"endedAt":ISO8601DateFormatter().string(from:Date()),"maxSeconds":seconds,"cleanupGraceSeconds":5,"hostClockAtStart":hostClockAtStart,"targetBundle":app.bundleIdentifier,"targetPID":pid,"microphone":capture.microphone.receipt,"output":capture.output.receipt,"failed":capture.failed,"videoRecorded":false],directory:directory)
        guard !capture.failed else { throw CaptureFailure.writer }
        print("Private audio capture stopped; local evidence retained. Audibility and correct routing require a separate readiness check.")
    }
    static func main() async {
        do { try await run() }
        catch { let category = (error as? CaptureFailure).map { String(describing:$0) } ?? "platform"; fputs("Capture unavailable or incomplete ("+category+"). No provider call should start.\n",stderr); exit(1) }
    }
}
