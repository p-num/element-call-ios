//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation

/// One budget per device. A queued retry belongs to exactly one interruption and one request.
nonisolated struct MediaRestart: Sendable {
    enum Source: Sendable {
        case microphone, camera
    }
    
    struct Ticket: Equatable, Sendable {
        let delayMilliseconds: Int
        fileprivate let id = UUID()
    }
    
    private static let delays = [300, 900, 1800]
    private var attempt = UUID()
    private var attempts = 0
    private(set) var pending: Ticket?
    private(set) var state: MatrixRTCMediaRecoveryState
    
    init(state: MatrixRTCMediaRecoveryState = .ready) {
        self.state = state
    }
    
    // Starting an engine or opening a camera is not evidence that it can deliver a frame.
    var frameAttempt: UUID? {
        state == .recovering && pending == nil ? attempt : nil
    }
    
    @discardableResult
    mutating func confirmFrame(_ captured: UUID) -> Bool {
        guard frameAttempt == captured else { return false }
        self = MediaRestart()
        return true
    }
    
    mutating func beginRetry() {
        if state == .unavailable {
            self = MediaRestart(state: .recovering)
        }
    }
    
    mutating func schedule() -> Ticket? {
        guard pending == nil else { return nil }
        guard attempts < Self.delays.count else {
            state = .unavailable
            return nil
        }
        state = .recovering
        let ticket = Ticket(delayMilliseconds: Self.delays[attempts])
        attempts += 1
        pending = ticket
        return ticket
    }
    
    mutating func stopRetrying() {
        if state == .recovering, pending == nil {
            state = .unavailable
        }
    }
    
    mutating func claim(_ ticket: Ticket) -> Bool {
        guard pending == ticket else { return false }
        pending = nil
        attempt = ticket.id
        return true
    }
}
