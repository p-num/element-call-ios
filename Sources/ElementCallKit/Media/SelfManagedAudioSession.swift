//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

// The audio session is process-wide. A controller's own call ID cannot protect
// a second controller, and actor messages may arrive in either order.
actor SelfManagedAudioSession {
    private let setActive: @Sendable (Bool) throws -> Void
    private var generation: UInt64 = 0
    private var isActive = false
    
    init(setActive: @escaping @Sendable (Bool) throws -> Void) {
        self.setActive = setActive
    }
    
    func activate(_ ticket: CallAudioSessionGeneration) throws {
        guard ticket.value > generation else { return }
        generation = ticket.value
        try setActive(true)
        isActive = true
    }
    
    func deactivate(_ ticket: CallAudioSessionGeneration) {
        guard ticket.value >= generation else { return }
        // Retire the ticket even if its activation has not reached the actor.
        generation = ticket.value
        guard isActive else { return }
        try? setActive(false)
        isActive = false
    }
}
