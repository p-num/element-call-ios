//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation

public nonisolated enum MatrixRTCEventTypes {
    /// MSC4143 membership, spec and unstable spellings.
    public static let member = ["m.rtc.member", "org.matrix.msc4143.rtc.member"]
    /// The pre-MSC4354 Element Call membership room state.
    public static let legacyStateMember = "org.matrix.msc3401.call.member"
    /// MSC4143 slots, spec and unstable spellings.
    public static let slot = ["m.rtc.slot", "org.matrix.msc4143.rtc.slot"]
    /// MSC4143 media key to-device type, spec and unstable spellings.
    public static let encryptionKeys = ["m.rtc.encryption_key", "org.matrix.msc4143.rtc.encryption_key"]
    /// Element Call's own media key dialect (a `keys` array), sent *instead of* the spec type.
    public static let legacyEncryptionKey = "io.element.call.encryption_keys"
    /// Element Call's reaction and raised hand, and the spec annotation it also reads.
    public static let reactions = ["io.element.call.reaction", "m.reaction"]
    /// MSC4310 decline of a ring, spec and unstable spellings.
    public static let decline = ["m.rtc.decline", "org.matrix.msc4310.rtc.decline"]
    public static let redaction = "m.room.redaction"
}

public nonisolated enum MatrixRTCStreamKind: Sendable, Hashable {
    case microphone, camera, screenShare, screenShareAudio, data
}

/// What identifies a tile: a member, and whether this is them or a screen they are sharing.
///
/// The member alone was the identity for as long as a member could only be one tile. A member
/// publishing a camera *and* a screen share is two tiles now, drawn at once and ranked separately,
/// so the member alone names a person rather than a tile — and a `Set` keyed on one silently keeps
/// one of the two, which is the failure this type exists to make unrepresentable.
///
/// It is deliberately one type for a tile and the video stream it draws. The bindings have always
/// addressed a stream by exactly this pair — `videoStream(memberId:kind:)`,
/// `setConstraints(memberId:kind:)` — and this layer has always had a private struct for it; they
/// simply never shared a name. Giving them one is what lets the stage hand back something the media
/// layer can act on without having to guess the kind. What it never names is a microphone: a stream
/// that is not a tile is a ``MatrixRTCStreamRef``, the same pair without the "renderable" in it.
public nonisolated struct MatrixRTCTileID: Sendable, Hashable {
    public let memberID: String
    public let kind: MatrixRTCTileKind
    
    public init(memberID: String, kind: MatrixRTCTileKind = .person) {
        self.memberID = memberID
        self.kind = kind
    }
}

/// What a tile is: a person, or a screen they are sharing.
///
/// Not a ``MatrixRTCStreamKind``. A person tile draws the member's camera and carries their
/// microphone state; a share tile draws the screen. Which stream a tile draws is ``videoStreamKind``,
/// so nothing guesses it — and a microphone can never be spelled as a tile.
public nonisolated enum MatrixRTCTileKind: Sendable, Hashable {
    case person, screenShare
    
    /// The stream this kind of tile draws: what the media plane is addressed by.
    public var videoStreamKind: MatrixRTCStreamKind {
        switch self {
        case .person: .camera
        case .screenShare: .screenShare
        }
    }
}

/// One of a member's streams, of any kind: what per-stream statistics are keyed by.
///
/// Not a ``MatrixRTCTileID``, on purpose: a tile is a *renderable* stream, camera or screen share,
/// and this can name a microphone. Build one from a tile with its member and kind.
public nonisolated struct MatrixRTCStreamRef: Sendable, Hashable {
    public let memberID: String
    public let kind: MatrixRTCStreamKind
    
    public init(memberID: String, kind: MatrixRTCStreamKind) {
        self.memberID = memberID
        self.kind = kind
    }
    
    /// The stream a tile draws.
    public init(_ tile: MatrixRTCTileID) {
        self.init(memberID: tile.memberID, kind: tile.kind.videoStreamKind)
    }
    
    /// The tile this stream is drawn on, if it is one: a camera is a person's tile, a screen share
    /// its own. A microphone is nobody's tile.
    public var tileID: MatrixRTCTileID? {
        switch kind {
        case .camera: MatrixRTCTileID(memberID: memberID, kind: .person)
        case .screenShare: MatrixRTCTileID(memberID: memberID, kind: .screenShare)
        default: nil
        }
    }
}

/// How the membership is published, fixed when the room is opened.
public nonisolated enum MatrixRTCMembershipFormat: String, Sendable, CaseIterable, Codable {
    /// MSC4143 as it stands: the membership as an MSC4354 sticky event.
    case msc
    /// `org.matrix.msc3401.call.member` room state and delayed state events; what Element Web speaks today.
    case roomState
}

/// The codec video is published with (043 R15). What the device can encode is
/// ``MatrixRTCClient/supportedVideoCodecs()``; a codec it cannot is published as ``auto``.
public nonisolated enum MatrixRTCVideoCodec: String, Sendable, CaseIterable, Codable {
    /// The transport's default, ``autoCodec``.
    case auto
    case vp8
    case h264
    case vp9
    case av1
    
    /// What ``auto`` publishes: the core maps it to LiveKit's default, VP8
    /// (`matrix-rtc-livekit/src/video_encoding.rs`, `video_publish_options`). The FFI documents it
    /// but exposes no value, so it is stated here, once, and named in the picker (043 R15a).
    public static let autoCodec: MatrixRTCVideoCodec = .vp8
}

public nonisolated enum MatrixRTCCallIntent: String, Sendable {
    case audio, video
}

/// What a join is, fixed at the join. There is no default: a host that forgot to say DM would place
/// a group call nobody's phone rings for.
public nonisolated enum MatrixRTCCallKind: Sendable, Hashable {
    /// Never rings. With an intent, we are starting the call and the room is told with a visual
    /// notification.
    case group(notify: MatrixRTCCallIntent?)
    /// The core rings the callee, follows the call and ends it, reporting all of it through
    /// ``MatrixRTCCall/status``. With an intent, the user chose to call; without one, they are
    /// answering a ring or joining a call in progress.
    case direct(ring: MatrixRTCCallIntent?)
}

public nonisolated struct MatrixRTCLeaveReason: Sendable, Hashable {
    public let code: String
    public let reason: String?
    
    public init(code: String, reason: String? = nil) {
        self.code = code
        self.reason = reason
    }
}

/// The core's evidence for one actual join, not a media connection or a membership event refresh.
/// Keep this typed until the host derives its participation digest; these values are not analytics
/// properties and must not be forwarded as raw identifiers or timestamps.
public nonisolated enum MatrixRTCParticipationGeneration: Sendable, Hashable {
    /// The member ID is fresh for this join and stable across refreshes.
    case perJoinMemberID
    /// A stable, random generation carried by one legacy join and its refreshes.
    case legacyJoinID(String)
    /// Legacy member IDs can be reused; the exact unsigned creation timestamp separates joins.
    case legacy(createdTimestampMilliseconds: UInt64)
    /// Neither supported generation is known. The host must keep correlation unbound.
    case unavailable
}

public nonisolated struct MatrixRTCMembership: Sendable, Hashable, Identifiable {
    public let memberID: String
    public let userID: String
    public let deviceID: String?
    public let application: String?
    public let participationGeneration: MatrixRTCParticipationGeneration
    
    init(memberID: String, userID: String, deviceID: String?, application: String?,
         participationGeneration: MatrixRTCParticipationGeneration = .unavailable) {
        self.memberID = memberID
        self.userID = userID
        self.deviceID = deviceID
        self.application = application
        self.participationGeneration = participationGeneration
    }
    
    /// Roster identity only. A legacy device can reuse it on a later join; correlation must also
    /// include ``participationGeneration``, the call's room and slot, and this membership's sender.
    public var id: String {
        memberID
    }
}

public nonisolated struct MatrixRTCStreamState: Sendable, Hashable {
    public let kind: MatrixRTCStreamKind
    public let isMuted: Bool
    
    public init(kind: MatrixRTCStreamKind, isMuted: Bool) {
        self.kind = kind
        self.isMuted = isMuted
    }
}

/// Whether the connection carrying a member's media is up.
///
/// On our own tile it is our own SFU. Never given up on for a remote member: a member who stays
/// ``reconnecting`` for minutes is still being tried, and the call goes on around them.
public nonisolated enum MatrixRTCConnectionState: Sendable, Hashable {
    /// Our own SFU only, until it is first up: the start of a call, not an interruption (034 C11).
    case connecting
    case connected
    /// Lost after it was up.
    case reconnecting
    /// No transport can serve what the member advertises.
    case unreachable
}

/// Why a member's media does not decrypt (034 C6). The core holds ``missingKey`` and ``badKey`` back
/// until frames have failed for its key grace without a break, so a key rotation never shows.
public nonisolated enum MatrixRTCUnableToDecrypt: Sendable, Hashable {
    /// Their key has not reached us.
    case missingKey
    /// We hold a key for their frames and it does not decrypt them.
    case badKey
    /// They declared their media unencrypted, in an encrypted call. The core refuses it, so there is
    /// never a stream for it, and says so at once.
    case notEncrypted
}

/// The transport's view of a member; differs legitimately from the membership projection.
public nonisolated struct MatrixRTCParticipant: Sendable, Hashable, Identifiable {
    public let memberID: String
    public let userID: String
    public let deviceID: String?
    public let isLocal: Bool
    public let connection: MatrixRTCConnectionState
    public let unableToDecrypt: MatrixRTCUnableToDecrypt?
    public let streams: [MatrixRTCStreamState]
    public let handRaisedAt: Date?
    
    public init(memberID: String,
                userID: String,
                deviceID: String?,
                isLocal: Bool,
                connection: MatrixRTCConnectionState = .connected,
                unableToDecrypt: MatrixRTCUnableToDecrypt? = nil,
                streams: [MatrixRTCStreamState],
                handRaisedAt: Date?) {
        self.memberID = memberID
        self.userID = userID
        self.deviceID = deviceID
        self.isLocal = isLocal
        self.connection = connection
        self.unableToDecrypt = unableToDecrypt
        self.streams = streams
        self.handRaisedAt = handRaisedAt
    }
    
    public var id: String {
        memberID
    }
    
    public func stream(_ kind: MatrixRTCStreamKind) -> MatrixRTCStreamState? {
        streams.first { $0.kind == kind }
    }
    
    public func isPublishing(_ kind: MatrixRTCStreamKind) -> Bool {
        stream(kind).map { !$0.isMuted } ?? false
    }
}

/// One renderable stream of one membership, as the model ranked it.
///
/// A tile rather than a participant, and the difference is the point: a member publishing a camera
/// and a screen share is **two** tiles, drawn at the same time and ranked separately. The model
/// derives these from the roster, orders them, and damps the order; the app renders them in the
/// order given. Re-sorting here would fight damping the model has already applied, at a different
/// period, and make the strip twitch on every word.
public nonisolated struct MatrixRTCTile: Sendable, Hashable, Identifiable {
    public let id: MatrixRTCTileID
    public let userID: String
    public let deviceID: String?
    /// Ourselves. Not the model's — our own tile arrives on its own surface and is never in the
    /// ranked list — but the layout needs it, because the thumbnail and "You" are facts about
    /// *whose* tile this is rather than about the stream.
    public let isLocal: Bool
    /// The model marks the tile worth the largest slot: a screen share today, a pin later. It does
    /// **not** choose a spotlight — what a UI does with its largest slot stays the UI's business.
    public let isHero: Bool
    /// This tile's own stream is present and unmuted. Collapses "no camera" and "camera paused",
    /// because both draw an avatar. On a share tile it is the share.
    public let hasVideo: Bool
    /// The *member's* microphone is absent or muted — what a mute icon means. Named for its subject
    /// because a tile is itself a stream that can be muted, and that state is ``hasVideo``.
    public let isMicrophoneMuted: Bool
    public let isSpeaking: Bool
    public let handRaisedAt: Date?
    /// The hand's place in the queue, 1 for the earliest still up, counted by the core over everyone
    /// in the call rather than over the tiles in the window, so every client shows the same number
    /// (009 R6). Never recomputed from ``handRaisedAt``.
    public let handRaisedPosition: Int?
    /// Whether the connection carrying this tile's media is up. **``hasVideo`` does not follow it**:
    /// the core keeps that true through an outage because it also ranks the tiles and drives the
    /// release of subscriptions, so a renderer gated on ``hasVideo`` alone would hold the last frame
    /// of somebody who is no longer arriving.
    public let connection: MatrixRTCConnectionState
    /// Why this tile's media does not decrypt, once it has failed for the core's key grace; nil
    /// while it decrypts. Always nil on our own tile, which is local capture.
    public let unableToDecrypt: MatrixRTCUnableToDecrypt?
    package internal(set) var peerInterruption: MatrixRTCPeerInterruption?
    
    public var memberID: String {
        id.memberID
    }
    
    public var kind: MatrixRTCTileKind {
        id.kind
    }
    
    public var isScreenShare: Bool {
        id.kind == .screenShare
    }
    
    public init(id: MatrixRTCTileID,
                userID: String,
                deviceID: String? = nil,
                isLocal: Bool = false,
                isHero: Bool = false,
                hasVideo: Bool = false,
                isMicrophoneMuted: Bool = false,
                isSpeaking: Bool = false,
                handRaisedAt: Date? = nil,
                handRaisedPosition: Int? = nil,
                connection: MatrixRTCConnectionState = .connected,
                unableToDecrypt: MatrixRTCUnableToDecrypt? = nil) {
        self.id = id
        self.userID = userID
        self.deviceID = deviceID
        self.isLocal = isLocal
        self.isHero = isHero
        self.hasVideo = hasVideo
        self.isMicrophoneMuted = isMicrophoneMuted
        self.isSpeaking = isSpeaking
        self.handRaisedAt = handRaisedAt
        self.handRaisedPosition = handRaisedPosition
        self.connection = connection
        self.unableToDecrypt = unableToDecrypt
    }
}

/// A tile's place in the ranking: what it is, whose it is, and whether it is a hero — and nothing
/// about what the member is doing.
///
/// One of these exists for **every** tile in the call, always — the order is never truncated — so
/// the set a UI is *not* drawing is computable from it, which is what drives releasing subscriptions.
/// Detail covers the declared window and the person named by a call-wide interruption notice.
/// A tile without detail still has ``userID``, which resolves its name and avatar.
public nonisolated struct MatrixRTCTileRef: Sendable, Hashable {
    public let id: MatrixRTCTileID
    public let userID: String
    public let isHero: Bool
    
    public init(id: MatrixRTCTileID, userID: String, isHero: Bool = false) {
        self.id = id
        self.userID = userID
        self.isHero = isHero
    }
}

/// The model's ranking, and the detail we asked for.
public nonisolated struct MatrixRTCTileRoster: Sendable, Equatable {
    /// Every tile in the call, in rank order: hero, then hand raised earliest first, then speaking,
    /// then video, then join time. **Render in this order. Never re-sort it.**
    public let order: [MatrixRTCTileRef]
    /// Joined to ``order`` **by identity, never by index**. A dictionary rather than an array for
    /// exactly that reason: the two are the same length only while the detail window is the default
    /// one, and joining by position is a silent wrong answer rather than a crash the day it is not.
    public let detail: [MatrixRTCTileID: MatrixRTCTile]
    /// The first interrupted peer in membership order when several have interrupted media.
    package internal(set) var interruptionNoticeMemberID: String?
    
    public init(order: [MatrixRTCTileRef], detail: [MatrixRTCTileID: MatrixRTCTile]) {
        self.order = order
        self.detail = detail
    }
    
    /// Every tile in the order, with detail for all of them. What the default window produces, and
    /// the shape a test or a fixture wants.
    public init(_ tiles: [MatrixRTCTile]) {
        self.init(order: tiles.map { MatrixRTCTileRef(id: $0.id, userID: $0.userID, isHero: $0.isHero) },
                  detail: Dictionary(uniqueKeysWithValues: tiles.map { ($0.id, $0) }))
    }
    
    public static let empty = MatrixRTCTileRoster(order: [], detail: [:])
    
    public subscript(id: MatrixRTCTileID) -> MatrixRTCTile? {
        detail[id]
    }
    
    /// The ranked tiles we hold detail for, in order. The accessor a renderer should use: when the
    /// window narrows this shortens rather than producing half-built tiles.
    public var ranked: [MatrixRTCTile] {
        order.compactMap { detail[$0.id] }
    }
}

/// What a consumer asks the model for full records of: a rank range over the remote order, plus
/// the tiles it draws out of rank order (002 contract C12). Everything else arrives as a
/// reference, which is enough to draw a name and an avatar. The default, detail for everything,
/// costs the whole call on every update at two hundred participants.
public nonisolated struct MatrixRTCDetailWindow: Sendable, Equatable {
    /// Half-open, over ``MatrixRTCTileRoster/order``. Clamped by the core; asking past the end is
    /// not an error.
    public var ranks: Range<Int>
    /// Included wherever they rank: the spotlight, a fullscreen tile, the Picture in Picture tile.
    /// Identities not in the call are ignored, not errors.
    public var also: Set<MatrixRTCTileID>
    
    public init(ranks: Range<Int>, also: Set<MatrixRTCTileID> = []) {
        self.ranks = ranks
        self.also = also
    }
    
    public static let none = MatrixRTCDetailWindow(ranks: 0..<0)
}

/// What is true of *us*, beside the roster rather than in it, and changing when we act rather than
/// when the call moves.
public nonisolated struct MatrixRTCLocalState: Sendable, Equatable {
    /// Our own tile. Never in the ranked list, and never a hero.
    public let tile: MatrixRTCTile
    /// Derived from publication state — the stream up *and* unmuted — never from what we asked for,
    /// so it goes false however the share ended.
    public let isScreenSharing: Bool
    
    public init(tile: MatrixRTCTile, isScreenSharing: Bool) {
        self.tile = tile
        self.isScreenSharing = isScreenSharing
    }
}

public nonisolated enum MatrixRTCFrameEncryptionState: Sendable, Hashable {
    case ok, missingKey, decryptionFailed, encryptionFailed, internalError
}

/// Whether our homeserver answers, as the core sees it from its own sends and from the host's
/// connectivity report (034 C3, C4). One for the whole account: one homeserver serves every room.
/// Media does not depend on it, so a call goes on while it is unreachable, with what needs the
/// homeserver — a hand, a reaction, a newcomer's keys — waiting for it.
public nonisolated enum MatrixRTCSignallingHealth: Sendable, Hashable {
    case reachable
    /// `since` is when it stopped answering, and holds until it answers again.
    case unreachable(since: Date)
    
    public var isReachable: Bool {
        self == .reachable
    }
}

/// Everything interrupting the call, each cause in its own field, so clearing one never clears
/// another (034 C5, R38). The core names causes, never what to show for them: grouping them into
/// what the user is told is the UI's.
///
/// The lists hold member IDs, except ``unmappable``, which holds identities the media transport
/// knows and the membership does not, so there is no member to name.
public nonisolated struct MatrixRTCInterruptions: Sendable, Hashable {
    /// A copy of the client's signalling health; read that before media exists.
    public var signalling: MatrixRTCSignallingHealth
    /// The others have dropped our membership while our sends fail. Our media is paused at the
    /// transport meanwhile, and nothing on our own tile moves.
    public var isOwnMembershipLapsed: Bool
    /// Our own SFU; authoritative from the first value, before our own tile exists.
    public var ownMedia: MatrixRTCConnectionState
    public var membersReconnecting: [String]
    public var membersUnreachable: [String]
    /// Members whose tiles have ``MatrixRTCTile/unableToDecrypt``, for the same reason.
    public var unableToDecrypt: [String]
    public var unmappable: [String]
    
    public init(signalling: MatrixRTCSignallingHealth = .reachable,
                isOwnMembershipLapsed: Bool = false,
                ownMedia: MatrixRTCConnectionState = .connected,
                membersReconnecting: [String] = [],
                membersUnreachable: [String] = [],
                unableToDecrypt: [String] = [],
                unmappable: [String] = []) {
        self.signalling = signalling
        self.isOwnMembershipLapsed = isOwnMembershipLapsed
        self.ownMedia = ownMedia
        self.membersReconnecting = membersReconnecting
        self.membersUnreachable = membersUnreachable
        self.unableToDecrypt = unableToDecrypt
        self.unmappable = unmappable
    }
    
    public static let none = MatrixRTCInterruptions()
}

/// Where a joined call is, from the core: it combines our media with whether anybody is there to
/// talk to, which neither side knows alone. Our media is up seconds before a DM's callee answers.
public nonisolated enum MatrixRTCCallStatus: Sendable, Hashable {
    /// Our media is not up yet, and there is somebody to talk to.
    case connecting
    /// A DM call waiting for `callee`, the user ID it rings, while our own media gets going.
    case calling(callee: String, ring: MatrixRTCRingPhase, media: MatrixRTCMediaPhase)
    /// Media up and somebody to talk to. `since` is the zero of the call's duration and the moment
    /// the system call connected; it holds through a reconnect.
    case connected(since: Date, isDegraded: Bool)
    /// Final. Every reason but ``MatrixRTCEndReason/left`` is a leave the core already made.
    case ended(MatrixRTCEndReason)
    
    public var isDegraded: Bool {
        switch self {
        case .calling(_, _, .connected(isDegraded: true)), .connected(_, isDegraded: true): true
        default: false
        }
    }
}

public nonisolated enum MatrixRTCRingPhase: Sendable, Hashable {
    /// Being sent: we are calling, without a ringback yet.
    case sending
    /// Out, and the callee's phone rings until `sentAt + lifetime`.
    case ringing(eventID: String, sentAt: Date, lifetime: Duration)
}

public nonisolated enum MatrixRTCMediaPhase: Sendable, Hashable {
    case connecting
    case connected(isDegraded: Bool)
}

public nonisolated enum MatrixRTCEndReason: Sendable, Hashable {
    /// We left, or the room was closed.
    case left
    /// The callee declined our ring.
    case declined
    /// Nobody answered before the ring ran out.
    case unanswered
    /// The ring could not be sent in time.
    case ringNotSent
    /// Everyone else left a DM call.
    case othersLeft
    /// A DM call joined without a ring had nobody in it.
    case empty
    /// The slot the call was in was closed by a room administrator; the core left on its own.
    case slotClosed
    /// Our own SFU could not be kept, and the core left on its own. `message` is for the logs,
    /// never for the screen: what the user is told comes from `reason`.
    case connectionClosed(reason: MatrixRTCConnectionLossReason, message: String)
}

/// Why the core gave up on our own SFU.
public nonisolated enum MatrixRTCConnectionLossReason: Sendable, Hashable {
    /// Lost, and not back within the reconnect budget.
    case budget
    /// The SFU or its token service refused us. Never retried.
    case refused
    /// Never established within the budget from the connect request.
    case neverConnected
    /// Our homeserver has no MSC4195 `get_token`, so no SFU token can be had. Never retried.
    case tokenEndpointUnsupported
}

public nonisolated enum MatrixRTCCallEvent: Sendable, Hashable {
    /// Someone joined while we were in the call: one per device, never the members already there
    /// when we arrived. `participantCount` is the call's size after the change, ourselves included.
    case participantJoined(memberID: String, userID: String, participantCount: Int)
    /// Someone left while we were in the call; never as the call ends for us.
    case participantLeft(memberID: String, participantCount: Int)
    case streamStarted(memberID: String, kind: MatrixRTCStreamKind)
    case streamStopped(memberID: String, kind: MatrixRTCStreamKind)
    case streamMuted(memberID: String, kind: MatrixRTCStreamKind)
    case streamUnmuted(memberID: String, kind: MatrixRTCStreamKind)
    case keyImported(memberID: String, keyIndex: UInt8)
    case keyDiscarded(memberID: String, reason: String)
    case frameEncryptionState(memberID: String, state: MatrixRTCFrameEncryptionState)
    case handRaised(memberID: String, raisedAt: Date)
    case handLowered(memberID: String)
    /// `emoji` and `sound` are what Element Call web shows and plays for `name` (037 R9): the core
    /// resolves both, so a mixed call looks and sounds the same on every client.
    case reaction(memberID: String, emoji: String, name: String, sound: String)
    /// This device’s publishing connection, independently of remote transport health.
    case ownMediaConnectionDegraded(Bool)
}

/// What the call does with the reactions it receives (037 R13).
public nonisolated enum MatrixRTCReactionsMode: Sendable, Hashable {
    case off, withoutSound, withSound
}

/// One reaction we can send: an entry of Element Call's catalogue, which is the set and the order
/// every client's picker shows (009 R11). `name` is the interoperable part, what a peer picks a
/// sound by; `emoji` is what it shows.
public nonisolated struct MatrixRTCReactionKind: Identifiable, Sendable, Hashable {
    public let name: String
    public let emoji: String
    
    public var id: String {
        name
    }
    
    public init(name: String, emoji: String) {
        self.name = name
        self.emoji = emoji
    }
}

/// A reaction being shown: published once its spread delay is over, and dropped four seconds after
/// it arrived (037 R1a, R2b).
public nonisolated struct MatrixRTCReaction: Identifiable, Sendable, Hashable {
    /// In order of arrival, per session.
    public let id: UInt64
    public let memberID: String
    public let emoji: String
    /// The sound it played, or would have, by asset name.
    public let sound: String
    /// How long it waited before showing, out of its four seconds.
    public let spread: Duration
    
    /// Visible for three seconds and gone by four, both counted from arrival rather than from
    /// showing, so the spread shortens a reaction rather than lengthening it (037 R1a, R2b).
    public static let visibleFor: Duration = .seconds(3)
    public static let lifetime: Duration = .seconds(4)
    
    public init(id: UInt64, memberID: String, emoji: String, sound: String, spread: Duration) {
        self.id = id
        self.memberID = memberID
        self.emoji = emoji
        self.sound = sound
        self.spread = spread
    }
}

/// Cumulative receive counters for one stream; sample twice and diff.
public nonisolated struct MatrixRTCReceiveStats: Sendable, Hashable {
    public let packetsReceived: UInt64
    public let packetsLost: Int64
    public let bytesReceived: UInt64
    public let jitter: Double
    public let framesDecoded: UInt64
    public let framesDropped: UInt64
    public let totalSamplesReceived: UInt64
    public let concealedSamples: UInt64
    /// The codec being decoded, as a MIME type (`video/VP9`, `audio/opus`); nil until a report names one.
    public let codec: String?
    
    /// Concealment rising in step with samples received means the silence being played is fabricated.
    public var concealedFraction: Float? {
        totalSamplesReceived > 0 ? Float(concealedSamples) / Float(totalSamplesReceived) : nil
    }
}

public nonisolated struct MatrixRTCAudioLevel: Sendable, Hashable {
    /// RMS of the decoded (or captured) PCM, 0...1.
    public let level: Float
    public let frameCount: UInt64
    /// Playback under-runs reported by the audio device, when known.
    public let underrunCount: Int?
}

/// What is arriving (or being captured) on a video stream: upright size and measured frame rate.
public nonisolated struct MatrixRTCVideoInfo: Sendable, Hashable {
    public let width: Int
    public let height: Int
    public let framesPerSecond: Int
    
    public var aspect: CGFloat {
        CGFloat(width) / CGFloat(max(1, height))
    }
    
    public init(width: Int, height: Int, framesPerSecond: Int) {
        self.width = width
        self.height = height
        self.framesPerSecond = framesPerSecond
    }
}

/// What a tile actually draws, so the SFU sends only the layer that fits.
public nonisolated struct MatrixRTCVideoConstraints: Sendable, Hashable {
    /// Whether we are subscribed at all. The core draws a firm line between the two ways of not
    /// wanting a picture, and so do we: `isVisible == false` pauses a stream that is about to come
    /// back, and resumes instantly; `isEnabled == false` releases it as fully as the transport
    /// allows, which is the only one that stops a big call from holding a subscription per member.
    /// Pausing something that will not be looked at again for minutes wastes a subscription;
    /// releasing something a swipe is about to reveal costs a visible re-negotiation.
    public let isEnabled: Bool
    public let isVisible: Bool
    /// The drawn size in pixels, nil to let the SFU pick.
    public let pixelSize: CGSize?
    
    public init(isEnabled: Bool = true, isVisible: Bool, pixelSize: CGSize?) {
        self.isEnabled = isEnabled
        self.isVisible = isVisible
        self.pixelSize = pixelSize
    }
}

public nonisolated enum MatrixRTCError: Error, Sendable {
    /// The room did not become ready: some feed of the host's backend never delivered.
    case roomNotReady(roomID: String)
    /// The join was refused because the room's slot for calls is closed.
    case slotClosed(String)
    /// The homeserver did not let the join complete within the core's budget for it.
    case joinTimedOut
    /// The homeserver refused the join for good; `errorCode` is its Matrix `errcode` when it gave one.
    case joinRefused(errorCode: String?, reason: String)
    /// The homeserver advertises no LiveKit transport of the room's format, so there is no media
    /// server to publish on. `transportType` is the format's, for the logs.
    case noLiveKitTransport(transportType: String)
    /// Our homeserver has no MSC4195 `get_token`, so no media token can be had.
    case tokenEndpointUnsupported
    case ffi(String)
    case media(String)
}
