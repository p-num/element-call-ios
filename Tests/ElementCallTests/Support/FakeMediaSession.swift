//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import MatrixRtc
import Synchronization

/// Records what `MatrixRTCMediaSession` asks of the transport, which is the only place the publish options
/// are observable: everything past this point is Rust.
///
/// `FfiLocalTrack(noPointer:)` is the initialiser uniffi provides for exactly this -- the object
/// holds no Rust pointer, so it can be handed around but never called into. Nothing does, here: the
/// microphone's drainer only reaches for the track once the ring has frames in it, and no audio
/// engine is running.
final class FakeMediaSession: MediaSessionProtocol, @unchecked Sendable {
    private let state = Mutex(State())
    private let rosters = AsyncStream.makeStream(of: FfiTileRoster.self, bufferingPolicy: .bufferingNewest(1))
    private let events: AsyncStream<FfiCallEvent>
    private let eventsContinuation: AsyncStream<FfiCallEvent>.Continuation
    private let heldPublishKind: FfiStreamKind?
    /// What every publish throws, after it is recorded (044 C6).
    private let publishError: (any Error)?
    
    init(holdingPublish kind: FfiStreamKind? = nil, publishError: (any Error)? = nil) {
        (events, eventsContinuation) = AsyncStream.makeStream()
        heldPublishKind = kind
        self.publishError = publishError
    }
    
    func send(_ event: FfiCallEvent) {
        eventsContinuation.yield(event)
    }
    
    private struct State {
        var roster = FfiTileRoster(order: [], detail: [])
        var participants: [FfiParticipant] = []
        var participantReads = 0
        var published: [FfiPublishOptions] = []
        var publishedInterruptions: [FfiCallInterruption] = []
        var localMutes: [(kind: FfiStreamKind, muted: Bool)] = []
        var appliedLocalMutes: [(kind: FfiStreamKind, muted: Bool)] = []
        var heldMute: (kind: FfiStreamKind, muted: Bool)?
        var pendingMute: CheckedContinuation<Void, Never>?
        var detailWindows: [(offset: UInt32, len: UInt32, also: [FfiTileId])] = []
        var constraints: [(stream: FfiStreamRef, constraints: FfiMediaConstraints)] = []
        var pendingPublish: CheckedContinuation<Void, Error>?
        var receivesVideo = true
    }
    
    var publishedInterruptions: [FfiCallInterruption] {
        state.withLock { $0.publishedInterruptions }
    }
    
    func setInterruption(kind: FfiCallInterruption) {
        state.withLock { $0.publishedInterruptions.append(kind) }
    }
    
    var published: [FfiPublishOptions] {
        state.withLock { $0.published }
    }
    
    /// Every window the call declared, in order; the core republishes on each, so a repeat is a bug.
    var detailWindows: [(offset: UInt32, len: UInt32, also: [FfiTileId])] {
        state.withLock { $0.detailWindows }
    }
    
    var constraints: [(stream: FfiStreamRef, constraints: FfiMediaConstraints)] {
        state.withLock { $0.constraints }
    }
    
    var localMutes: [(kind: FfiStreamKind, muted: Bool)] {
        state.withLock { $0.localMutes }
    }
    
    var appliedLocalMutes: [(kind: FfiStreamKind, muted: Bool)] {
        state.withLock { $0.appliedLocalMutes }
    }
    
    var hasPendingMute: Bool {
        state.withLock { $0.pendingMute != nil }
    }
    
    func holdNextMute(kind: FfiStreamKind, muted: Bool) {
        state.withLock { $0.heldMute = (kind, muted) }
    }
    
    func answerMute() {
        let pending = state.withLock { state in
            defer { state.pendingMute = nil }
            return state.pendingMute
        }
        pending?.resume()
    }
    
    var hasPendingPublish: Bool {
        state.withLock { $0.pendingPublish != nil }
    }
    
    func answerPublish(failingWith error: Error? = nil) {
        let pending = state.withLock { state in
            defer { state.pendingPublish = nil }
            return state.pendingPublish
        }
        if let error {
            pending?.resume(throwing: error)
        } else {
            pending?.resume()
        }
    }
    
    func publish(options: FfiPublishOptions) async throws -> FfiLocalTrack {
        state.withLock { $0.published.append(options) }
        if options.kind == heldPublishKind {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { $0.pendingPublish = continuation }
            }
        }
        if let publishError {
            throw publishError
        }
        return FfiLocalTrack(noPointer: .init())
    }
    
    func setLocalMuted(kind: FfiStreamKind, muted: Bool) async throws {
        let hold = state.withLock { state in
            state.localMutes.append((kind, muted))
            guard let held = state.heldMute, held.kind == kind, held.muted == muted else { return false }
            state.heldMute = nil
            return true
        }
        if hold {
            await withCheckedContinuation { continuation in
                state.withLock { $0.pendingMute = continuation }
            }
        }
        state.withLock { $0.appliedLocalMutes.append((kind, muted)) }
    }
    
    // MARK: - Inert
    
    func audioStream(memberId: String, kind: FfiStreamKind) -> AudioFrameStream? {
        nil
    }
    
    func disconnect() async throws {
        eventsContinuation.finish()
        rosters.continuation.finish()
    }
    
    func localIdentity() -> String {
        "@fake:example.org"
    }
    
    /// Waits for an explicitly injected event, rather than spinning on an empty queue.
    func nextEvent() async -> FfiCallEvent? {
        var iterator = events.makeAsyncIterator()
        return await iterator.next()
    }
    
    /// Parks like `nextEvent()`, for the same reason.
    func nextLocalState() async -> FfiLocalState? {
        try? await Task.sleep(for: .seconds(3600))
        return nil
    }
    
    /// Parks like `nextEvent()`, for the same reason.
    func nextInterruptions() async -> FfiInterruptions? {
        try? await Task.sleep(for: .seconds(3600))
        return nil
    }
    
    func interruptions() -> FfiInterruptions {
        FfiInterruptions(signalling: .reachable,
                         ownMembershipLapsed: false,
                         ownMedia: .connected,
                         membersReconnecting: [],
                         membersUnreachable: [],
                         unableToDecrypt: [],
                         unmappable: [])
    }
    
    func localState() -> FfiLocalState? {
        nil
    }
    
    func setRankingThreshold(tiles: UInt32) { }
    
    func setReceiveVideo(receive: Bool) {
        state.withLock { $0.receivesVideo = receive }
    }
    
    func receivesVideo() -> Bool {
        state.withLock { $0.receivesVideo }
    }
    
    func setDetailWindow(offset: UInt32, len: UInt32, also: [FfiTileId]) {
        state.withLock { $0.detailWindows.append((offset, len, also)) }
    }
    
    func unverifiedParticipants() -> [String] {
        []
    }
    
    func receiveStats(memberId: String, kind: FfiStreamKind) async -> FfiReceiveStats? {
        nil
    }
    
    func receiveStatsFor(streams: [FfiStreamRef]) async -> [FfiStreamStats] {
        []
    }
    
    func setConstraints(memberId: String, kind: FfiStreamKind, constraints: FfiMediaConstraints) {
        state.withLock { $0.constraints.append((FfiStreamRef(memberId: memberId, kind: kind), constraints)) }
    }
    
    func unpublish(kind: FfiStreamKind) async throws { }
    func videoStream(memberId: String, kind: FfiStreamKind) -> VideoFrameStream? {
        nil
    }
}

extension FakeMediaSession {
    var participantReads: Int {
        state.withLock { $0.participantReads }
    }
    
    func setParticipants(_ participants: [FfiParticipant]) {
        state.withLock { $0.participants = participants }
    }
    
    func participants() -> [FfiParticipant] {
        state.withLock {
            $0.participantReads += 1
            return $0.participants
        }
    }
    
    func sendRoster(_ tiles: [FfiCallTile]) {
        let order = tiles.map { FfiTileRef(id: .init(memberId: $0.memberId, kind: $0.kind), userId: $0.userId, hero: $0.hero) }
        let next = FfiTileRoster(order: order, detail: tiles)
        state.withLock { $0.roster = next }
        rosters.continuation.yield(next)
    }
    
    func nextRoster() async -> FfiTileRoster? {
        var iterator = rosters.stream.makeAsyncIterator()
        return await iterator.next()
    }
    
    func roster() -> FfiTileRoster {
        state.withLock { $0.roster }
    }
}
