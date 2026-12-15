//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation

/// One budget per device. A queued retry belongs to exactly one interruption and one request.
nonisolated struct MediaRestart: Sendable {
    struct Ticket: Equatable, Sendable {
        let delayMilliseconds: Int
        fileprivate let id = UUID()
    }
    
    private static let delays = [300, 900, 1800]
    private var attempts = 0
    private(set) var pending: Ticket?
    private(set) var state: MatrixRTCMediaRecoveryState
    
    init(state: MatrixRTCMediaRecoveryState = .ready) {
        self.state = state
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
        return true
    }
}
