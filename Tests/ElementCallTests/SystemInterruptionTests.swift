//
// Copyright 2026 Letro.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import ElementCallHost
@testable import ElementCallKit
@testable import ElementCallUI
import MatrixRtc
import Testing

@MainActor
struct SystemInterruptionTests {
    private func peer(_ id: String, _ status: FfiCallInterruption?, kind: FfiTileKind = .person, connection: FfiConnectionState = .connected) -> FfiCallTile {
        FfiCallTile(memberId: id,
                    kind: kind,
                    userId: "@peer:example.org",
                    deviceId: id,
                    hero: false,
                    hasVideo: false,
                    microphoneMuted: true,
                    speaking: false,
                    handRaisedAtMs: nil,
                    handRaisedPosition: nil,
                    connection: connection,
                    unableToDecrypt: nil,
                    interruption: status)
    }
    
    @Test
    func seedTheCurrentSignalOnceWithoutClearingAnExistingHold() async {
        for held in [false, true] {
            let fixture = Fixture()
            let controller = ElementCallController.fake(connection: .connectingMedia)
            controller.isAudioEnabled = false
            controller.setSystemInterrupted(held)
            await fixture.call.start()
            #expect(fixture.transport.publishedInterruptions.isEmpty)
            controller.installMediaSession(fixture.call)
            fixture.call.setSystemInterrupted(held)
            #expect(fixture.transport.publishedInterruptions == [held ? .interrupted : .normal])
            await fixture.call.disconnect()
        }
    }
    
    @Test
    func idleAudioDeactivationDoesNotPutTheNextCallOnHold() async {
        let controller = ElementCallController.fake(connection: .idle)
        controller.isAudioEnabled = false
        controller.audioSessionDidDeactivate()
        controller.setPreviewState(callData: .init(isAudioCall: true, isStartingCall: false),
                                   room: ElementCallFakeRoom(), connection: .connectingMedia)
        let fixture = Fixture()
        await fixture.call.start()
        controller.installMediaSession(fixture.call)
        #expect(fixture.transport.publishedInterruptions == [.normal])
        controller.audioSessionDidActivate()
        controller.audioSessionDidDeactivate()
        #expect(fixture.transport.publishedInterruptions == [.normal, .interrupted])
        controller.audioSessionDidActivate()
        #expect(fixture.transport.publishedInterruptions == [.normal, .interrupted, .normal])
        await fixture.call.disconnect()
    }
    
    @Test
    func aPeerReportFollowsItsTileFromTheInitialSnapshotUntilClearOrReplacement() async throws {
        let fixture = Fixture()
        let transport = fixture.transport
        transport.sendRoster([peer("one", .interrupted), peer("two", nil), peer("one", .interrupted, kind: .screenShare)])
        await fixture.call.start()
        let model = ElementCallScreenViewModel(controller: fixture.controller)
        func labels() -> [String?] {
            model.context.viewState.tiles.map(\.peerInterruptionLabel)
        }
        try await waitForMediaState { labels() == [LetroL10n.onHold, nil, nil] }
        #expect(model.context.viewState.interruptionNotice?.name == "@peer:example.org")
        #expect(model.context.viewState.interruptionNotice?.status == LetroL10n.onHold)
        transport.sendRoster([peer("two", nil), peer("one", .resuming)])
        try await waitForMediaState { labels() == [nil, LetroL10n.captureResuming] }
        #expect(model.context.viewState.interruptionNotice?.status == LetroL10n.captureResuming)
        transport.sendRoster([peer("one", .unavailable)])
        try await waitForMediaState { labels() == [LetroL10n.mediaInterrupted] }
        #expect(model.context.viewState.interruptionNotice?.status == LetroL10n.mediaInterrupted)
        transport.sendRoster([peer("one", .normal)])
        try await waitForMediaState { labels() == [nil] }
        #expect(model.context.viewState.interruptionNotice == nil)
        transport.sendRoster([peer("one", .interrupted)])
        try await waitForMediaState { labels() == [LetroL10n.onHold] }
        transport.sendRoster([peer("one", .interrupted, connection: .reconnecting)])
        try await waitForMediaState { labels() == [nil] }
        #expect(model.context.viewState.interruptionNotice == nil)
        transport.sendRoster([peer("one", .interrupted)])
        try await waitForMediaState { labels() == [LetroL10n.onHold] }
        transport.sendRoster([peer("replacement", nil)])
        try await waitForMediaState { labels() == [nil] && model.context.viewState.tiles.first?.memberID == "replacement" }
        #expect(model.context.viewState.interruptionNotice?.message == nil)
        transport.sendRoster([peer("replacement", .interrupted)])
        try await waitForMediaState { labels() == [LetroL10n.onHold] }
        await fixture.call.disconnect()
        try await waitForMediaState { labels().compactMap { $0 }.isEmpty }
        #expect(model.context.viewState.interruptionNotice?.message == nil)
    }
    
    @Test
    func simultaneousInterruptionsFollowMembershipWhileTilesChangeRank() async throws {
        let fixture = Fixture()
        let transport = fixture.transport
        await fixture.call.start()
        let model = ElementCallScreenViewModel(controller: fixture.controller)
        let initialReads = transport.participantReads
        transport.setParticipants(["one", "two"].map {
            FfiParticipant(memberId: $0, userId: "@peer:example.org", deviceId: $0, isLocal: false,
                           connection: .connected, unableToDecrypt: nil, streams: [], handRaisedAtMs: nil, handRaisedPosition: nil)
        })
        transport.sendRoster([peer("two", .interrupted), peer("one", nil)])
        try await waitForMediaState { model.context.viewState.interruptionNotice?.status == LetroL10n.onHold }
        #expect(transport.participantReads == initialReads)
        
        transport.sendRoster([peer("two", .interrupted), peer("one", .resuming)])
        try await waitForMediaState { model.context.viewState.tiles.map(\.peerInterruptionLabel) == [LetroL10n.onHold, LetroL10n.captureResuming] }
        #expect(model.context.viewState.interruptionNotice?.status == LetroL10n.captureResuming)
        #expect(transport.participantReads == initialReads + 1)
        transport.sendRoster([peer("one", .resuming), peer("two", .interrupted)])
        try await waitForMediaState { model.context.viewState.tiles.first?.memberID == "one" }
        #expect(model.context.viewState.interruptionNotice?.status == LetroL10n.captureResuming)
        transport.sendRoster([peer("two", .interrupted), peer("one", .unavailable)])
        try await waitForMediaState { model.context.viewState.tiles.last?.peerInterruptionLabel == LetroL10n.mediaInterrupted }
        #expect(model.context.viewState.interruptionNotice?.status == LetroL10n.mediaInterrupted)
        #expect(transport.participantReads == initialReads + 1)
        
        transport.sendRoster([peer("two", .interrupted), peer("one", .normal)])
        try await waitForMediaState { model.context.viewState.interruptionNotice?.status == LetroL10n.onHold }
        #expect(transport.participantReads == initialReads + 1)
        await fixture.call.disconnect()
    }
    
    @Test
    func noBannerForOurOwnTileOrWhileTheCallIsConnecting() async throws {
        let fixture = Fixture()
        let local = MatrixRTCTile(peer("me", .interrupted), localMemberID: "me")
        #expect(local.peerInterruption == nil)
        fixture.transport.sendRoster([peer("one", .interrupted)])
        await fixture.call.start()
        let connecting = ElementCallController.fake(connection: .connectingMedia, call: fixture.call)
        let model = ElementCallScreenViewModel(controller: connecting)
        try await waitForMediaState { model.context.viewState.tiles.count == 1 }
        #expect(model.context.viewState.tiles.first?.peerInterruptionLabel == nil)
        await fixture.call.disconnect()
    }
    
    @Test
    func onlyTheFinalReleaseResumesAndNewerUserChoicesWin() async throws {
        let fixture = Fixture()
        try await fixture.start()
        let call = fixture.call
        let transport = fixture.transport
        fixture.controller.setSystemInterrupted(true)
        fixture.controller.audioSessionDidDeactivate()
        await call.setMicrophoneMuted(true)
        fixture.controller.setSystemInterrupted(false)
        #expect(transport.publishedInterruptions == [.interrupted])
        fixture.controller.audioSessionDidActivate()
        try await fixture.waitForMute(microphone: true, camera: false)
        #expect(transport.publishedInterruptions == [.interrupted, .resuming, .normal])
        #expect(call.isMicrophoneMuted)
        call.updateCameraRecovery(.recovering)
        call.updateCameraRecovery(.unavailable)
        call.updateMicrophoneRecovery(.recovering)
        #expect(transport.publishedInterruptions.suffix(2) == [.resuming, .unavailable])
        try await call.setCameraEnabled(false)
        #expect(transport.publishedInterruptions.last == .normal)
        await call.disconnect()
    }
    
    @Test
    func resumeWithNothingEnabledClearsWithoutAnnouncingADeviceRestart() async throws {
        let fixture = Fixture()
        try await fixture.start()
        fixture.controller.setSystemInterrupted(true)
        fixture.controller.applySystemMute(true)
        fixture.controller.setCameraEnabled(false)
        fixture.controller.setSystemInterrupted(false)
        #expect(fixture.transport.publishedInterruptions == [.interrupted, .normal])
        #expect(fixture.call.isMicrophoneMuted)
        #expect(!fixture.call.isCameraEnabled)
        await fixture.call.disconnect()
    }
    
    @Test
    func failureOutranksPendingRecoveryAndLateCallbacksAreInert() async throws {
        let fixture = Fixture()
        try await fixture.start()
        let call = fixture.call
        let transport = fixture.transport
        call.updateMicrophoneRecovery(.unavailable)
        call.updateCameraRecovery(.recovering)
        #expect(transport.publishedInterruptions == [.unavailable])
        await call.setMicrophoneMuted(true)
        #expect(transport.publishedInterruptions == [.unavailable, .resuming])
        call.updateCameraRecovery(.ready)
        fixture.controller.setSystemInterrupted(true)
        #expect(transport.publishedInterruptions.suffix(2) == [.normal, .interrupted])
        await call.disconnect()
        let writes = transport.publishedInterruptions
        fixture.controller.setSystemInterrupted(false)
        call.updateCameraRecovery(.unavailable)
        call.updateMicrophoneRecovery(.recovering)
        #expect(transport.publishedInterruptions == writes)
    }
    
    @Test
    func stalledCaptureTimesOutIndependentlyAndRetryWaitsForSuccess() async throws {
        let clock = MatrixRTCManualClock()
        let fixture = Fixture(clock: clock)
        try await fixture.start()
        let call = fixture.call
        call.updateMicrophoneRecovery(.recovering)
        try await waitForMediaState { clock.sleeperDeadlines == [.seconds(10)] }
        clock.advance(by: .seconds(9))
        call.updateCameraRecovery(.recovering)
        try await waitForMediaState { clock.sleeperDeadlines.contains(.seconds(19)) }
        #expect(fixture.transport.publishedInterruptions == [.resuming])
        clock.advance(by: .seconds(1))
        try await waitForMediaState { call.microphoneRecovery == .unavailable }
        #expect(call.cameraRecovery == .recovering)
        #expect(fixture.transport.publishedInterruptions.last == .unavailable)
        
        await call.setMicrophoneMuted(true)
        #expect(fixture.transport.publishedInterruptions.last == .resuming)
        clock.advance(by: .seconds(9))
        try await waitForMediaState { call.cameraRecovery == .unavailable }
        call.updateCameraRecovery(.recovering)
        #expect(fixture.transport.publishedInterruptions.last == .resuming)
        call.updateCameraRecovery(.unavailable)
        #expect(fixture.transport.publishedInterruptions.last == .unavailable)
        call.updateCameraRecovery(.recovering)
        call.updateCameraRecovery(.ready)
        #expect(fixture.transport.publishedInterruptions.suffix(2) == [.resuming, .normal])
        await call.disconnect()
    }
    
    @Test
    func anotherHoldOrIntentionalOffCancelsCaptureDeadlines() async throws {
        let clock = MatrixRTCManualClock()
        let fixture = Fixture(clock: clock)
        try await fixture.start()
        let call = fixture.call
        call.updateMicrophoneRecovery(.recovering)
        try await waitForMediaState { clock.sleeperDeadlines.contains(.seconds(10)) }
        fixture.controller.setSystemInterrupted(true)
        try await waitForMediaState { clock.sleeperDeadlines.isEmpty }
        clock.advance(by: .seconds(10))
        #expect(fixture.transport.publishedInterruptions.last == .interrupted)
        fixture.controller.setSystemInterrupted(false)
        call.updateCameraRecovery(.recovering)
        try await waitForMediaState { clock.sleeperDeadlines.contains(.seconds(20)) }
        try await call.setCameraEnabled(false)
        try await waitForMediaState { clock.sleeperDeadlines.isEmpty }
        clock.advance(by: .seconds(10))
        #expect(fixture.transport.publishedInterruptions.last == .normal)
        call.updateMicrophoneRecovery(.recovering)
        try await waitForMediaState { clock.sleeperDeadlines.contains(.seconds(30)) }
        await call.disconnect()
        try await waitForMediaState { clock.sleeperDeadlines.isEmpty }
    }
    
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
    func lateInitialPublicationHasADeadlineAndCanStillSucceed() async throws {
        for kind in [FfiStreamKind.microphone, .camera] {
            let clock = MatrixRTCManualClock()
            let fixture = Fixture(holdingPublish: kind, clock: clock)
            let publication = fixture.publish(kind)
            defer { fixture.transport.answerPublish() }
            try await waitForMediaState { fixture.transport.hasPendingPublish }
            fixture.controller.setSystemInterrupted(true)
            fixture.controller.setSystemInterrupted(false)
            #expect(fixture.transport.publishedInterruptions == [.interrupted, .resuming])
            try await waitForMediaState { clock.sleeperDeadlines == [.seconds(10)] }
            clock.advance(by: .seconds(10))
            try await waitForMediaState { fixture.transport.publishedInterruptions.last == .unavailable }
            #expect((fixture.call.microphoneRecovery == .unavailable) == (kind == .microphone))
            #expect((fixture.call.cameraRecovery == .unavailable) == (kind == .camera))
            // This scripted session has no hardware. A real device still needs its first frame.
            fixture.transport.answerPublish()
            try await publication.value
            #expect(fixture.transport.publishedInterruptions == [.interrupted, .resuming, .unavailable, .normal])
            await fixture.call.disconnect()
        }
    }
    
    @Test
    func cancellingAnInitialPublicationRetiresItsDeadline() async throws {
        for kind in [FfiStreamKind.microphone, .camera] {
            let clock = MatrixRTCManualClock()
            let fixture = Fixture(holdingPublish: kind, clock: clock)
            let publication = fixture.publish(kind)
            defer { fixture.transport.answerPublish() }
            try await waitForMediaState { fixture.transport.hasPendingPublish }
            fixture.controller.setSystemInterrupted(true)
            fixture.controller.setSystemInterrupted(false)
            try await waitForMediaState { clock.sleeperDeadlines.contains(.seconds(10)) }
            publication.cancel()
            fixture.transport.answerPublish()
            await #expect(throws: CancellationError.self) { try await publication.value }
            try await waitForMediaState { clock.sleeperDeadlines.isEmpty }
            fixture.controller.setSystemInterrupted(true)
            fixture.controller.setSystemInterrupted(false)
            #expect(fixture.transport.publishedInterruptions == [.interrupted, .resuming, .normal, .interrupted, .normal])
            await fixture.call.disconnect()
        }
    }
    
    @Test
    func turningOffAPendingSourceWinsOverLatePublication() async throws {
        for kind in [FfiStreamKind.microphone, .camera] {
            let fixture = Fixture(holdingPublish: kind)
            let publication = fixture.publish(kind)
            defer { fixture.transport.answerPublish() }
            try await waitForMediaState { fixture.transport.hasPendingPublish }
            fixture.controller.setSystemInterrupted(true)
            fixture.controller.setSystemInterrupted(false)
            if kind == .microphone {
                fixture.controller.applySystemMute(true)
            } else {
                fixture.controller.setCameraEnabled(false)
            }
            #expect(fixture.transport.publishedInterruptions == [.interrupted, .resuming, .normal])
            fixture.transport.answerPublish()
            try await publication.value
            #expect(fixture.transport.publishedInterruptions == [.interrupted, .resuming, .normal])
            #expect(kind == .microphone ? fixture.call.isMicrophoneMuted : !fixture.call.isCameraEnabled)
            await fixture.call.disconnect()
        }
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
    
    @Test
    func callKitHeldStateExposesResumeActionAndForwardsToSystemPort() async throws {
        let system = ElementCallFakeSystem()
        let room = ElementCallFakeRoom(roomID: "!held:example.org", displayName: "Held Call", isDirect: true)
        let transport = FakeMediaSession()
        let call = MatrixRTCMediaSession(localMemberID: "me", mediaSession: transport, capturesCamera: false, capturesMicrophone: false)
        let controller = ElementCallController(backend: ElementCallFakeMatrixBackend(),
                                               system: system,
                                               options: .init(),
                                               style: .stock,
                                               logger: nil,
                                               preferences: ElementCallFakePreferencesStore(),
                                               permissions: ElementCallFakeMediaPermissions())
        controller.isAudioEnabled = false
        controller.setPreviewState(callData: .init(isAudioCall: true, isStartingCall: true),
                                   room: room,
                                   connection: .connected,
                                   call: call)
        let viewModel = ElementCallScreenViewModel(controller: controller)
        
        // Non-CallKit interruption must not expose CallKit Resume or invoke system.resumeCall.
        controller.setSystemInterrupted(true, isHeldByCallKit: false)
        try await waitForMediaState { viewModel.context.viewState.isSystemInterrupted }
        #expect(!controller.isCallKitHeld)
        #expect(!viewModel.context.viewState.canResumeHeldCall)
        viewModel.context.send(viewAction: .resumeHeldCall)
        #expect(system.requests.isEmpty)
        
        // CallKit hold enables Resume even when already interrupted, and forwards to system.resumeCall.
        controller.setSystemInterrupted(true, isHeldByCallKit: true)
        try await waitForMediaState { viewModel.context.viewState.canResumeHeldCall }
        #expect(controller.isCallKitHeld)
        viewModel.context.send(viewAction: .resumeHeldCall)
        #expect(system.requests == [.resume(roomID: "!held:example.org")])
        
        // Clearing interruption clears CallKit hold and disables Resume.
        controller.setSystemInterrupted(false, isHeldByCallKit: false)
        try await waitForMediaState { !viewModel.context.viewState.canResumeHeldCall && !viewModel.context.viewState.isSystemInterrupted }
        #expect(!controller.isCallKitHeld)
        viewModel.context.send(viewAction: .resumeHeldCall)
        #expect(system.requests == [.resume(roomID: "!held:example.org")])
    }
    
    private struct Fixture {
        let transport: FakeMediaSession
        let call: MatrixRTCMediaSession
        let controller: ElementCallController
        
        init(holdingPublish kind: FfiStreamKind? = nil, clock: any Clock<Duration> = ContinuousClock()) {
            transport = FakeMediaSession(holdingPublish: kind)
            call = MatrixRTCMediaSession(localMemberID: "me", mediaSession: transport, clock: clock, capturesCamera: false, capturesMicrophone: false)
            controller = ElementCallController.fake(connection: .connected, call: call)
            controller.isAudioEnabled = false
        }
        
        func publish(_ kind: FfiStreamKind) -> Task<Void, any Error> {
            Task {
                if kind == .microphone {
                    try await call.publishMicrophone()
                } else {
                    try await call.setCameraEnabled(true)
                }
            }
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
