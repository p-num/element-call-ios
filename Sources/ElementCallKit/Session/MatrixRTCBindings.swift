//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import MatrixRtc

/// Keep the shipped Letro RTC 0.5 bindings as the default. Define MATRIX_RTC_0_6 only when
/// compiling against the matching 0.6 bindings with peer interruption support.
package nonisolated enum MatrixRTCBindings {
    #if MATRIX_RTC_0_6
    package static let supportsLiveKitGetToken = true
    #else
    package static let supportsLiveKitGetToken = false
    #endif
    
    static func mediaConfig(sfuFallback: Bool, allowsLiveKitGetToken: Bool) -> MediaSessionConfig {
        #if MATRIX_RTC_0_6
        MediaSessionConfig(sfuFallback: sfuFallback, allowLivekitGetToken: allowsLiveKitGetToken)
        #else
        MediaSessionConfig(sfuFallback: sfuFallback)
        #endif
    }
    
    static func constraints(enabled: Bool, visible: Bool, detail: FfiVideoDetail) -> FfiMediaConstraints {
        #if MATRIX_RTC_0_6
        FfiMediaConstraints(enabled: enabled, visible: visible, detail: detail)
        #else
        FfiMediaConstraints(enabled: enabled, visible: visible, detail: detail, lowBandwidth: false)
        #endif
    }
    
    static func codec(_ stats: FfiReceiveStats) -> String? {
        #if MATRIX_RTC_0_6
        stats.codec
        #else
        nil
        #endif
    }
}

nonisolated extension FfiRingPhase {
    /// A sent ring still needs the peer's receipt before the host confirms ringing.
    var notification: (eventID: String?, sentAt: UInt64, lifetime: UInt64)? {
        switch self {
        case .sending:
            nil
        #if MATRIX_RTC_0_6
        case .ringing(let eventID, let sentAt, let lifetime):
            (eventID, sentAt, lifetime)
        #else
        case .ringing(let sentAt, let lifetime):
            (nil, sentAt, lifetime)
        #endif
        }
    }
    
    static func scriptedRing(eventID: String, sentAtMs: UInt64, lifetimeMs: UInt64) -> FfiRingPhase {
        #if MATRIX_RTC_0_6
        .ringing(eventId: eventID, sentAtMs: sentAtMs, lifetimeMs: lifetimeMs)
        #else
        .ringing(sentAtMs: sentAtMs, lifetimeMs: lifetimeMs)
        #endif
    }
}
