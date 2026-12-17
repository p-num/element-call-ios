//
// Copyright 2026 Letro.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

/// A participant's explicit report, independent of transport health and mute state.
package nonisolated enum MatrixRTCPeerInterruption: Sendable, Hashable {
    case interrupted, resuming, unavailable
}
