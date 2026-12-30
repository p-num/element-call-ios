//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import ElementCallKit
import Foundation

/// Non-identifying pickup and join milestones reported by ``ElementCallController`` so a host can
/// separate signaling, media connection, CallKit hold, audio activation, microphone publication
/// and first decoded remote audio without waiting on aggregate connected outcomes.
public nonisolated enum ElementCallPickupStage: Sendable, Equatable {
    case microphonePermissionChecked
    case microphonePermissionRequested
    case microphonePermissionGranted
    case systemCallClaimStarted
    case systemCallClaimed
    case roomSeedingStarted
    case roomSeeded
    case membershipJoinStarted
    case membershipJoined
    case mediaAttachStarted
    case mediaAttached
    case audioSessionActivated
    case audioSessionDeactivated
    case callKitHoldChanged(isHeld: Bool)
    case audioEngineWaitingForInput
    case audioEngineStarted
    case microphonePublishStarted
    case microphonePublished
    case ownMediaConnected
    case connected
    case firstRemoteAudioDecoded
    
    /// Closed-vocabulary identifier shared between structured pickup logs and host diagnostics.
    public var stageKey: String {
        switch self {
        case .microphonePermissionChecked: "microphonePermissionChecked"
        case .microphonePermissionRequested: "microphonePermissionRequested"
        case .microphonePermissionGranted: "microphonePermissionGranted"
        case .systemCallClaimStarted: "systemCallClaimStarted"
        case .systemCallClaimed: "systemCallClaimed"
        case .roomSeedingStarted: "roomSeedingStarted"
        case .roomSeeded: "roomSeeded"
        case .membershipJoinStarted: "membershipJoinStarted"
        case .membershipJoined: "membershipJoined"
        case .mediaAttachStarted: "mediaAttachStarted"
        case .mediaAttached: "mediaAttached"
        case .audioSessionActivated: "audioSessionActivated"
        case .audioSessionDeactivated: "audioSessionDeactivated"
        case .callKitHoldChanged(let isHeld): isHeld ? "callKitHeld" : "callKitResumed"
        case .audioEngineWaitingForInput: "audioEngineWaitingForInput"
        case .audioEngineStarted: "audioEngineStarted"
        case .microphonePublishStarted: "microphonePublishStarted"
        case .microphonePublished: "microphonePublished"
        case .ownMediaConnected: "ownMediaConnected"
        case .connected: "connected"
        case .firstRemoteAudioDecoded: "firstRemoteAudioDecoded"
        }
    }
}

/// One pickup milestone with its monotonic elapsed time since ``ElementCallController/startCall(_:room:)``.
public nonisolated struct ElementCallPickupTiming: Sendable, Equatable {
    public let stage: ElementCallPickupStage
    public let elapsed: Duration
    
    public init(stage: ElementCallPickupStage, elapsed: Duration) {
        self.stage = stage
        self.elapsed = elapsed
    }
    
    public var elapsedMilliseconds: Int {
        let (seconds, attoseconds) = elapsed.components
        return Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
    }
}

extension ElementCallController {
    func reportOwnMediaConnected(memberCount: Int) {
        if !hasReportedOwnMediaConnected {
            hasReportedOwnMediaConnected = true
            recordPickupStage(.ownMediaConnected)
        }
        if reporter.mediaConnected(memberCount: memberCount) {
            recordPickupStage(.connected)
        }
    }
    
    func recordPickupStage(_ stage: ElementCallPickupStage) {
        let timing = ElementCallPickupTiming(stage: stage, elapsed: pickupStopwatch?() ?? .zero)
        log(.info, "pickup stage \(stage.stageKey) at \(timing.elapsedMilliseconds) ms")
        onPickupStage?(timing)
    }
    
    /// Overlaps room seeding with audio configuration and CallKit claiming while keeping membership
    /// strictly after claim. Any room that resolves after cancellation is shut down immediately.
    func openRoomWhileClaimingSystemCall(for callData: ElementCallData,
                                         room: any ElementCallRoomContextProtocol,
                                         format: MatrixRTCMembershipFormat,
                                         generation: UUID) async -> MatrixRTCRoom? {
        let joiningRoom = lobbyRoomForJoin
        lobbyRoomForJoin = nil
        let handedOverRoom = (joiningRoom as? MatrixRTCRoom).flatMap { lobbyRoomFormat == format ? $0 : nil }
        let roomTask: Task<MatrixRTCRoom, any Error>? = if handedOverRoom != nil {
            nil
        } else {
            Task { [rtcClient, roomID = room.roomID] in
                await joiningRoom?.shutdown()
                try Task.checkCancellation()
                return try await rtcClient.room(roomID: roomID, format: format)
            }
        }
        if roomTask != nil {
            recordPickupStage(.roomSeedingStarted)
        }
        await withTaskCancellationHandler {
            await claimSystemCall(for: callData, room: room, generation: generation)
        } onCancel: {
            roomTask?.cancel()
        }
        guard isCurrentCall(generation) else {
            if let roomTask {
                roomTask.cancel()
                Task {
                    if let late = try? await roomTask.value {
                        await late.shutdown()
                    }
                }
            } else {
                await handedOverRoom?.shutdown()
            }
            return nil
        }
        let rtcRoom: MatrixRTCRoom
        do {
            if let handedOverRoom {
                rtcRoom = handedOverRoom
            } else if let roomTask {
                rtcRoom = try await withTaskCancellationHandler {
                    try await roomTask.value
                } onCancel: {
                    roomTask.cancel()
                }
            } else {
                return nil
            }
        } catch {
            guard isCurrentCall(generation) else {
                log(.info, "join of \(room.roomID) was cancelled, ignoring: \(error)")
                return nil
            }
            failJoin(.other(style.strings.callPreparationFailed), "Could not open the room: \(error)",
                     reporting: .failed(.other, .homeserver, .unknown), generation: generation)
            return nil
        }
        guard isCurrentCall(generation) else {
            await rtcRoom.shutdown()
            return nil
        }
        return rtcRoom
    }
}
