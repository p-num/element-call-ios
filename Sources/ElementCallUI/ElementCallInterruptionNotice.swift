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
            return ElementCallInterruptionNotice(name: interruptionName(for: tile), status: status)
        }
        return captureInterruption.map { ElementCallInterruptionNotice(name: nil, status: $0) }
    }
    
    private func interruptionName(for tile: ElementCallTile) -> String? {
        let name = Self.normalized(tile.displayName)
        let userID = Self.normalized(tile.userID)
        guard !userID.isEmpty else { return name.isEmpty ? nil : name }
        guard !name.isEmpty, name != userID else { return userID }
        
        // A joiner can change Persian text or an emoji. Ignore it only for duplicate detection.
        let key = Self.comparisonKey(name)
        let ownUserID = tiles.first(where: \.isLocal)?.userID
        let duplicate = tiles.contains { other in
            !other.isScreenShare && other.userID != ownUserID && other.userID != tile.userID
                && Self.comparisonKey(other.displayName) == key
        }
        return duplicate ? "\(name) (\(userID))" : name
    }
    
    private static func normalized(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter { !$0.properties.isBidiControl }
        guard scalars.contains(where: { !$0.properties.isDefaultIgnorableCodePoint && !$0.properties.isWhitespace }) else { return "" }
        return String(String.UnicodeScalarView(scalars)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    
    private static func comparisonKey(_ text: String) -> String {
        let visible = text.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint }
        return String(String.UnicodeScalarView(visible)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
