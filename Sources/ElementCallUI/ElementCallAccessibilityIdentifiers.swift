//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import ElementCallHost
import ElementCallKit
import Foundation

/// Accessibility identifiers for the call UI.
///
/// **These are public API.** An external interop test rig drives real builds of the host app
/// through them, so a rename is a breaking change for something outside this repository. Add
/// freely, but do not rename or remove without checking who depends on it.
///
/// Every identifier is prefixed so it cannot collide with a host's own.
public nonisolated enum ElementCallAccessibilityIdentifiers {
    private static let prefix = "elementCall"
    
    // MARK: Controls
    
    public static let hangUp = "\(prefix).hangUp"
    public static let microphone = "\(prefix).microphone"
    public static let camera = "\(prefix).camera"
    public static let audioOutput = "\(prefix).audioOutput"
    public static let screenShare = "\(prefix).screenShare"
    public static let minimize = "\(prefix).minimize"
    /// Leaves the full-screen tile. Spelled out rather than derived from its icon: it borrows the
    /// collapse glyph, and `control(for:)` maps that to `minimize`, which would leave two different
    /// buttons answering to one identifier.
    public static let exitFullscreen = "\(prefix).exitFullscreen"
    /// The top bar's settings menu (043 R1). It was `more` while it drew the overflow glyph, which
    /// now reads as the control bar's More.
    public static let settings = "\(prefix).settings"
    /// What opens the reaction picker: the More sheet's row, or the bar's button when reactions are
    /// the call's only extra action (009 R16).
    public static let reactions = "\(prefix).reactions"
    /// The control bar's `…`, and the sheet it opens of the hand, reactions and screen share. The one
    /// control drawing the overflow glyph since the top bar's menu became `settings`.
    public static let controlsMore = "\(prefix).controlsMore"
    public static let moreSheet = "\(prefix).moreSheet"
    /// The raised-hand banner's Cancel, which lowers our hand.
    public static let lowerHand = "\(prefix).lowerHand"
    /// The picker, and each reaction in it by its catalogue name, which is the same on every client.
    public static let reactionSheet = "\(prefix).reactionSheet"
    public static func reaction(_ kind: MatrixRTCReactionKind) -> String {
        "\(prefix).reaction.\(kind.name)"
    }
    
    /// The settings menu's item, and the sheet it opens with its controls (037 R12, 043 R6, R9). Set
    /// by hand, like the top bar's buttons.
    public static let preferences = "\(prefix).preferences"
    public static let preferencesSheet = "\(prefix).preferencesSheet"
    public static let preferencesClose = "\(prefix).preferences.close"
    public static let preferencesShowReactions = "\(prefix).preferences.showReactions"
    public static let preferencesPlayReactionSounds = "\(prefix).preferences.playReactionSounds"
    public static let preferencesSoundEffectsVolume = "\(prefix).preferences.soundEffectsVolume"
    public static let preferencesVersion = "\(prefix).preferences.version"
    /// The settings menu's developer item, and its sheet's controls (043 R3, R10, R11, R15).
    public static let developerOptions = "\(prefix).developerOptions"
    public static let developerOptionsSheet = "\(prefix).developerOptionsSheet"
    public static let developerOptionsClose = "\(prefix).developerOptions.close"
    public static let developerOptionsTileStats = "\(prefix).developerOptions.tileStats"
    public static let developerOptionsLiveKitGetToken = "\(prefix).developerOptions.liveKitGetToken"
    /// One row per choice, by its stored name, so a test or rig picks a format or a codec by name.
    public static func developerOptionsMembershipFormat(_ format: MatrixRTCMembershipFormat) -> String {
        "\(prefix).developerOptions.membershipFormat.\(format.rawValue)"
    }
    
    public static func developerOptionsVideoCodec(_ codec: MatrixRTCVideoCodec) -> String {
        "\(prefix).developerOptions.videoCodec.\(codec.rawValue)"
    }
    
    /// The hero stack's "1 of 3" pill on the spotlight. Set by hand on the view, like the top bar's
    /// buttons: it does not go through `control(for:)`. The dots under the spotlight have none on
    /// purpose: they are hidden from accessibility, so an identifier there would be a constant that
    /// reaches no element.
    public static let heroIndicator = "\(prefix).heroIndicator"
    /// The arrows on the landscape spotlight's edges, which step the stack there instead of the
    /// portrait dots. Set by hand, like the pill.
    public static let heroPrevious = "\(prefix).heroPrevious"
    public static let heroNext = "\(prefix).heroNext"
    
    // MARK: Structure
    
    public static let stage = "\(prefix).stage"
    public static let minimizedBar = "\(prefix).minimizedBar"
    public static let roomName = "\(prefix).roomName"
    public static let callState = "\(prefix).callState"
    public static let peerInterruption = "\(prefix).peerInterruption"
    /// The service interruptions indicator, and the list it opens (034 R35, R36).
    public static let interruptions = "\(prefix).interruptions"
    public static let interruptionsList = "\(prefix).interruptionsList"
    /// The failure screen's close button (034 R27).
    public static let failureClose = "\(prefix).failureClose"
    /// The failure screen's Open settings, for a refused microphone (042 R7).
    public static let failureOpenSettings = "\(prefix).failureOpenSettings"
    /// The failure screen's Use Room state, for an MSC join that failed (043 R18a).
    public static let failureUseRoomState = "\(prefix).failureUseRoomState"
    
    /// The lobby's leading button, which closes rather than minimizes (045 R20).
    public static let lobbyClose = "\(prefix).lobby.close"
    /// The lobby's Start or Join (045 R21).
    public static let lobbyJoin = "\(prefix).lobby.join"
    /// The lobby's preview, our own camera (045 R8).
    public static let lobbyPreview = "\(prefix).lobby.preview"
    /// The lobby's summary of the call in progress and its count (045 R41).
    public static let lobbySummary = "\(prefix).lobby.summary"
    /// The notice that the call has ended, in the lobby (045 R57).
    public static let lobbyCallEnded = "\(prefix).lobby.callEnded"
    /// Our own tile before the core has reported it, after a lobby (045 C5).
    public static let ownTile = "\(prefix).tile.own"
    
    /// A tile, identified by the member on it **and the stream it draws**.
    ///
    /// This is the break. A member publishing a camera and a screen share is two tiles now, so the
    /// member alone no longer names one. A camera tile keeps the exact string it has always had —
    /// that is what the external rig pins, and it is every case the rig has ever asked about — and a
    /// share carries its stream after a slash. So nothing that worked stops working; there is simply
    /// more on screen than there was, which a rig counting tiles to count people will notice.
    public static func tile(_ id: MatrixRTCTileID) -> String {
        guard id != .ownCamera else { return ownTile }
        return switch id.kind {
        case .person: "\(prefix).tile.\(id.memberID)"
        default: "\(prefix).tile.\(id.memberID)/\(id.kind)"
        }
    }
    
    /// A member's camera tile, by member ID. Kept because it is what an external rig calls, and
    /// because "Bob's tile" has always meant his camera.
    public static func tile(memberID: String) -> String {
        tile(MatrixRTCTileID(memberID: memberID, kind: .person))
    }
    
    /// The control that shows a given icon. Derived rather than hand-written at each call site so a
    /// new control cannot quietly ship without one.
    static func control(for icon: ElementCallIcon) -> String {
        switch icon {
        case .endCall: hangUp
        case .micOn, .micOff: microphone
        case .videoCall, .videoCallOff: camera
        case .volumeOn, .volumeOff, .headphones, .bluetooth: audioOutput
        case .shareScreen: screenShare
        case .collapse: minimize
        case .overflow: controlsMore
        case .settings: settings
        case .preferences: preferences
        case .developerOptions: developerOptions
        case .info: interruptions
        case .chevronRight: "\(prefix).chevronRight"
        case .close: "\(prefix).close"
        case .check: "\(prefix).check"
        case .error: "\(prefix).error"
        case .spinner: "\(prefix).spinner"
        case .keyOff: "\(prefix).keyOff"
        case .switchCamera: "\(prefix).switchCamera"
        case .raisedHand: "\(prefix).raisedHand"
        case .reaction: reactions
        case .userProfile: "\(prefix).userProfile"
        case .voiceCall: "\(prefix).voiceCall"
        }
    }
}
