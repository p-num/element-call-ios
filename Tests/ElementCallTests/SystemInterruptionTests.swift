//
// Copyright 2026 Letro.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import ElementCallHost
@testable import ElementCallKit
import ElementCallUI
import MatrixRtc
import Testing

@MainActor
struct SystemInterruptionTests {
    @Test
    func recoveryIsIndependentPerSourceAndSilentAfterUserOffOrEnd() async throws {
        let fixture = Fixture()
        try await fixture.start()
        let call = fixture.call
        call.updateMicrophoneRecovery(.recovering)
        call.updateCameraRecovery(.unavailable)
        #expect(call.microphoneRecovery == .recovering)
        #expect(call.cameraRecovery == .unavailable)
        call.updateMicrophoneRecovery(.ready)
        #expect(call.microphoneRecovery == .ready)
        #expect(call.cameraRecovery == .unavailable)
        
        fixture.controller.setSystemInterrupted(true)
        call.updateMicrophoneRecovery(.unavailable)
        call.updateCameraRecovery(.recovering)
        #expect(call.microphoneRecovery == .ready)
        #expect(call.cameraRecovery == .ready)
        fixture.controller.setSystemInterrupted(false)
        call.updateCameraRecovery(.recovering)
        call.updateMicrophoneRecovery(.unavailable)
        #expect(call.cameraRecovery == .recovering)
        #expect(call.microphoneRecovery == .unavailable)
        await call.setMicrophoneMuted(true)
        try await call.setCameraEnabled(false)
        call.updateMicrophoneRecovery(.unavailable)
        call.updateCameraRecovery(.unavailable)
        #expect(call.microphoneRecovery == .ready)
        #expect(call.cameraRecovery == .ready)
        #expect(call.isMicrophoneMuted && !call.isCameraEnabled)
        
        await call.setMicrophoneMuted(false)
        try await call.setCameraEnabled(true)
        await call.disconnect()
        call.updateMicrophoneRecovery(.recovering)
        call.updateCameraRecovery(.unavailable)
        #expect(call.microphoneRecovery == .ready)
        #expect(call.cameraRecovery == .ready)
    }
    
    @Test(arguments: [false, true], [false, true])
    func resumeRestoresOnlyEnabledSources(microphoneMuted: Bool, cameraEnabled: Bool) async throws {
        let fixture = Fixture()
        try await fixture.call.publishMicrophone(muted: microphoneMuted)
        try await fixture.call.setCameraEnabled(true)
        if !cameraEnabled {
            try await fixture.call.setCameraEnabled(false)
        }
        fixture.controller.setSystemInterrupted(true)
        try await fixture.waitForMute(microphone: true, camera: true)
        #expect(fixture.controller.isMicrophoneMuted == microphoneMuted)
        #expect(fixture.controller.isCameraEnabled == cameraEnabled)
        #expect(!fixture.call.hasVideo)
        
        fixture.controller.setSystemInterrupted(false)
        try await fixture.waitForMute(microphone: microphoneMuted, camera: !cameraEnabled)
        #expect(fixture.call.hasVideo == cameraEnabled)
        #expect(fixture.transport.published.count == 2)
        await fixture.call.disconnect()
    }
    
    @Test(arguments: [true, false])
    func callKitAndSystemHoldsClearIndependently(callKitFirst: Bool) async throws {
        let fixture = Fixture()
        try await fixture.start()
        fixture.controller.audioSessionDidDeactivate()
        fixture.controller.setSystemInterrupted(true)
        try await fixture.waitForMute(microphone: true, camera: true)
        let count = fixture.transport.localMutes.count
        if callKitFirst {
            fixture.controller.audioSessionDidActivate()
        } else {
            fixture.controller.setSystemInterrupted(false)
        }
        #expect(fixture.call.isCameraInterrupted)
        #expect(fixture.transport.localMutes.count == count)
        if callKitFirst {
            fixture.controller.setSystemInterrupted(false)
        } else {
            fixture.controller.audioSessionDidActivate()
        }
        try await fixture.waitForMute(microphone: false, camera: false)
        await fixture.call.disconnect()
    }
    
    @Test
    func cameraInterruptionDoesNotPreventMicrophoneRecovery() async throws {
        let fixture = Fixture()
        try await fixture.start()
        await fixture.call.handleCameraInterruption(true)
        fixture.controller.setSystemInterrupted(true)
        try await fixture.waitForMute(microphone: true, camera: true)
        fixture.controller.setSystemInterrupted(false)
        try await fixture.waitForMute(microphone: false, camera: true)
        #expect(fixture.call.isCameraInterrupted)
        await fixture.call.handleCameraInterruption(false)
        try await fixture.waitForMute(microphone: false, camera: false)
        await fixture.call.disconnect()
    }
    
    @Test
    func aHoldBeforeMediaAttachesAppliesToBothPublications() async throws {
        let fixture = Fixture()
        let controller = ElementCallController.fake(connection: .connectingMedia)
        controller.isAudioEnabled = false
        controller.setSystemInterrupted(true)
        controller.installMediaSession(fixture.call)
        try await fixture.start()
        #expect(fixture.transport.published.map(\.muted) == [true, true])
        #expect(fixture.transport.localMutes.allSatisfy { mute in mute.muted })
        #expect(!controller.isMicrophoneMuted)
        #expect(controller.isCameraEnabled)
        controller.setSystemInterrupted(false)
        try await fixture.waitForMute(microphone: false, camera: false)
        await fixture.call.disconnect()
    }
    
    @Test
    func aHoldWhilePublishingCannotOverwriteANewerMute() async throws {
        let fixture = Fixture(holdingPublish: .microphone)
        let publishing = Task { try await fixture.call.publishMicrophone() }
        defer { fixture.transport.answerPublish() }
        try await waitForMediaState { fixture.transport.hasPendingPublish }
        fixture.controller.setSystemInterrupted(true)
        fixture.controller.applySystemMute(true)
        try await waitForMediaState { fixture.call.isMicrophoneMuted }
        fixture.transport.answerPublish()
        try await publishing.value
        fixture.controller.setSystemInterrupted(false)
        try await waitForMediaState { fixture.transport.appliedLocalMutes.count >= 2 }
        #expect(fixture.transport.localMutes.allSatisfy { mute in mute.muted })
        #expect(fixture.controller.isMicrophoneMuted)
        await fixture.call.disconnect()
    }
    
    @Test
    func userCanRequestMediaWhileHeldWithoutOpeningEitherSource() async throws {
        let fixture = Fixture()
        try await fixture.call.publishMicrophone(muted: true)
        fixture.controller.setSystemInterrupted(true)
        await fixture.call.setMicrophoneMuted(false)
        try await fixture.call.setCameraEnabled(true)
        #expect(fixture.transport.localMutes.allSatisfy { mute in mute.muted })
        #expect(fixture.call.isCameraInterrupted)
        #expect(!fixture.controller.isMicrophoneMuted)
        fixture.controller.setSystemInterrupted(false)
        try await fixture.waitForMute(microphone: false, camera: false)
        await fixture.call.disconnect()
    }
    
    @Test
    func staleResumeCannotUndoUserOffOrBlockTheOtherSource() async throws {
        let fixture = Fixture()
        try await fixture.start()
        fixture.controller.setSystemInterrupted(true)
        try await fixture.waitForMute(microphone: true, camera: true)
        fixture.transport.holdNextMute(kind: .microphone, muted: false)
        defer { fixture.transport.answerMute() }
        fixture.controller.setSystemInterrupted(false)
        try await waitForMediaState { fixture.transport.hasPendingMute }
        try await fixture.waitForMute(microphone: true, camera: false)
        await fixture.call.setMicrophoneMuted(true)
        try await fixture.call.setCameraEnabled(false)
        let count = fixture.transport.appliedLocalMutes.count
        fixture.transport.answerMute()
        try await waitForMediaState { fixture.transport.appliedLocalMutes.count >= count + 2 }
        try await fixture.waitForMute(microphone: true, camera: true)
        #expect(fixture.controller.isMicrophoneMuted)
        #expect(!fixture.controller.isCameraEnabled)
        await fixture.call.disconnect()
    }
    
    @Test(arguments: [false, true])
    func aUserOffRequestWinsEvenWhenRecoveryIsInTheSameTurn(systemMute: Bool) async throws {
        let fixture = Fixture()
        try await fixture.start()
        fixture.controller.setSystemInterrupted(true)
        try await fixture.waitForMute(microphone: true, camera: true)
        let count = fixture.transport.localMutes.count
        if systemMute {
            fixture.controller.applySystemMute(true)
        } else {
            fixture.controller.setMicrophoneMuted(true)
        }
        fixture.controller.setCameraEnabled(false)
        fixture.controller.setSystemInterrupted(false)
        #expect(fixture.call.isMicrophoneMuted)
        #expect(!fixture.call.isCameraEnabled)
        #expect(!fixture.call.hasVideo)
        try await waitForMediaState { fixture.transport.appliedLocalMutes.count >= count + 4 }
        #expect(fixture.transport.localMutes.dropFirst(count).allSatisfy { mute in mute.muted })
        await fixture.call.disconnect()
    }
    
    @Test
    func aLateCameraFlipCannotRestartCaptureAfterOffOrHangup() async throws {
        let fixture = Fixture()
        try await fixture.start()
        fixture.controller.switchCamera()
        #expect(!fixture.call.isFrontCamera)
        
        fixture.controller.setCameraEnabled(false)
        fixture.controller.switchCamera()
        #expect(!fixture.call.isFrontCamera)
        #expect(!fixture.call.isCameraEnabled)
        
        try await fixture.call.setCameraEnabled(true)
        fixture.controller.hangUp()
        // The hangup has begun, but its disconnect task has not yet had an actor turn.
        fixture.controller.switchCamera()
        #expect(!fixture.call.isFrontCamera)
        try await waitForMediaState { fixture.call.hasEnded }
        try fixture.call.switchCamera()
        #expect(!fixture.call.isFrontCamera)
        #expect(!fixture.call.isCameraEnabled)
    }
    
    @Test
    func lateResumeAfterDisconnectDoesNotReactivateMedia() async throws {
        let fixture = Fixture()
        try await fixture.start()
        fixture.controller.setSystemInterrupted(true)
        try await fixture.waitForMute(microphone: true, camera: true)
        await fixture.call.disconnect()
        let count = fixture.transport.localMutes.count
        fixture.controller.setSystemInterrupted(false)
        fixture.controller.audioSessionDidActivate()
        await fixture.call.handleCameraInterruption(false)
        #expect(fixture.transport.localMutes.count == count)
        #expect(!fixture.call.hasVideo)
    }
    
    private struct Fixture {
        let transport: FakeMediaSession
        let call: MatrixRTCMediaSession
        let controller: ElementCallController
        
        init(holdingPublish kind: FfiStreamKind? = nil) {
            transport = FakeMediaSession(holdingPublish: kind)
            call = MatrixRTCMediaSession(localMemberID: "me", mediaSession: transport, capturesCamera: false, capturesMicrophone: false)
            controller = ElementCallController.fake(connection: .connected, call: call)
            controller.isAudioEnabled = false
        }
        
        func start() async throws {
            try await call.publishMicrophone()
            try await call.setCameraEnabled(true)
        }
        
        func waitForMute(microphone: Bool, camera: Bool) async throws {
            try await waitForMediaState {
                let mutes = transport.appliedLocalMutes
                return mutes.last { $0.kind == .microphone }?.muted == microphone
                    && mutes.last { $0.kind == .camera }?.muted == camera
            }
        }
    }
}

@MainActor
private func waitForMediaState(_ predicate: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(5))
    while clock.now < deadline {
        if predicate() {
            return
        }
        try await clock.sleep(for: .milliseconds(1))
    }
    throw FakeRTCCall.RefusedError()
}
