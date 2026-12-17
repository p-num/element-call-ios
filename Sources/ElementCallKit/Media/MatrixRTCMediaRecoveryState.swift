//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

/// Local capture recovery after the operating system returns a device.
/// A user-disabled source has no recovery to present.
public nonisolated enum MatrixRTCMediaRecoveryState: Sendable, Equatable {
    case ready, recovering, unavailable
}
