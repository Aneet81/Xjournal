import AVFoundation
import Foundation
import WebRTC

@MainActor
protocol LiveWebRTCTransport: AnyObject {
    var events: AsyncThrowingStream<Data, Error> { get }
    func start(exchange: (String) async throws -> String) async throws
    func send(_ data: Data) throws
    func muteMicrophone()
    func close()
}

@MainActor
final class LiveWebRTCConnection: NSObject, LiveWebRTCTransport {
    let events: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory()
    }()
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var microphone: RTCAudioTrack?
    private var closed = false

    override init() {
        (events, continuation) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingOldest(512))
        super.init()
    }

    func start(exchange: (String) async throws -> String) async throws {
        guard !closed else { throw CancellationError() }
        let audio = RTCAudioSession.sharedInstance()
        configureAudio(audio)

        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let peer = Self.factory.peerConnection(with: configuration, constraints: constraints, delegate: self)
        else { throw URLError(.cannotConnectToHost) }
        self.peer = peer
        let track = Self.factory.audioTrack(with: Self.factory.audioSource(with: constraints), trackId: "journal-mic")
        microphone = track
        guard peer.add(track, streamIds: ["journal"]) != nil,
              let channel = peer.dataChannel(forLabel: "oai-events", configuration: RTCDataChannelConfiguration())
        else { throw URLError(.cannotConnectToHost) }
        self.channel = channel
        channel.delegate = self
        let offer = try await peer.offer(for: constraints)
        guard !closed else { throw CancellationError() }
        try await peer.setLocalDescription(offer)
        for _ in 0..<100 {
            guard !closed else { throw CancellationError() }
            if peer.iceGatheringState == .complete { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard peer.iceGatheringState == .complete, let local = peer.localDescription else { throw URLError(.timedOut) }
        let answer = try await exchange(local.sdp)
        guard !closed else { throw CancellationError() }
        try await peer.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer))
    }

    private func configureAudio(_ audio: RTCAudioSession) {
        audio.lockForConfiguration()
        defer { audio.unlockForConfiguration() }
        // WebRTC owns activation and microphone I/O. Match the Talk speaker route.
        try? audio.setCategory(.playAndRecord, with: [.defaultToSpeaker, .allowBluetoothHFP])
        try? audio.setMode(.voiceChat)
    }

    func send(_ data: Data) throws {
        guard let channel, channel.readyState == .open,
              channel.sendData(RTCDataBuffer(data: data, isBinary: false))
        else { throw URLError(.networkConnectionLost) }
    }

    func muteMicrophone() { microphone?.isEnabled = false }

    func close() {
        guard !closed else { return }
        closed = true
        muteMicrophone()
        channel?.delegate = nil
        peer?.delegate = nil
        channel?.close()
        peer?.close()
        microphone = nil
        channel = nil
        peer = nil
        continuation.finish()
    }
}

extension LiveWebRTCConnection: RTCDataChannelDelegate {
    nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        if dataChannel.readyState == .closed { continuation.finish(throwing: URLError(.networkConnectionLost)) }
    }

    nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        if case .dropped = continuation.yield(buffer.data) {
            continuation.finish(throwing: URLError(.dataLengthExceedsMaximum))
        }
    }
}

extension LiveWebRTCConnection: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        if newState == .failed || newState == .closed {
            continuation.finish(throwing: URLError(.networkConnectionLost))
        }
    }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}

/// The configured endpoint receives the signed-in Supabase token. The provider key
/// is never part of the request or the answer seen by the iPhone.
@MainActor
struct LiveWebRTCSetup {
    let makeTransport: () -> any LiveWebRTCTransport
    let exchange: (String, [String: Any], () throws -> Void) async throws -> String

    static func hostedEndpoints(setup: String?, organization: String?, project: String?) -> (setup: URL, project: URL)? {
        guard let project, let origin = URL(string: project), origin.scheme == "https",
              let host = origin.host, host.hasSuffix(".supabase.co"),
              origin.port == nil, origin.user == nil, origin.password == nil,
              origin.query == nil, origin.fragment == nil, ["", "/"].contains(origin.path),
              let setup, URL(string: setup) == origin.appending(path: "functions/v1/gpt-live-webrtc"),
              let organization, URL(string: organization) == origin.appending(path: "functions/v1/organize-talk")
        else { return nil }
        return (origin.appending(path: "functions/v1/gpt-live-webrtc"), origin)
    }

    static func configured(url: URL, publishableKey: String? = nil, testID: String? = nil, authorize: @escaping () async throws -> String) -> Self? {
        guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              url.path == "/functions/v1/gpt-live-webrtc" else { return nil }
        return Self(makeTransport: { LiveWebRTCConnection() }) { sdp, prompt, validate in
            let token = try await authorize()
            try validate()
            var request = URLRequest(url: url, timeoutInterval: 25)
            request.httpMethod = "POST"
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            request.setValue(publishableKey, forHTTPHeaderField: "apikey")
            request.setValue(testID, forHTTPHeaderField: "X-Xjournal-Talk-Test")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var payload: [String: Any] = [
                "sdp": sdp, "instructions": prompt["instructions"] ?? "", "input": prompt["input"] ?? [],
            ]
            if let talkID = prompt["talkID"] { payload["talkID"] = talkID }
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(for: request)
            try validate()
            struct Answer: Decodable {
                struct Transport: Decodable { let type: String; let sdp: String }
                let transport: Transport
            }
            guard (response as? HTTPURLResponse)?.statusCode == 201, data.count <= 65_536,
                  let answer = try? JSONDecoder().decode(Answer.self, from: data),
                  answer.transport.type == "webrtc", !answer.transport.sdp.isEmpty
            else { throw VoiceInputError.message("WebRTC setup was rejected. Check the setup service and signed-in account.") }
            return answer.transport.sdp
        }
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
