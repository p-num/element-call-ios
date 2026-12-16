//
// Copyright 2026 Letro.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import ElementCallHost

nonisolated struct ElementCallInterruptionNotice {
    let name: String?
    let status: String
    
    var message: String {
        guard let name else { return status }
        return LetroL10n.peerInterruption("\u{2068}\(name)\u{2069}", status)
    }
}

extension ElementCallScreenViewState {
    var interruptionNotice: ElementCallInterruptionNotice? {
        guard connection == .connected, !isOwnMediaReconnecting else { return nil }
        for tile in tiles where !tile.isLocal && !tile.isScreenShare {
            if let interruptionNoticeMemberID, tile.memberID != interruptionNoticeMemberID {
                continue
            }
            guard let status = tile.peerInterruptionLabel else { continue }
            // A tile without a profile displays its Matrix ID. Announce only a real name.
            let name = tile.displayName.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return ElementCallInterruptionNotice(name: name.isEmpty || name == tile.userID ? nil : name, status: status)
        }
        return captureInterruption.map { ElementCallInterruptionNotice(name: nil, status: $0) }
    }
}
