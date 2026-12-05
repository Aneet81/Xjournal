#if targetEnvironment(simulator)
import AVFoundation
import WebRTC
import XCTest
@testable import MirrorJournal

/// Opt-in hardware check: actual app transport, local SDP answer, no provider or journal access.
/// Run on the isolated pilot Simulator; the unit-test scheme supplies an isolated store.
@MainActor final class SimulatorWebRTCAudioTests: XCTestCase {
    func testLocalAudioStartupAndRepeatedClose() async throws {
        guard ProcessInfo.processInfo.environment["JOURNAL_FREE_AUDIO_CHECK"] == "1" else {
            throw XCTSkip("Opt-in real Simulator microphone check")
        }
        XCTAssertEqual(AVAudioApplication.shared.recordPermission, .granted)
        for _ in 0..<3 {
            let delegate = LocalAudioPeerDelegate()
            let transport = LiveWebRTCConnection()
            var localAnswer: (factory: RTCPeerConnectionFactory, peer: RTCPeerConnection)?
            defer { transport.close(); localAnswer?.peer.close() }
            try await transport.start { offer in
                // Create the answer only after the real app transport has made its offer.
                // This avoids warming the shared audio device before app startup.
                let factory = RTCPeerConnectionFactory()
                let configuration = RTCConfiguration()
                configuration.sdpSemantics = .unifiedPlan
                configuration.iceServers = [] // Local peers only; never a hosted ICE service.
                let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
                let receiver = try XCTUnwrap(factory.peerConnection(with: configuration, constraints: constraints, delegate: delegate))
                localAnswer = (factory, receiver)
                // A disabled return track sends silence, avoiding acoustic feedback.
                let replyTrack = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "local-reply")
                replyTrack.isEnabled = false
                XCTAssertNotNil(receiver.add(replyTrack, streamIds: ["local-test"]))
                // Include a realistic setup wait without issuing a paid setup request.
                try await Task.sleep(for: .seconds(6))
                try await receiver.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: offer))
                let answer = try await receiver.answer(for: constraints)
                try await receiver.setLocalDescription(answer)
                for _ in 0..<100 where receiver.iceGatheringState != .complete {
                    try await Task.sleep(for: .milliseconds(100))
                }
                XCTAssertEqual(receiver.iceGatheringState, .complete)
                return try XCTUnwrap(receiver.localDescription).sdp
            }
            let receiver = try XCTUnwrap(localAnswer?.peer)
            var receivedPackets = 0
            for _ in 0..<100 {
                let report = await receiver.statistics()
                receivedPackets = report.statistics.values.filter { $0.type == "inbound-rtp" }
                    .reduce(0) { $0 + (($1.values["packetsReceived"] as? NSNumber)?.intValue ?? 0) }
                if receivedPackets > 20 { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertGreaterThan(receivedPackets, 20, "Real microphone RTP must reach the local peer")
            XCTAssertTrue(RTCAudioSession.sharedInstance().isActive)
            try await Task.sleep(for: .seconds(10))
            let outgoing = await receiver.statistics().statistics.values
                .filter { $0.type == "outbound-rtp" }
                .reduce(0) { $0 + (($1.values["packetsSent"] as? NSNumber)?.intValue ?? 0) }
            XCTAssertGreaterThan(outgoing, 20, "The local peer must also send audio toward app playout")
            transport.close()
            transport.close()
            receiver.close()
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertFalse(RTCAudioSession.sharedInstance().isActive, "Closing both peers must release the audio session")
        }
    }
}

private final class LocalAudioPeerDelegate: NSObject, RTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}
#endif
