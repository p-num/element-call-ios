//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

// `@testable` for `MatrixRTCCall`'s internal initialiser and the controller's seams.
import Combine
@testable import ElementCallHost
@testable import ElementCallKit
import Foundation
import MatrixRtc
import Testing

/// What a join asks the core for, and the controller following the call's status from there:
/// connected at the core's moment rather than when our own media is up, and ended by the core
/// without leaving a second time.
@Suite("Call status")
@MainActor
struct CallStatusTests {
    private let starting = ElementCallData(intent: .video, isStartingCall: true, skipsLobby: true)
    
    @Test
    func onlyStartingADirectCallRings() {
        func kind(starting: Bool, _ intent: MatrixRTCCallIntent, direct: Bool) -> MatrixRTCCallKind {
            ElementCallController.kind(isStartingCall: starting, lobbyLabel: nil, intent: intent, isDirect: direct)
        }
        #expect(kind(starting: true, .video, direct: true) == .direct(ring: .video))
        #expect(kind(starting: true, .audio, direct: true) == .direct(ring: .audio))
        #expect(kind(starting: false, .video, direct: true) == .direct(ring: nil))
        #expect(kind(starting: true, .video, direct: false) == .group(notify: .video))
        #expect(kind(starting: false, .video, direct: false) == .group(notify: nil))
    }
    
    /// From a lobby, the label the user tapped decides, never the host's `isStartingCall`, which was
    /// fixed before the lobby showed who is in the call (045 R21, R57, C9).
    @Test
    func aLobbyNotifiesFromTheLabelTapped() {
        func kind(starting: Bool, _ label: ElementCallLobbyJoinLabel) -> MatrixRTCCallKind {
            ElementCallController.kind(isStartingCall: starting, lobbyLabel: label, intent: .audio, isDirect: false)
        }
        #expect(kind(starting: false, .start) == .group(notify: .audio))
        #expect(kind(starting: true, .join) == .group(notify: nil))
        #expect(kind(starting: true, .joinAnyway) == .group(notify: nil))
    }
    
    @Test
    func theCoresStatusIsMappedToDatesAndDurations() {
        let ringing = MatrixRTCCallStatus(.calling(callee: callee, ring: .ringing(eventId: "$invite", sentAtMs: 1500, lifetimeMs: 90000), media: .connected(degraded: true)))
        #expect(ringing == .calling(callee: callee,
                                    ring: .ringing(eventID: "$invite", sentAt: Date(timeIntervalSince1970: 1.5), lifetime: .seconds(90)),
                                    media: .connected(isDegraded: true)))
        #expect(ringing.isDegraded)
        
        let connected = MatrixRTCCallStatus(.connected(sinceMs: 2000, degraded: false))
        #expect(connected == .connected(since: Date(timeIntervalSince1970: 2), isDegraded: false))
        #expect(!connected.isDegraded)
        
        #expect(MatrixRTCCallStatus(.ended(reason: .connectionClosed(reason: .neverConnected, message: "gone"))) == .ended(.connectionClosed(reason: .neverConnected, message: "gone")))
    }
    
    /// Our media is up while the callee's phone still rings, and none of that is connected: the
    /// system call connects at pickup without waiting for peer media, while a Direct call's live
    /// timer waits for a remote account's media and never back-dates to early membership.
    @Test
    func aDirectCallConnectsAtThePickupAndEndsWithoutLeavingAgain() async throws {
        let fixture = start(status: .calling(callee: callee, ring: .sending, media: .connecting))
        var clockNow = Date(timeIntervalSince1970: 20)
        fixture.controller.now = { clockNow }
        #expect(fixture.controller.connection == .calling(callee: callee, ring: .sending))
        
        fixture.rtcCall.statusSubscription.push(.calling(callee: callee, ring: .ringing(eventId: "$invite", sentAtMs: 10000, lifetimeMs: 90000), media: .connected(degraded: false)))
        try await waitUntil { fixture.call.status == .calling(callee: callee, ring: .ringing(eventID: "$invite", sentAt: Date(timeIntervalSince1970: 10), lifetime: .seconds(90)), media: .connected(isDegraded: false)) }
        #expect(fixture.controller.connection == .calling(callee: callee, ring: .sending))
        #expect(!fixture.call.audio.isRingbackWanted)
        fixture.controller.confirmRemoteRinging()
        fixture.controller.confirmRemoteRinging()
        #expect(fixture.call.audio.isRingbackWanted)
        try await waitUntil { fixture.controller.connection == .calling(callee: callee, ring: .ringing(eventID: "$invite", sentAt: Date(timeIntervalSince1970: 10), lifetime: .seconds(90))) }
        #expect(fixture.call.ringEventID == "$invite")
        #expect(fixture.controller.connectedAt == nil)
        #expect(!fixture.system.requests.contains(.connected(roomID: roomID)))
        
        let transport = FakeMediaSession()
        let media = MatrixRTCMediaSession(localMemberID: "me", mediaSession: transport, capturesCamera: false)
        await media.start()
        fixture.controller.installMediaSession(media)
        fixture.controller.completeMediaStartup(on: media, roomID: roomID)
        #expect(fixture.controller.connectedAt == nil)
        fixture.rtcCall.statusSubscription.push(.connected(sinceMs: 20000, degraded: false))
        try await waitUntil { fixture.controller.connection == .connected }
        fixture.controller.confirmRemoteRinging()
        #expect(!fixture.call.audio.isRingbackWanted)
        // CallKit connects immediately at pickup, while the Direct timer waits for peer media.
        #expect(fixture.system.requests.count { $0 == .connected(roomID: roomID) } == 1)
        #expect(fixture.controller.connectedAt == nil)
        #expect(fixture.call.ringEventID == nil)
        
        // Peer reaches LiveKit five seconds later (even muted): anchor now, not at early `sinceMs`.
        clockNow = Date(timeIntervalSince1970: 25)
        transport.setParticipants([
            FfiParticipant(memberId: "bob", userId: callee, deviceId: "BOBDEV", isLocal: false,
                           connection: .connected, unableToDecrypt: nil,
                           streams: [.init(kind: .microphone, muted: true)],
                           handRaisedAtMs: nil, handRaisedPosition: nil)
        ])
        transport.send(.streamStarted(memberId: "bob", kind: .microphone))
        transport.send(.streamMuted(memberId: "bob", kind: .microphone))
        try await waitUntil { fixture.controller.connectedAt == Date(timeIntervalSince1970: 25) }
        #expect(fixture.system.requests.count { $0 == .connected(roomID: roomID) } == 1)
        
        // A reconnect keeps the call's duration and does not connect the system call twice.
        clockNow = Date(timeIntervalSince1970: 40)
        fixture.rtcCall.statusSubscription.push(.connected(sinceMs: 20000, degraded: true))
        try await waitUntil { fixture.call.status.isDegraded }
        #expect(fixture.controller.connectedAt == Date(timeIntervalSince1970: 25))
        #expect(fixture.system.requests.count { $0 == .connected(roomID: roomID) } == 1)
        
        fixture.rtcCall.statusSubscription.push(.ended(reason: .othersLeft))
        try await waitUntil { fixture.controller.connection == .ended(.othersLeft) }
        #expect(fixture.rtcCall.leaveCount == 0)
        try await waitUntil { fixture.system.requests.last == .end(roomID: roomID, reason: .remoteEnded) }
        await media.disconnect()
    }
    
    @Test
    func aDeclineEndsTheCallUnconnected() async throws {
        let fixture = start(status: .calling(callee: callee, ring: .sending, media: .connecting))
        
        fixture.rtcCall.statusSubscription.push(.ended(reason: .declined))
        try await waitUntil { fixture.controller.connection == .ended(.declined) }
        #expect(fixture.rtcCall.leaveCount == 0)
        #expect(!fixture.system.requests.contains(.connected(roomID: roomID)))
    }
    
    @Test
    func aGroupCallConnectsWithOurMedia() async throws {
        let fixture = start(status: .connecting)
        #expect(fixture.controller.connection == .connectingMedia)
        
        let media = MatrixRTCMediaSession(localMemberID: "me", mediaSession: FakeMediaSession())
        fixture.controller.installMediaSession(media)
        fixture.controller.completeMediaStartup(on: media, roomID: roomID)
        #expect(fixture.controller.connectedAt == nil)
        fixture.rtcCall.statusSubscription.push(.connected(sinceMs: 5000, degraded: false))
        try await waitUntil { fixture.controller.connection == .connected }
        #expect(fixture.system.requests.contains(.connected(roomID: roomID)))
        await media.disconnect()
    }
    
    /// The screen closes at the decline, and the call's audio, which ending the system call takes
    /// away, only once the decline's sound has played (030 R13, R25).
    @Test
    func aDeclineSoundPlaysOutBeforeTheSystemCallEnds() async throws {
        let clock = MatrixRTCManualClock()
        let fixture = start(status: .calling(callee: callee, ring: .sending, media: .connecting), clock: clock)
        
        fixture.rtcCall.statusSubscription.push(.ended(reason: .declined))
        try await waitUntil { fixture.controller.connection == .ended(.declined) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!fixture.system.requests.contains(.end(roomID: roomID, reason: .remoteEnded)))
        
        clock.advance(by: Self.endSoundLength)
        try await waitUntil { fixture.system.requests.last == .end(roomID: roomID, reason: .remoteEnded) }
    }
    
    @Test
    func hangingUpLeaves() async throws {
        let fixture = start(status: .calling(callee: callee, ring: .sending, media: .connecting))
        
        fixture.controller.hangUp()
        try await waitUntil { fixture.controller.connection == .ended(.left) }
        #expect(fixture.rtcCall.leaveCount == 1)
        // Nothing to play out, so nothing to wait for.
        try await waitUntil { fixture.system.requests.last == .end(roomID: roomID, reason: .local) }
    }
    
    /// Each hang-up used to start a teardown of its own, so the host heard `.ended`, and the system
    /// the call's end, once per tap.
    @Test("Hanging up twice ends the call once")
    func hangingUpTwiceEndsTheCallOnce() async throws {
        let fixture = start(status: .calling(callee: callee, ring: .sending, media: .connecting))
        let recorder = Recorder(fixture.controller)
        
        fixture.controller.hangUp()
        fixture.controller.hangUp()
        try await waitUntil { fixture.system.requests.last == .end(roomID: roomID, reason: .local) }
        try await Task.sleep(for: .milliseconds(50))
        
        #expect(recorder.endedCount == 1)
        #expect(fixture.system.requests.filter(\.isEnd).count == 1)
    }
    
    /// The core's end landing while our hang-up leaves joins it rather than ending the call again.
    @Test("The core ending the call during a hang-up ends it once")
    func theCoreEndingDuringAHangUpEndsItOnce() async throws {
        let fixture = start(status: .calling(callee: callee, ring: .sending, media: .connecting))
        let recorder = Recorder(fixture.controller)
        
        fixture.controller.hangUp()
        fixture.rtcCall.statusSubscription.push(.ended(reason: .othersLeft))
        try await waitUntil { fixture.system.requests.contains(where: \.isEnd) }
        try await Task.sleep(for: .milliseconds(50))
        
        #expect(recorder.endedCount == 1)
        #expect(fixture.system.requests.filter(\.isEnd).count == 1)
    }
    
    /// The system hears only a hang-up as ours; the other side's ends and the call's own failures
    /// are reported as what they were (030 R32).
    @Test
    func theSystemIsToldWhoEndedTheCall() {
        #expect(ElementCallController.systemReason(for: .left) == .local)
        #expect(ElementCallController.systemReason(for: .declined) == .remoteEnded)
        #expect(ElementCallController.systemReason(for: .othersLeft) == .remoteEnded)
        #expect(ElementCallController.systemReason(for: .empty) == .remoteEnded)
        #expect(ElementCallController.systemReason(for: .slotClosed) == .remoteEnded)
        #expect(ElementCallController.systemReason(for: .unanswered) == .unanswered)
        #expect(ElementCallController.systemReason(for: .ringNotSent) == .failed)
        #expect(ElementCallController.systemReason(for: .connectionClosed(reason: .budget, message: "gone")) == .failed)
    }
    
    /// A failure we showed is ended by our own leave, and is still a failure to the system.
    @Test
    func aFailedCallIsReportedFailed() async throws {
        let fixture = start(status: .connecting)
        fixture.controller.setPreviewState(callData: starting, room: ElementCallFakeRoom(), connection: .failed(.other("Media failed")), rtcCall: fixture.call)
        
        fixture.controller.hangUp()
        try await waitUntil { fixture.system.requests.last == .end(roomID: roomID, reason: .failed) }
    }
    
    /// A lost connection is a failure the screen explains before it goes (034 R27): the host hears
    /// `.ended` only once the user closes it, and the core, which has left already, is not asked to
    /// leave again.
    @Test
    func aLostConnectionStaysOnScreenUntilClosed() async throws {
        let fixture = start(status: .connected(sinceMs: 1000, degraded: false))
        let recorder = Recorder(fixture.controller)
        
        fixture.rtcCall.statusSubscription.push(.ended(reason: .connectionClosed(reason: .budget, message: "budget spent")))
        try await waitUntil { fixture.controller.connection == .failed(.connectionLost(.budget)) }
        try await waitUntil { fixture.system.requests.last == .end(roomID: roomID, reason: .failed) }
        #expect(!recorder.sawEnded)
        #expect(fixture.rtcCall.leaveCount == 0)
        
        fixture.controller.hangUp()
        #expect(recorder.sawEnded)
        #expect(fixture.rtcCall.leaveCount == 0)
        #expect(fixture.controller.connection == .failed(.connectionLost(.budget)))
    }
    
    /// The reason is on the call screen, so a minimized call that fails comes back to show it.
    @Test
    func aMinimizedCallThatFailsIsRestored() async throws {
        let fixture = start(status: .connected(sinceMs: 1000, degraded: false))
        let recorder = Recorder(fixture.controller)
        fixture.controller.setMaximized(false)
        
        fixture.rtcCall.statusSubscription.push(.ended(reason: .connectionClosed(reason: .refused, message: "403")))
        try await waitUntil { fixture.controller.isMaximized }
        #expect(fixture.controller.connection == .failed(.connectionLost(.refused)))
        #expect(recorder.sawRestoreRequested)
    }
    
    /// In MSC, a homeserver without `get_token` loses the media connection right after the join.
    /// That may be the format, so the screen says so and offers Room state (043 R18, R18a).
    @Test
    func anMSCCallWithoutTheTokenEndpointSaysTheFormatMayBeTheCause() async throws {
        let fixture = start(status: .connected(sinceMs: 1000, degraded: false), format: .msc)
        
        fixture.rtcCall.statusSubscription.push(.ended(reason: .connectionClosed(reason: .tokenEndpointUnsupported, message: "404")))
        try await waitUntil {
            if case .failed(.mscJoinFailed) = fixture.controller.connection {
                true
            } else {
                false
            }
        }
        // The screen's words and its Use Room state follow from the failure (CallSettingsTests).
        guard case .failed(let failure) = fixture.controller.connection else { return }
        #expect(failure.text == L10n.failureJoinMembershipFormat)
    }
    
    /// A Room state call whose transport names only an SFU `url` asks the same endpoint. There the
    /// format is not the cause, and the loss keeps its own words.
    @Test
    func aRoomStateCallWithoutTheTokenEndpointKeepsItsOwnWords() async throws {
        let fixture = start(status: .connected(sinceMs: 1000, degraded: false), format: .roomState)
        
        fixture.rtcCall.statusSubscription.push(.ended(reason: .connectionClosed(reason: .tokenEndpointUnsupported, message: "404")))
        try await waitUntil { fixture.controller.connection == .failed(.connectionLost(.tokenEndpointUnsupported)) }
    }
    
    /// In MSC, every other loss after the join is the media server's, not the format's (043 R18).
    @Test(arguments: [MatrixRTCConnectionLossReason.budget, .refused, .neverConnected])
    func otherLossesInMSCKeepTheirOwnWords(loss: MatrixRTCConnectionLossReason) {
        #expect(ElementCallController.failure(forLoss: loss, message: "gone", format: .msc) == .connectionLost(loss))
    }
    
    /// Each cause has its own words, so both platforms can say the same thing for it (034 R27).
    @Test
    func everyFailureIsWordedOnItsOwn() {
        let texts = [ElementCallFailure.connectionLost(.budget), .connectionLost(.refused), .connectionLost(.neverConnected), .joinTimedOut, .joinRefused]
            .map(\.text)
        #expect(Set(texts).count == texts.count)
        #expect(ElementCallFailure.other("Media failed").text == "Media failed")
    }
    
    @Test
    func aRingNobodyAnsweredIsReportedUnanswered() async throws {
        let fixture = start(status: .calling(callee: callee, ring: .sending, media: .connecting))
        
        fixture.rtcCall.statusSubscription.push(.ended(reason: .unanswered))
        try await waitUntil { fixture.controller.connection == .ended(.unanswered) }
        // The timeout's sound is a second of silence here, on the real clock.
        try await waitUntil { fixture.system.requests.last == .end(roomID: roomID, reason: .unanswered) }
        #expect(fixture.rtcCall.leaveCount == 0)
    }
    
    @Test
    func confirmationBeforeSendAcknowledgementWaitsForTheRing() async throws {
        let fixture = start(status: .calling(callee: callee, ring: .sending, media: .connecting))
        fixture.controller.confirmRemoteRinging()
        #expect(!fixture.call.audio.isRingbackWanted)
        fixture.rtcCall.statusSubscription.push(.calling(callee: callee, ring: .ringing(eventId: "$invite", sentAtMs: 1000, lifetimeMs: 30000), media: .connecting))
        try await waitUntil { fixture.call.audio.isRingbackWanted }
        var endings: [MatrixRTCEndReason] = []
        fixture.controller.onCallEnding = { endings.append($0) }
        fixture.controller.hangUp()
        fixture.controller.hangUp()
        fixture.controller.confirmRemoteRinging()
        #expect(!fixture.call.audio.isRingbackWanted)
        #expect(endings == [.left])
        try await waitUntil { fixture.controller.connection == .ended(.left) }
    }
    
    @Test
    func initialSentRingIsSilentAndDeclineWinsOverHangUp() async throws {
        let fixture = start(status: .calling(callee: callee, ring: .ringing(eventId: "$invite", sentAtMs: 1000, lifetimeMs: 30000), media: .connecting))
        #expect(!fixture.call.audio.isRingbackWanted)
        #expect(fixture.controller.connection == .calling(callee: callee, ring: .sending))
        var endings: [MatrixRTCEndReason] = []
        fixture.controller.onCallEnding = { endings.append($0) }
        fixture.rtcCall.statusSubscription.push(.ended(reason: .declined))
        try await waitUntil { !endings.isEmpty }
        fixture.controller.hangUp()
        #expect(endings == [.declined])
        #expect(!fixture.call.audio.isRingbackWanted)
    }
    
    @Test
    func waitingLabelUsesTheDeclaredType() {
        let ring = MatrixRTCRingPhase.ringing(eventID: "$invite", sentAt: .now, lifetime: .seconds(60))
        #expect(MatrixRTCRingPhase.sending.progressLabel(isAudioCall: true) == "Voice call · Calling…")
        #expect(MatrixRTCRingPhase.sending.progressLabel(isAudioCall: false) == "Video call · Calling…")
        #expect(ring.progressLabel(isAudioCall: true) == "Voice call · Ringing…")
        #expect(ring.progressLabel(isAudioCall: false) == "Video call · Ringing…")
    }
    
    // MARK: - Helpers
    
    private let roomID = "!room:example.org"
    private let callee = "@bob:example.org"
    
    /// Collected through a reference so the closure has somewhere to write that outlives the call.
    private final class Recorder {
        var actions: [ElementCallControllerAction] = []
        var cancellable: AnyCancellable?
        
        init(_ controller: ElementCallController) {
            cancellable = controller.actions.sink { [self] action in actions.append(action) }
        }
        
        var sawEnded: Bool {
            endedCount > 0
        }
        
        var endedCount: Int {
            actions.count {
                if case .ended = $0 {
                    true
                } else {
                    false
                }
            }
        }
        
        var sawRestoreRequested: Bool {
            actions.contains {
                if case .restoreRequested = $0 {
                    true
                } else {
                    false
                }
            }
        }
    }
    
    private struct Fixture {
        let controller: ElementCallController
        let system: ElementCallFakeSystem
        let rtcCall: FakeRTCCall
        let call: MatrixRTCCall
    }
    
    /// One second of silence for each end sound, so a test knows exactly how long one lasts.
    private static let endSoundLength = Duration.seconds(1)
    
    @Test
    func aStaleCoreStatusCannotEndAReplacementInTheSameRoom() async throws {
        let fixture = start(status: .connected(sinceMs: 1, degraded: false))
        let replacement = MatrixRTCCall(rtcCall: FakeRTCCall())
        fixture.controller.setPreviewState(callData: starting, room: ElementCallFakeRoom(),
                                           connection: .connected, rtcCall: replacement)
        fixture.controller.follow(replacement, roomID: roomID)
        fixture.rtcCall.statusSubscription.push(.ended(reason: .othersLeft))
        try await waitUntil { fixture.call.status == .ended(.othersLeft) }
        #expect(fixture.controller.rtcCall === replacement)
        #expect(fixture.controller.connection == .connected)
        #expect(!fixture.system.requests.contains(.end(roomID: roomID, reason: .remoteEnded)))
        fixture.call.stop()
        replacement.stop()
    }
    
    @Test
    func aQueuedCoreEndCannotEndAReplacementInTheSameRoom() async {
        let fixture = start(status: .ended(reason: .othersLeft))
        let replacement = MatrixRTCCall(rtcCall: FakeRTCCall())
        fixture.controller.setPreviewState(callData: starting, room: ElementCallFakeRoom(),
                                           connection: .connected, rtcCall: replacement)
        for _ in 0..<50 {
            await Task.yield()
        }
        #expect(fixture.controller.rtcCall === replacement)
        #expect(fixture.controller.connection == .connected)
        #expect(!fixture.system.requests.contains(.end(roomID: roomID, reason: .remoteEnded)))
        fixture.call.stop()
        replacement.stop()
    }
    
    private func start(status: FfiCallStatus,
                       clock: any Clock<Duration> = ContinuousClock(),
                       format: MatrixRTCMembershipFormat? = nil) -> Fixture {
        let system = ElementCallFakeSystem()
        let controller = ElementCallController(backend: ElementCallFakeMatrixBackend(),
                                               system: system,
                                               options: ElementCallOptions(),
                                               style: .stock,
                                               logger: nil,
                                               permissions: ElementCallFakeMediaPermissions())
        let rtcCall = FakeRTCCall(status: status)
        let silence = [Float](repeating: 0, count: 48000)
        let audio = CallAudio(soundEffects: CallSoundEffectRenderer(join: [], leave: [], raiseHand: [], declined: silence, timeout: silence))
        let call = MatrixRTCCall(rtcCall: rtcCall, audio: audio, clock: clock)
        let isDirect = if case .calling = status {
            true
        } else {
            false
        }
        controller.setPreviewState(callData: starting, room: ElementCallFakeRoom(isDirect: isDirect), connection: .joining, rtcCall: call, joiningFormat: format)
        call.start()
        controller.follow(call, roomID: roomID)
        return Fixture(controller: controller, system: system, rtcCall: rtcCall, call: call)
    }
    
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }
}

private extension ElementCallFakeSystem.Request {
    var isEnd: Bool {
        if case .end = self {
            true
        } else {
            false
        }
    }
}
