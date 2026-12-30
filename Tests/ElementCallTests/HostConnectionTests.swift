//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import ElementCallHost
@testable import ElementCallKit
@testable import ElementCallUI
import Foundation
import MatrixRtc
import Testing

@MainActor
struct HostConnectionTests {
    @Test
    func anUnknownParticipantDoesNotRecoverOwnDegradedMedia() async {
        let transport = FakeMediaSession()
        let media = MatrixRTCMediaSession(localMemberID: "me", mediaSession: transport)
        await media.start()
        var events = media.events.makeAsyncIterator()
        transport.send(.ownMediaConnectionState(degraded: true))
        #expect(await events.next() == .ownMediaConnectionDegraded(true))
        #expect(media.isOwnMediaDegraded)
        
        // A real event behind the diagnostic is a barrier proving the pump has processed it.
        transport.send(.unknownParticipant(identity: "unmatched"))
        transport.send(.handLowered(memberId: "peer"))
        let afterDiagnostic = await events.next()
        #expect(afterDiagnostic == .handLowered(memberID: "peer"))
        if afterDiagnostic != .handLowered(memberID: "peer") {
            #expect(await events.next() == .handLowered(memberID: "peer"))
        }
        #expect(media.isOwnMediaDegraded)
        
        transport.send(.ownMediaConnectionState(degraded: false))
        #expect(await events.next() == .ownMediaConnectionDegraded(false))
        #expect(!media.isOwnMediaDegraded)
        await media.disconnect()
    }
    
    @Test(arguments: [ElementCallConnection.connectingMedia, .ended(.left)])
    func startupCompletionCannotReviveAnEndedMediaSession(connection: ElementCallConnection) async {
        let fixture = Fixture(connection: connection)
        await fixture.media.start()
        await fixture.media.disconnect()
        #expect(fixture.media.hasEnded)
        
        fixture.controller.completeMediaStartup(on: fixture.media, roomID: fixture.room.roomID)
        #expect(fixture.controller.connection == connection)
        #expect(fixture.controller.connectedAt == nil)
        #expect(fixture.system.requests.isEmpty)
        await fixture.media.disconnect()
    }
    
    @Test
    func cancelledStartupCompletionCannotConnect() async {
        let fixture = Fixture(connection: .connectingMedia)
        let completion = Task {
            fixture.controller.completeMediaStartup(on: fixture.media, roomID: fixture.room.roomID)
        }
        completion.cancel()
        await completion.value
        #expect(fixture.controller.connection == .connectingMedia)
        #expect(fixture.controller.connectedAt == nil)
        #expect(fixture.system.requests.isEmpty)
        await fixture.media.disconnect()
    }
    
    @Test
    func oldStartupCompletionCannotConnectItsReplacementInTheSameRoom() async {
        let fixture = Fixture(connection: .connectingMedia)
        let replacement = replaceMedia(in: fixture, connection: .connectingMedia)
        fixture.controller.completeMediaStartup(on: fixture.media, roomID: fixture.room.roomID)
        #expect(fixture.controller.call === replacement)
        #expect(fixture.controller.connection == .connectingMedia)
        #expect(fixture.controller.connectedAt == nil)
        #expect(fixture.system.requests.isEmpty)
        await fixture.media.disconnect()
        await replacement.disconnect()
    }
    
    @Test
    func duplicateReadinessKeepsOneConnectionReportAndTheOriginalTime() async throws {
        let fixture = Fixture(connection: .connectingMedia)
        fixture.controller.completeMediaStartup(on: fixture.media, roomID: fixture.room.roomID)
        let connectedAt = try #require(fixture.controller.connectedAt)
        #expect(fixture.controller.connection == .connected)
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        
        await drain()
        fixture.controller.completeMediaStartup(on: fixture.media, roomID: fixture.room.roomID)
        #expect(fixture.controller.connectedAt == connectedAt)
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        await fixture.media.disconnect()
    }
    
    @Test
    func endingWhileMicrophonePublicationIsPendingCannotReportConnected() async throws {
        let fixture = Fixture(connection: .connectingMedia, holdingPublish: .microphone)
        await fixture.media.start()
        fixture.controller.observeMediaSession(fixture.media)
        let startup = Task {
            await fixture.controller.publishMedia(on: fixture.media, rtcCall: fixture.rtcCall,
                                                  room: fixture.room, prepareAudio: { }, cameraAccess: { true })
        }
        defer { fixture.transport.answerPublish() }
        try await waitUntil { fixture.transport.hasPendingPublish }
        fixture.controller.hangUp()
        try await waitUntil { fixture.controller.connection == .ended(.left) }
        fixture.transport.answerPublish()
        await startup.value
        #expect(fixture.controller.connection == .ended(.left))
        #expect(fixture.controller.connectedAt == nil)
        #expect(!fixture.system.requests.contains(.connected(roomID: fixture.room.roomID)))
        #expect(fixture.transport.published.allSatisfy { $0.kind == .microphone })
        await fixture.media.disconnect()
    }
    
    @Test
    func microphoneReadinessPrecedesCameraAndLateCameraFailureDoesNotAlertTheReplacement() async throws {
        let fixture = Fixture(connection: .connectingMedia, isAudioCall: false, holdingPublish: .camera)
        let startup = Task {
            await fixture.controller.publishMedia(on: fixture.media, rtcCall: fixture.rtcCall,
                                                  room: fixture.room, prepareAudio: { }, cameraAccess: { true })
        }
        defer { fixture.transport.answerPublish() }
        try await waitUntil { fixture.transport.hasPendingPublish }
        #expect(fixture.controller.connection == .connected)
        #expect(fixture.controller.connectedAt != nil)
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        
        let replacement = replaceMedia(in: fixture, connection: .connectingMedia)
        fixture.transport.answerPublish(failingWith: FakeRTCCall.RefusedError())
        await startup.value
        #expect(fixture.controller.call === replacement)
        #expect(fixture.controller.connection == .connectingMedia)
        #expect(fixture.controller.connectedAt == nil)
        #expect(fixture.controller.errorMessage == nil)
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        #expect(!fixture.media.isCameraEnabled)
        await fixture.media.disconnect()
        await replacement.disconnect()
    }
    
    @Test
    func cameraPermissionDoesNotDelayConnectionOrOverrideTurningTheCameraOff() async throws {
        let fixture = Fixture(connection: .connectingMedia, isAudioCall: false)
        let permission = CameraPermission()
        let startup = Task {
            await fixture.controller.publishMedia(on: fixture.media, rtcCall: fixture.rtcCall,
                                                  room: fixture.room, prepareAudio: { },
                                                  cameraAccess: { await permission.request() })
        }
        defer { permission.answer() }
        try await waitUntil { permission.wasRequested }
        #expect(fixture.controller.connection == .connected)
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        fixture.controller.setCameraEnabled(false)
        await drain()
        permission.answer()
        await startup.value
        #expect(!fixture.media.isCameraEnabled)
        #expect(fixture.transport.published.allSatisfy { $0.kind == .microphone })
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        await fixture.media.disconnect()
    }
    
    @Test
    func cameraButtonCancelsAPendingEnableAndAllowsAFreshTap() async throws {
        let fixture = Fixture(connection: .connected, holdingPublish: .camera)
        let viewModel = ElementCallScreenViewModel(controller: fixture.controller)
        let generation = fixture.controller.callGeneration
        let enabling = Task {
            await fixture.controller.setCameraEnabled(true, generation: generation)
        }
        defer { fixture.transport.answerPublish() }
        try await waitUntil { fixture.transport.hasPendingPublish && viewModel.context.viewState.isCameraEnabled }
        #expect(!fixture.media.isCameraEnabled)
        #expect(!fixture.controller.isCameraEnabled)
        viewModel.context.send(viewAction: .toggleCamera)
        try await waitUntil { !viewModel.context.viewState.isCameraEnabled }
        fixture.transport.answerPublish()
        await enabling.value
        #expect(!fixture.media.isCameraEnabled)
        #expect(!fixture.transport.localMutes.contains { $0.kind == .camera && !$0.muted })
        
        viewModel.context.send(viewAction: .toggleCamera)
        try await waitUntil { fixture.media.isCameraEnabled }
        #expect(fixture.transport.published.filter { $0.kind == .camera }.count == 1)
        await fixture.media.disconnect()
    }
    
    @Test
    func turningTheCameraOffDuringPublicationWinsBeforeItCanUnmute() async throws {
        let fixture = Fixture(connection: .connected, holdingPublish: .camera)
        let generation = fixture.controller.callGeneration
        let enabling = Task {
            await fixture.controller.setCameraEnabled(true, generation: generation, cameraAccess: { true })
        }
        defer { fixture.transport.answerPublish() }
        try await waitUntil { fixture.transport.hasPendingPublish }
        await fixture.controller.setCameraEnabled(false, generation: generation)
        fixture.transport.answerPublish()
        await enabling.value
        
        #expect(!fixture.media.isCameraEnabled)
        #expect(!fixture.controller.isCameraEnabled)
        #expect(!fixture.transport.localMutes.contains { $0.kind == .camera && !$0.muted })
        await fixture.media.disconnect()
    }
    
    @Test
    func mutingDuringMicrophonePublicationWinsOverTheInitialUnmutedIntent() async throws {
        let fixture = Fixture(connection: .connectingMedia, holdingPublish: .microphone)
        let startup = Task {
            await fixture.controller.publishMedia(on: fixture.media, rtcCall: fixture.rtcCall,
                                                  room: fixture.room, prepareAudio: { })
        }
        defer { fixture.transport.answerPublish() }
        try await waitUntil { fixture.transport.hasPendingPublish }
        fixture.controller.setMicrophoneMuted(true)
        try await waitUntil { fixture.media.isMicrophoneMuted }
        fixture.transport.answerPublish()
        await startup.value
        
        #expect(fixture.media.isMicrophoneMuted)
        #expect(fixture.controller.isMicrophoneMuted)
        #expect(fixture.transport.localMutes.last { $0.kind == .microphone }?.muted == true)
        await fixture.media.disconnect()
    }
    
    @Test
    func microphonePublicationCompletingAfterDisconnectCannotRestoreLocalMedia() async throws {
        let fixture = Fixture(connection: .connectingMedia, holdingPublish: .microphone)
        let publishing = Task { try await fixture.media.publishMicrophone(muted: false) }
        defer { fixture.transport.answerPublish() }
        try await waitUntil { fixture.transport.hasPendingPublish }
        await fixture.media.disconnect()
        fixture.transport.answerPublish()
        await #expect(throws: CancellationError.self) { try await publishing.value }
        #expect(fixture.media.hasEnded)
        #expect(fixture.transport.localMutes.isEmpty)
        #expect(fixture.controller.connectedAt == nil)
        #expect(fixture.system.requests.isEmpty)
    }
    
    @Test(arguments: [false, true])
    func queuedMicrophoneChangesCannotMuteAReplacementCall(isSystemMute: Bool) async {
        let fixture = Fixture(connection: .connected)
        if isSystemMute {
            fixture.controller.applySystemMute(true)
        } else {
            fixture.controller.setMicrophoneMuted(true)
        }
        // The old mute task has not had an actor turn; B reuses the exact same room context.
        let replacementTransport = FakeMediaSession()
        let replacement = MatrixRTCMediaSession(localMemberID: "replacement", mediaSession: replacementTransport,
                                                capturesCamera: false)
        fixture.controller.setPreviewState(callData: .init(isAudioCall: true, isStartingCall: true),
                                           room: fixture.room, connection: .connected, call: replacement)
        await drain()
        #expect(!replacement.isMicrophoneMuted)
        #expect(!fixture.media.isMicrophoneMuted)
        #expect(replacementTransport.localMutes.isEmpty)
        #expect(fixture.transport.localMutes.isEmpty)
        await fixture.media.disconnect()
        await replacement.disconnect()
    }
    
    @Test
    func queuedSystemControlsCannotAffectASameRoomReplacement() async throws {
        let fixture = Fixture(connection: .connected)
        let replacement = MatrixRTCMediaSession(localMemberID: "replacement", mediaSession: FakeMediaSession(), capturesCamera: false)
        try await replacement.setCameraEnabled(true)
        fixture.system.send(.microphoneMuteChanged(isMuted: true))
        fixture.system.send(.endCallRequested(roomID: fixture.room.roomID))
        // Activation belongs to the process. It can release a new call's own hold.
        fixture.system.send(.audioSessionActivated)
        fixture.controller.setPreviewState(callData: .init(isAudioCall: false, isStartingCall: true),
                                           room: fixture.room, connection: .connected, call: replacement)
        fixture.controller.audioSessionDidDeactivate()
        #expect(replacement.isCameraInterrupted)
        try await waitUntil { !replacement.isCameraInterrupted }
        #expect(fixture.controller.connection == .connected)
        #expect(!replacement.isMicrophoneMuted)
        #expect(!replacement.hasEnded)
        fixture.system.send(.microphoneMuteChanged(isMuted: true))
        try await waitUntil { replacement.isMicrophoneMuted }
        await fixture.media.disconnect()
        await replacement.disconnect()
    }
    
    @Test
    func queuedAudioDeactivationCannotPutARedialOnHold() async throws {
        let fixture = Fixture(connection: .connected)
        fixture.controller.isAudioEnabled = false
        let transport = FakeMediaSession()
        let replacement = MatrixRTCMediaSession(localMemberID: "replacement", mediaSession: transport,
                                                capturesCamera: false, capturesMicrophone: false)
        try await replacement.setCameraEnabled(true)
        fixture.controller.audioSessionDidActivate()
        fixture.system.send(.audioSessionDeactivated)
        fixture.controller.setPreviewState(callData: .init(isAudioCall: false, isStartingCall: true),
                                           room: fixture.room, connection: .connected)
        fixture.controller.installMediaSession(replacement)
        // A later current-generation event proves the queued deactivation has been delivered.
        fixture.system.send(.microphoneMuteChanged(isMuted: true))
        try await waitUntil { replacement.isMicrophoneMuted }
        #expect(fixture.controller.connection == .connected)
        #expect(!replacement.isCameraInterrupted)
        #expect(!replacement.hasEnded)
        #expect(transport.publishedInterruptions == [.normal])
        
        fixture.system.send(.audioSessionDeactivated)
        try await waitUntil { replacement.isCameraInterrupted }
        #expect(transport.publishedInterruptions == [.normal, .interrupted])
        fixture.system.send(.audioSessionActivated)
        try await waitUntil { !replacement.isCameraInterrupted }
        #expect(transport.publishedInterruptions == [.normal, .interrupted, .resuming, .normal])
        await fixture.media.disconnect()
        await replacement.disconnect()
    }
    
    @Test
    func anEndRequestForAnOlderRoomCannotEndTheCurrentRoom() async throws {
        let fixture = Fixture(connection: .connected)
        fixture.system.send(.endCallRequested(roomID: "!older:example.org"))
        // A following event proves the system publisher was delivered, without racing a timer.
        fixture.system.send(.microphoneMuteChanged(isMuted: true))
        try await waitUntil { fixture.controller.connection == .ended(.left) || fixture.media.isMicrophoneMuted }
        await drain()
        #expect(fixture.controller.connection == .connected)
        #expect(fixture.controller.call === fixture.media)
        #expect(fixture.media.isMicrophoneMuted)
        #expect(!fixture.system.requests.contains(.end(roomID: fixture.room.roomID, reason: .local)))
        await fixture.media.disconnect()
    }
    
    @Test
    func ownRecoveryBeforeMicrophoneReadinessCannotConnectTheHost() async throws {
        let fixture = Fixture(connection: .connectingMedia)
        await fixture.media.start()
        fixture.controller.observeMediaSession(fixture.media)
        fixture.transport.send(.ownMediaConnectionState(degraded: true))
        try await waitUntil { fixture.media.isOwnMediaDegraded }
        fixture.transport.send(.ownMediaConnectionState(degraded: false))
        try await waitUntil { !fixture.media.isOwnMediaDegraded }
        await drain()
        #expect(fixture.controller.connection == .connectingMedia)
        #expect(fixture.controller.connectedAt == nil)
        #expect(fixture.system.requests.isEmpty)
        await fixture.media.disconnect()
    }
    
    @Test
    func initialOwnMediaDegradationDelaysTheFirstConnectionUntilRecovery() async throws {
        let fixture = Fixture(connection: .connectingMedia, holdingPublish: .microphone)
        await fixture.media.start()
        fixture.controller.observeMediaSession(fixture.media)
        let startup = Task {
            await fixture.controller.publishMedia(on: fixture.media, rtcCall: fixture.rtcCall,
                                                  room: fixture.room, prepareAudio: { })
        }
        defer { fixture.transport.answerPublish() }
        try await waitUntil { fixture.transport.hasPendingPublish }
        fixture.transport.send(.ownMediaConnectionState(degraded: true))
        try await waitUntil { fixture.media.isOwnMediaDegraded }
        fixture.transport.answerPublish()
        await startup.value
        #expect(fixture.controller.connection == .connectingMedia)
        #expect(fixture.controller.connectedAt == nil)
        #expect(fixture.system.requests.isEmpty)
        
        fixture.transport.send(.ownMediaConnectionState(degraded: false))
        try await waitUntil { fixture.controller.connection == .connected }
        #expect(fixture.controller.connectedAt != nil)
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        await fixture.media.disconnect()
    }
    
    @Test
    func pickupDuringOwnMediaLossStopsRingingAndConnectsOnRecovery() async throws {
        let fixture = Fixture(connection: .calling(callee: "@bob:example.org", ring: .sending))
        await fixture.media.start()
        fixture.controller.observeMediaSession(fixture.media)
        fixture.controller.completeMediaStartup(on: fixture.media, roomID: fixture.room.roomID)
        fixture.transport.send(.ownMediaConnectionState(degraded: true))
        try await waitUntil { fixture.media.isOwnMediaDegraded }
        
        // The core already has the pickup when the controller starts following it.
        fixture.controller.follow(fixture.rtcCall, roomID: fixture.room.roomID)
        #expect(fixture.controller.connection == .connectingMedia)
        #expect(fixture.controller.connectedAt == nil)
        #expect(fixture.system.requests.isEmpty)
        fixture.transport.send(.ownMediaConnectionState(degraded: false))
        try await waitUntil { fixture.controller.connection == .connected }
        #expect(fixture.controller.connectedAt != nil)
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        await fixture.media.disconnect()
    }
    
    @Test(arguments: [ElementCallConnection.joining, .calling(callee: "@bob:example.org", ring: .sending)])
    func firstConnectionAfterMediaLossUsesRecoveryTimeWhenCoreWins(connection: ElementCallConnection) async throws {
        let fixture = Fixture(connection: connection)
        await fixture.media.start()
        fixture.controller.completeMediaStartup(on: fixture.media, roomID: fixture.room.roomID)
        fixture.transport.send(.ownMediaConnectionState(degraded: true))
        try await waitUntil { fixture.media.isOwnMediaDegraded }
        await fixture.setAggregateDegraded(true)
        try await waitUntil { fixture.rtcCall.status.isDegraded }
        fixture.controller.follow(fixture.rtcCall, roomID: fixture.room.roomID)
        #expect(fixture.controller.connection == .connectingMedia)
        #expect(fixture.controller.connectedAt == nil)
        #expect(fixture.system.requests.isEmpty)
        
        // Hold the host's own-media event until the core has delivered the old pickup time.
        fixture.transport.send(.ownMediaConnectionState(degraded: false))
        try await waitUntil { !fixture.media.isOwnMediaDegraded }
        await fixture.setAggregateDegraded(false)
        try await waitUntil { fixture.controller.connection == .connected }
        let anchor = try #require(fixture.controller.connectedAt)
        #expect(anchor > Date(timeIntervalSince1970: 0))
        #expect(fixture.controller.audioOutputs.contains(.speaker))
        fixture.controller.handle(.ownMediaConnectionDegraded(false), from: fixture.media)
        #expect(fixture.controller.connectedAt == anchor)
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        await fixture.media.disconnect()
    }
    
    @Test
    func coreConnectionBeforeAttachmentWaitsForMicrophonePublication() async throws {
        let fixture = Fixture(connection: .joining, holdingPublish: .microphone)
        let controller = fixture.controller
        controller.setPreviewState(callData: .init(isAudioCall: true, isStartingCall: false),
                                   room: fixture.room, connection: .joining, rtcCall: fixture.rtcCall)
        controller.follow(fixture.rtcCall, roomID: fixture.room.roomID)
        #expect(controller.connection == .connectingMedia)
        #expect(controller.connectedAt == nil)
        #expect(fixture.system.requests.isEmpty)
        
        await fixture.media.start()
        controller.installMediaSession(fixture.media)
        let startup = Task {
            await controller.publishMedia(on: fixture.media, rtcCall: fixture.rtcCall, room: fixture.room, prepareAudio: { })
        }
        defer { fixture.transport.answerPublish() }
        try await waitUntil { fixture.transport.hasPendingPublish }
        await fixture.setAggregateDegraded(true)
        try await waitUntil { fixture.rtcCall.status.isDegraded }
        await drain()
        #expect(controller.connection == .connectingMedia)
        #expect(controller.connectedAt == nil)
        #expect(fixture.system.requests.isEmpty)
        
        fixture.transport.answerPublish()
        await startup.value
        #expect(controller.connection == .connected)
        #expect(controller.connectedAt != nil)
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        await fixture.media.disconnect()
    }
    
    @Test
    func pendingSystemMutePublishesMutedWithoutEchoingToTheSystem() async throws {
        let fixture = Fixture(connection: .joining)
        let controller = fixture.controller
        controller.setPreviewState(callData: .init(isAudioCall: true, isStartingCall: true),
                                   room: fixture.room, connection: .joining, rtcCall: fixture.rtcCall)
        controller.applySystemMute(true)
        #expect(controller.isMicrophoneMuted)
        #expect(fixture.system.requests.isEmpty)
        controller.follow(fixture.rtcCall, roomID: fixture.room.roomID)
        await fixture.media.start()
        controller.installMediaSession(fixture.media)
        await controller.publishMedia(on: fixture.media, rtcCall: fixture.rtcCall, room: fixture.room, prepareAudio: { })
        #expect(fixture.transport.published.first?.muted == true)
        controller.applySystemMute(false)
        try await waitUntil { !controller.isMicrophoneMuted }
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        controller.setMicrophoneMuted(true)
        #expect(fixture.system.requests.last == .microphone(enabled: false, roomID: fixture.room.roomID))
        await fixture.media.disconnect()
    }
    
    @Test
    func coreStatusBeforeRecoveryEventRestoresTheSystemConnectionOnce() async throws {
        let anchor = Date(timeIntervalSince1970: 1234)
        let fixture = Fixture(connection: .connected, connectedAt: anchor)
        await fixture.media.start()
        // Deliver the host events by hand so the status reader wins the second race.
        fixture.transport.send(.ownMediaConnectionState(degraded: true))
        try await waitUntil { fixture.media.isOwnMediaDegraded }
        fixture.controller.handle(.ownMediaConnectionDegraded(true), from: fixture.media)
        fixture.transport.send(.ownMediaConnectionState(degraded: false))
        try await waitUntil { !fixture.media.isOwnMediaDegraded }
        fixture.controller.follow(fixture.rtcCall, roomID: fixture.room.roomID)
        fixture.controller.handle(.ownMediaConnectionDegraded(false), from: fixture.media)
        
        #expect(fixture.controller.connection == .connected)
        #expect(fixture.controller.connectedAt == anchor)
        #expect(fixture.system.requests == [.disconnected(roomID: fixture.room.roomID),
                                            .connected(roomID: fixture.room.roomID)])
        await fixture.media.disconnect()
    }
    
    @Test
    func ownMediaReconnectCoalescesReportsAndPreservesTheFirstConnectionTime() async throws {
        let connectedAt = Date(timeIntervalSince1970: 1234)
        let fixture = Fixture(connection: .connected, connectedAt: connectedAt)
        await fixture.media.start()
        fixture.controller.observeMediaSession(fixture.media)
        fixture.transport.send(.ownMediaConnectionState(degraded: true))
        fixture.transport.send(.ownMediaConnectionState(degraded: true))
        // A separate aggregate event is a barrier behind both duplicate own-media events.
        await fixture.setAggregateDegraded(true)
        try await waitUntil { fixture.rtcCall.status.isDegraded }
        await drain()
        #expect(fixture.controller.connection == .connectingMedia)
        #expect(fixture.controller.isInCall)
        #expect(fixture.controller.call === fixture.media)
        #expect(fixture.controller.connectedAt == connectedAt)
        #expect(fixture.system.requests == [.disconnected(roomID: fixture.room.roomID)])
        
        fixture.transport.send(.ownMediaConnectionState(degraded: false))
        fixture.transport.send(.ownMediaConnectionState(degraded: false))
        await fixture.setAggregateDegraded(false)
        try await waitUntil { fixture.controller.connection == .connected && !fixture.rtcCall.status.isDegraded }
        await drain()
        #expect(fixture.controller.connectedAt == connectedAt)
        #expect(fixture.system.requests == [.disconnected(roomID: fixture.room.roomID),
                                            .connected(roomID: fixture.room.roomID)])
        await fixture.media.disconnect()
    }
    
    @Test
    func ownMediaRecoveryRestoresTheHostWhileOnlyRemoteMediaRemainsDegraded() async throws {
        let connectedAt = Date(timeIntervalSince1970: 1234)
        let fixture = Fixture(connection: .connected, connectedAt: connectedAt)
        await fixture.media.start()
        fixture.controller.observeMediaSession(fixture.media)
        fixture.transport.send(.ownMediaConnectionState(degraded: true))
        try await waitUntil { fixture.controller.connection == .connectingMedia }
        await fixture.setAggregateDegraded(true)
        try await waitUntil { fixture.rtcCall.status.isDegraded }
        fixture.transport.send(.ownMediaConnectionState(degraded: false))
        try await waitUntil { fixture.controller.connection == .connected }
        #expect(!fixture.media.isOwnMediaDegraded)
        #expect(fixture.rtcCall.status.isDegraded)
        #expect(fixture.controller.connectedAt == connectedAt)
        #expect(fixture.system.requests == [.disconnected(roomID: fixture.room.roomID),
                                            .connected(roomID: fixture.room.roomID)])
        await fixture.media.disconnect()
    }
    
    @Test
    func staleOwnMediaEventsCannotReportConnectionForAReplacementInTheSameRoom() async throws {
        let fixture = Fixture(connection: .connected)
        await fixture.media.start()
        fixture.controller.observeMediaSession(fixture.media)
        let replacement = MatrixRTCMediaSession(localMemberID: "replacement", mediaSession: FakeMediaSession(),
                                                capturesCamera: false)
        let connectedAt = Date(timeIntervalSince1970: 5678)
        fixture.controller.setPreviewState(callData: .init(isAudioCall: true, isStartingCall: true),
                                           room: fixture.room, connection: .connected,
                                           connectedAt: connectedAt, call: replacement)
        fixture.transport.send(.ownMediaConnectionState(degraded: true))
        fixture.transport.send(.ownMediaConnectionState(degraded: false))
        await fixture.setAggregateDegraded(true)
        try await waitUntil { fixture.rtcCall.status.isDegraded }
        await drain()
        #expect(fixture.controller.call === replacement)
        #expect(fixture.controller.connection == .connected)
        #expect(fixture.controller.connectedAt == connectedAt)
        #expect(!replacement.isOwnMediaDegraded)
        #expect(fixture.system.requests.isEmpty)
        await fixture.media.disconnect()
        await replacement.disconnect()
    }
    
    @Test(arguments: [ElementCallConnection.idle, .joining, .ended(.left), .failed(.other("failed"))])
    func ownMediaEventsCannotConnectAnUnreadyOrTerminalHost(connection: ElementCallConnection) async throws {
        let fixture = Fixture(connection: connection)
        await fixture.media.start()
        fixture.controller.observeMediaSession(fixture.media)
        fixture.transport.send(.ownMediaConnectionState(degraded: true))
        fixture.transport.send(.ownMediaConnectionState(degraded: false))
        await fixture.setAggregateDegraded(true)
        try await waitUntil { fixture.rtcCall.status.isDegraded }
        await drain()
        #expect(fixture.controller.connection == connection)
        #expect(fixture.controller.connectedAt == nil)
        #expect(fixture.system.requests.isEmpty)
        await fixture.media.disconnect()
    }
    
    private func publisher(_ id: String = "bob-device", user: String = "@bob:example.org", kind: FfiStreamKind = .microphone) -> FfiParticipant {
        FfiParticipant(memberId: id, userId: user, deviceId: id, isLocal: false,
                       connection: .connected, unableToDecrypt: nil,
                       streams: [.init(kind: kind, muted: true)],
                       handRaisedAtMs: nil, handRaisedPosition: nil)
    }
    
    @Test
    func directTimerRejectsAPeerWhoLeftDuringLocalSetup() async throws {
        let fixture = Fixture(connection: .joining, isDirect: true, isStartingCall: false)
        fixture.transport.setParticipants([publisher()])
        await fixture.media.start()
        fixture.controller.installMediaSession(fixture.media)
        fixture.controller.follow(fixture.rtcCall, roomID: fixture.room.roomID)
        try await waitUntil { fixture.controller.connection == .connectingMedia }
        fixture.transport.setParticipants([])
        fixture.controller.completeMediaStartup(on: fixture.media, roomID: fixture.room.roomID)
        #expect(fixture.controller.connection == .connected)
        #expect(fixture.controller.connectedAt == nil)
        await fixture.media.disconnect()
    }
    
    @Test
    func directTimerIgnoresEarlyMembershipAndSameAccountMediaUntilMutedRemotePeerArrives() async throws {
        let fixture = Fixture(connection: .calling(callee: "@bob:example.org", ring: .sending), isDirect: true)
        var clockNow = Date(timeIntervalSince1970: 100)
        fixture.controller.now = { clockNow }
        await fixture.media.start()
        fixture.controller.installMediaSession(fixture.media)
        fixture.controller.completeMediaStartup(on: fixture.media, roomID: fixture.room.roomID)
        
        // Pickup arrives with an early `sinceMs` before any remote media reaches the SFU.
        fixture.rtcDriver.statusSubscription.push(.connected(sinceMs: 95000, degraded: false))
        fixture.controller.follow(fixture.rtcCall, roomID: fixture.room.roomID)
        try await waitUntil { fixture.controller.connection == .connected }
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        #expect(fixture.controller.connectedAt == nil)
        
        // A second device of our own account publishing media does not start a Direct timer.
        clockNow = Date(timeIntervalSince1970: 103)
        fixture.transport.setParticipants([publisher("own-second-device", user: "@alice:example.org"), publisher(kind: .data)])
        fixture.transport.sendRoster([
            remoteTile(memberID: "own-second-device", userID: "@alice:example.org", microphoneMuted: false),
            remoteTile(memberID: "bob-device", userID: "@bob:example.org", microphoneMuted: true)
        ])
        fixture.transport.send(.streamStarted(memberId: "own-second-device", kind: .microphone))
        await drain()
        #expect(fixture.controller.connectedAt == nil)
        
        // A muted remote peer (different account) publishing its microphone starts the timer now.
        fixture.transport.setParticipants([publisher()])
        clockNow = Date(timeIntervalSince1970: 105)
        fixture.transport.send(.streamStarted(memberId: "bob-device", kind: .microphone))
        fixture.transport.send(.streamMuted(memberId: "bob-device", kind: .microphone))
        try await waitUntil { fixture.controller.connectedAt == Date(timeIntervalSince1970: 105) }
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        
        // Own-media reconnect preserves the first Direct media anchor.
        clockNow = Date(timeIntervalSince1970: 120)
        fixture.transport.send(.ownMediaConnectionState(degraded: true))
        try await waitUntil { fixture.controller.connection == .connectingMedia }
        fixture.transport.send(.ownMediaConnectionState(degraded: false))
        try await waitUntil { fixture.controller.connection == .connected }
        #expect(fixture.controller.connectedAt == Date(timeIntervalSince1970: 105))
        
        // A new participation resets the timer state cleanly.
        fixture.controller.hangUp()
        try await waitUntil { fixture.controller.connection == .ended(.left) }
        #expect(fixture.controller.connectedAt == nil)
        await fixture.media.disconnect()
    }
    
    @Test
    func directIncomingJoinWithAlreadyMutedPeerStartsTimerOnlyOnceOwnMediaIsPublished() async throws {
        let fixture = Fixture(connection: .joining, isDirect: true, isStartingCall: false)
        var clockNow = Date(timeIntervalSince1970: 200)
        fixture.controller.now = { clockNow }
        fixture.transport.setParticipants([publisher()])
        await fixture.media.start()
        fixture.controller.installMediaSession(fixture.media)
        fixture.rtcDriver.statusSubscription.push(.connected(sinceMs: 190_000, degraded: false))
        fixture.controller.follow(fixture.rtcCall, roomID: fixture.room.roomID)
        try await waitUntil { fixture.controller.connection == .connectingMedia }
        #expect(fixture.controller.connectedAt == nil)
        #expect(fixture.system.requests.isEmpty)
        
        clockNow = Date(timeIntervalSince1970: 204)
        fixture.controller.completeMediaStartup(on: fixture.media, roomID: fixture.room.roomID)
        #expect(fixture.controller.connection == .connected)
        #expect(fixture.controller.connectedAt == Date(timeIntervalSince1970: 204))
        #expect(fixture.system.requests == [.connected(roomID: fixture.room.roomID)])
        await fixture.media.disconnect()
    }
    
    @Test
    func directTimerResolvesBufferedRemoteStreamOnceTileSuppliesUserID() async throws {
        let fixture = Fixture(connection: .calling(callee: "@bob:example.org", ring: .sending), isDirect: true)
        var clockNow = Date(timeIntervalSince1970: 300)
        fixture.controller.now = { clockNow }
        await fixture.media.start()
        fixture.controller.installMediaSession(fixture.media)
        fixture.controller.completeMediaStartup(on: fixture.media, roomID: fixture.room.roomID)
        fixture.rtcDriver.statusSubscription.push(.connected(sinceMs: 295_000, degraded: false))
        fixture.controller.follow(fixture.rtcCall, roomID: fixture.room.roomID)
        try await waitUntil { fixture.controller.connection == .connected }
        
        // Stream event arrives before the roster/membership maps its member ID to a user ID.
        fixture.transport.send(.streamStarted(memberId: "bob-device", kind: .microphone))
        await drain()
        #expect(fixture.controller.connectedAt == nil)
        
        fixture.transport.setParticipants([publisher()])
        clockNow = Date(timeIntervalSince1970: 302)
        fixture.transport.sendRoster([remoteTile(memberID: "bob-device", userID: "@bob:example.org", microphoneMuted: true)])
        try await waitUntil { fixture.controller.connectedAt == Date(timeIntervalSince1970: 302) }
        await fixture.media.disconnect()
    }
    
    @Test
    func directCallWithoutRemotePeerMediaNeverInventsATimerAndDoesNotRegressToCallingOnReconnect() async throws {
        let fixture = Fixture(connection: .calling(callee: "@bob:example.org", ring: .sending), isDirect: true)
        await fixture.media.start()
        fixture.controller.installMediaSession(fixture.media)
        fixture.controller.completeMediaStartup(on: fixture.media, roomID: fixture.room.roomID)
        fixture.rtcDriver.statusSubscription.push(.connected(sinceMs: 400_000, degraded: false))
        fixture.controller.follow(fixture.rtcCall, roomID: fixture.room.roomID)
        try await waitUntil { fixture.controller.connection == .connected }
        #expect(fixture.controller.connectedAt == nil)
        
        // A transient own-media drop after pickup shows Connecting rather than Calling again.
        fixture.transport.send(.ownMediaConnectionState(degraded: true))
        try await waitUntil { fixture.controller.connection == .connectingMedia }
        let viewModel = ElementCallScreenViewModel(controller: fixture.controller)
        #expect(viewModel.context.viewState.outgoingRingPhase == nil)
        #expect(fixture.controller.connectedAt == nil)
        
        fixture.controller.hangUp()
        try await waitUntil { fixture.controller.connection == .ended(.left) }
        #expect(fixture.controller.connectedAt == nil)
        await fixture.media.disconnect()
    }
    
    private func remoteTile(memberID: String, userID: String, microphoneMuted: Bool) -> FfiCallTile {
        FfiCallTile(memberId: memberID,
                    kind: .person,
                    userId: userID,
                    deviceId: memberID,
                    hero: false,
                    hasVideo: false,
                    microphoneMuted: microphoneMuted,
                    speaking: false,
                    handRaisedAtMs: nil,
                    handRaisedPosition: nil,
                    connection: .connected,
                    unableToDecrypt: nil,
                    interruption: nil)
    }
    
    private final class CameraPermission {
        private let replies: AsyncStream<Bool>
        private let continuation: AsyncStream<Bool>.Continuation
        private(set) var wasRequested = false
        
        init() {
            (replies, continuation) = AsyncStream.makeStream()
        }
        
        func request() async -> Bool {
            wasRequested = true
            var iterator = replies.makeAsyncIterator()
            return await iterator.next() ?? false
        }
        
        func answer() {
            continuation.yield(true)
            continuation.finish()
        }
    }
    
    private struct Fixture {
        let room: ElementCallFakeRoom
        let system = ElementCallFakeSystem()
        let transport: FakeMediaSession
        let media: MatrixRTCMediaSession
        let rtcDriver: FakeRTCCall
        let rtcCall: MatrixRTCCall
        let controller: ElementCallController
        
        init(connection: ElementCallConnection, connectedAt: Date? = nil,
             isAudioCall: Bool = true, isDirect: Bool = false, isStartingCall: Bool = true,
             holdingPublish: FfiStreamKind? = nil) {
            room = ElementCallFakeRoom(isDirect: isDirect)
            rtcDriver = FakeRTCCall()
            rtcCall = MatrixRTCCall(rtcCall: rtcDriver)
            rtcCall.start()
            transport = FakeMediaSession(holdingPublish: holdingPublish)
            media = MatrixRTCMediaSession(localMemberID: "me", mediaSession: transport, capturesCamera: false)
            controller = ElementCallController(backend: ElementCallFakeMatrixBackend(),
                                               system: system, options: .init(), style: .stock, logger: nil, permissions: ElementCallFakeMediaPermissions())
            controller.setPreviewState(callData: .init(isAudioCall: isAudioCall, isStartingCall: isStartingCall),
                                       room: room, connection: connection, connectedAt: connectedAt, call: media, rtcCall: rtcCall)
        }
        
        func setAggregateDegraded(_ degraded: Bool) async {
            rtcDriver.statusSubscription.push(.connected(sinceMs: 0, degraded: degraded))
            for _ in 0..<1000 {
                if rtcCall.status.isDegraded == degraded {
                    return
                }
                await Task.yield()
            }
        }
    }
    
    private func replaceMedia(in fixture: Fixture, connection: ElementCallConnection) -> MatrixRTCMediaSession {
        let replacement = MatrixRTCMediaSession(localMemberID: "replacement", mediaSession: FakeMediaSession())
        fixture.controller.setPreviewState(callData: .init(isAudioCall: true, isStartingCall: true),
                                           room: fixture.room, connection: connection, call: replacement)
        return replacement
    }
    
    private func drain() async {
        for _ in 0..<50 {
            await Task.yield()
        }
    }
    
    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<1000 {
            if predicate() {
                return
            }
            await Task.yield()
        }
        throw FakeRTCCall.RefusedError()
    }
}
