//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

/// A self-managed call's audio ownership, reserved before the first actor hop.
public nonisolated struct CallAudioSessionGeneration: Sendable {
    @MainActor private static var lastIssued: UInt64 = 0
    let value: UInt64
    
    @MainActor public init() {
        Self.lastIssued += 1
        value = Self.lastIssued
    }
}
