//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import ElementCallHost
@testable import ElementCallKit
import Foundation
import MatrixRtc
import Testing

@Suite("Native pickup timing and serial waits")
@MainActor
struct NativePickupTimingTests {
    @Test("Cancelling a pending audio restart ticket lets an immediate configuration change start cleanly")
    func cancelPendingRetiresStaleBackoffTicket() throws {
        var recovery = MediaRestart()
        let firstTicket = recovery.schedule()
        let first = try #require(firstTicket)
        #expect(recovery.pending == first)
        
        recovery.cancelPending()
        #expect(recovery.pending == nil)
        let claimedStale = recovery.claim(first)
        #expect(!claimedStale)
        
        let nextTicket = recovery.schedule()
        let next = try #require(nextTicket)
        #expect(next.delayMilliseconds == 900)
        let claimedNext = recovery.claim(next)
        #expect(claimedNext)
    }
    
    @Test("Unchanged microphone mute state skips redundant transport mute round-trip during publish")
    func publishMicrophoneSkipsRedundantTransportMute() async throws {
        let transport = FakeMediaSession()
        let session = MatrixRTCMediaSession(localMemberID: "me", mediaSession: transport, capturesCamera: false, capturesMicrophone: false)
        try await session.publishMicrophone(muted: false)
        
        #expect(transport.published.count == 1)
        #expect(transport.published.first?.muted == false)
        #expect(transport.localMutes.isEmpty)
        await session.disconnect()
    }
    
    @Test("Muting while microphone publication is in flight still reconciles transport mute")
    func publishMicrophoneReconcilesChangedMute() async throws {
        let transport = FakeMediaSession(holdingPublish: .microphone)
        let session = MatrixRTCMediaSession(localMemberID: "me", mediaSession: transport, capturesCamera: false, capturesMicrophone: false)
        let publishing = Task { try await session.publishMicrophone(muted: false) }
        defer { transport.answerPublish() }
        for _ in 0..<1000 where !transport.hasPendingPublish {
            await Task.yield()
        }
        #expect(transport.hasPendingPublish)
        #expect(session.mutePublishingMicrophone(true))
        transport.answerPublish()
        try await publishing.value
        
        #expect(transport.localMutes.last?.kind == .microphone)
        #expect(transport.localMutes.last?.muted == true)
        await session.disconnect()
    }
    
    @Test("Pickup timings separate own media connection from microphone publication regardless of order")
    func pickupStagesSplitMediaAndMicrophone() async {
        let clock = MatrixRTCManualClock()
        let room = ElementCallFakeRoom()
        let system = ElementCallFakeSystem()
        let controller = ElementCallController(backend: ElementCallFakeMatrixBackend(),
                                               system: system,
                                               options: .init(),
                                               style: .stock,
                                               logger: nil,
                                               permissions: ElementCallFakeMediaPermissions())
        controller.clock = clock
        controller.isAudioEnabled = false
        
        var timings: [ElementCallPickupTiming] = []
        controller.onPickupStage = { timings.append($0) }
        
        let transport = FakeMediaSession(holdingPublish: .microphone)
        let rtcDriver = FakeRTCCall(status: .connecting)
        let rtcCall = MatrixRTCCall(rtcCall: rtcDriver)
        rtcCall.start()
        let media = MatrixRTCMediaSession(localMemberID: "me", mediaSession: transport, capturesCamera: false, capturesMicrophone: false)
        controller.scriptedJoin = { (rtcCall, media) }
        
        controller.startCall(.init(intent: .audio, isStartingCall: false, skipsLobby: true), room: room)
        for _ in 0..<1000 where !transport.hasPendingPublish {
            await Task.yield()
        }
        #expect(transport.hasPendingPublish)
        
        clock.advance(by: .milliseconds(250))
        rtcDriver.statusSubscription.push(.connected(sinceMs: 0, degraded: false))
        for _ in 0..<1000 where !timings.contains(where: { $0.stage == .ownMediaConnected }) {
            await Task.yield()
        }
        #expect(timings.contains { $0.stage == .ownMediaConnected && $0.elapsed == .milliseconds(250) })
        #expect(!timings.contains { $0.stage == .connected })
        #expect(controller.connection == .connectingMedia)
        #expect(controller.connectedAt == nil)
        #expect(!system.requests.contains(.connected(roomID: room.roomID)))
        
        clock.advance(by: .milliseconds(150))
        transport.answerPublish()
        for _ in 0..<1000 where !timings.contains(where: { $0.stage == .connected }) {
            await Task.yield()
        }
        #expect(timings.contains { $0.stage == .microphonePublished && $0.elapsed == .milliseconds(400) })
        #expect(timings.contains { $0.stage == .connected && $0.elapsed == .milliseconds(400) })
        #expect(controller.connection == .connected)
        #expect(controller.connectedAt != nil)
        #expect(system.requests.count { $0 == .connected(roomID: room.roomID) } == 1)
        
        controller.setSystemInterrupted(true, isHeldByCallKit: true)
        controller.setSystemInterrupted(false, isHeldByCallKit: false)
        #expect(timings.contains { $0.stage == .callKitHoldChanged(isHeld: true) })
        #expect(timings.contains { $0.stage == .callKitHoldChanged(isHeld: false) })
        
        controller.hangUp()
        for _ in 0..<1000 where controller.isInCall {
            await Task.yield()
        }
    }
    
    @Test("Audio engine startup callback does not retain MatrixRTCCall and ignores stale callbacks after replacement")
    func audioEngineStartedCallbackReleasesCallAndIgnoresReplacement() async {
        let room = ElementCallFakeRoom()
        let controller = ElementCallController(backend: ElementCallFakeMatrixBackend(),
                                               system: ElementCallFakeSystem(),
                                               options: .init(),
                                               style: .stock,
                                               logger: nil,
                                               permissions: ElementCallFakeMediaPermissions())
        controller.isAudioEnabled = false
        var stages: [ElementCallPickupStage] = []
        controller.onPickupStage = { stages.append($0.stage) }
        
        weak var weakCall: MatrixRTCCall?
        do {
            let rtcDriver = FakeRTCCall(status: .connected(sinceMs: 0, degraded: false))
            let rtcCall = MatrixRTCCall(rtcCall: rtcDriver)
            weakCall = rtcCall
            rtcCall.start()
            let media = MatrixRTCMediaSession(localMemberID: "me", mediaSession: FakeMediaSession(),
                                              capturesCamera: false, capturesMicrophone: false)
            controller.scriptedJoin = { (rtcCall, media) }
            controller.startCall(.init(intent: .audio, isStartingCall: false, skipsLobby: true), room: room)
            for _ in 0..<1000 where !stages.contains(.connected) {
                await Task.yield()
            }
            controller.scriptedJoin = nil
            controller.hangUp()
            for _ in 0..<1000 where controller.isInCall {
                await Task.yield()
            }
            controller.reset()
        }
        for _ in 0..<50 {
            await Task.yield()
        }
        #expect(weakCall == nil)
    }
    
    @Test("Pickup stages expose closed-vocabulary stage keys including audioEngineWaitingForInput")
    func pickupStageKeysAreClosedVocabulary() {
        #expect(ElementCallPickupStage.callKitHoldChanged(isHeld: true).stageKey == "callKitHeld")
        #expect(ElementCallPickupStage.callKitHoldChanged(isHeld: false).stageKey == "callKitResumed")
        #expect(ElementCallPickupStage.audioEngineWaitingForInput.stageKey == "audioEngineWaitingForInput")
        #expect(ElementCallPickupStage.audioEngineStarted.stageKey == "audioEngineStarted")
        #expect(ElementCallPickupStage.firstRemoteAudioDecoded.stageKey == "firstRemoteAudioDecoded")
    }
}
