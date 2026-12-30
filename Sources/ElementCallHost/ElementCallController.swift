//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import AVFoundation
import Combine
import ElementCallKit
import Foundation
import MatrixRtc
import Observation
import SwiftUI
import Synchronization

public nonisolated enum ElementCallConnection: Equatable, Sendable {
    case idle
    /// A group call opened on the lobby: our camera preview, the controls and the call's count, and
    /// nothing reaching the room until ``ElementCallController/join()`` (045). Counts as in a call:
    /// a second ``ElementCallController/startCall(_:room:)`` is refused, and a host that hangs up
    /// to start another call closes the lobby (R48).
    case lobby
    case joining
    case connectingMedia
    /// A DM call ringing `callee`, a user ID; not connected until they answer.
    case calling(callee: String, ring: MatrixRTCRingPhase)
    case connected
    case ended(MatrixRTCEndReason)
    /// The call could not start or could not be kept. Final, like ``ended(_:)``, but the screen stays
    /// up showing why until the user closes it (034 R27).
    case failed(ElementCallFailure)
}

/// Why a call failed, typed so both platforms say the same thing for the same cause (034 R27).
public nonisolated enum ElementCallFailure: Equatable, Sendable {
    /// Our own media server was lost and not back within the core's budget, refused us, or was
    /// never reached.
    case connectionLost(MatrixRTCConnectionLossReason)
    /// The homeserver did not let the join complete in time.
    case joinTimedOut
    /// The homeserver refused the join for good.
    case joinRefused
    /// The microphone is refused, so the call never joined: nothing reached the room, the ring or the
    /// system call (042 R1, R5). The screen offers the app's settings; the user starts the call again.
    case microphoneRefused
    /// Anything else that stopped the call from starting: the room not opening, the microphone not
    /// publishing. Developer text, shown as it is, which is what every failure was before 034.
    case other(String)
    /// A join in the MSC membership format failed other than by timing out, or its media connection
    /// was lost because the homeserver has no MSC4195 `get_token`. The homeserver may lack what MSC
    /// needs, and the screen says so rather than guessing which piece (043 R18). The developer text
    /// is logged, not shown.
    case mscJoinFailed(String)
}

package nonisolated extension ElementCallFailure {
    /// The failure screen's title.
    var title: String {
        switch self {
        case .connectionLost(.budget): L10n.failureConnectionLostTitle
        case .connectionLost(.refused), .connectionLost(.neverConnected), .connectionLost(.tokenEndpointUnsupported):
            L10n.failureConnectionFailedTitle
        case .joinTimedOut, .joinRefused, .mscJoinFailed: L10n.failureJoinFailedTitle
        case .microphoneRefused: L10n.permissionMicrophoneTitle
        case .other: L10n.callFailed
        }
    }
    
    /// The sentence beneath the title.
    var text: String {
        switch self {
        case .connectionLost(.budget): L10n.failureConnectionLost
        // No string of its own yet (Localazy): the server not offering tokens reads as a refusal.
        case .connectionLost(.refused), .connectionLost(.tokenEndpointUnsupported): L10n.failureConnectionRefused
        case .connectionLost(.neverConnected): L10n.failureConnectionNeverEstablished
        case .joinTimedOut: L10n.failureJoinTimedOut
        case .joinRefused: L10n.failureJoinRefused
        case .microphoneRefused: L10n.permissionMicrophoneDescription
        case .other(let message): message
        case .mscJoinFailed: L10n.failureJoinMembershipFormat
        }
    }
}

/// A receipt for the most recent local departure attempt, not closure of the shared call.
public nonisolated struct ElementCallDeparture: Equatable, Sendable {
    public let roomID: String
    public let result: MatrixRTCLeaveResult
    
    public init(roomID: String, result: MatrixRTCLeaveResult) {
        self.roomID = roomID
        self.result = result
    }
}

/// What the host has to do about a change in the call, beyond drawing it.
public nonisolated enum ElementCallControllerAction: Sendable {
    /// The user asked to shrink the call. The host decides where it goes.
    case minimizeRequested
    /// The user asked to come back to the full-screen call, from the bar or the system window.
    case restoreRequested
    /// The call is over and its screen should go away. After a failure this comes only once the
    /// user has closed the screen, which shows why the call failed until then (034 R27).
    case ended
    /// A Picture in Picture window opened, possibly because the app was backgrounded rather than
    /// because anyone asked. Whatever the host put in the minimized slot should come down.
    case pictureInPictureStarted
    /// Minimizing cannot use a system window, so the host needs its own minimized presentation.
    case pictureInPictureUnavailable
}

/// Owns the call above the UI, so the call is a fact about the app rather than about the screen
/// showing it: the full-screen view and a minimized bar are two renderings of one thing.
///
/// One per user session, built by the host and kept for the session's life. There is nothing to
/// start: the core subscribes to a room, and to the media keys sent for it, when a call opens it.
/// Mutations are funnelled through the main actor so the UI only ever sees whole snapshots.
@Observable
@MainActor
public final class ElementCallController {
    public private(set) var callData: ElementCallData?
    public internal(set) var connection: ElementCallConnection = .idle
    public private(set) var connectedAt: Date?
    package internal(set) var hasConnectedToCall = false
    /// Wall clock for local connection anchors; injectable for tests.
    @ObservationIgnored var now: () -> Date = Date.init
    @ObservationIgnored var peerMediaTask: Task<Void, Never>?
    /// Runs once, while the final roster and any failure are still available.
    @ObservationIgnored public var onCallEnding: ((MatrixRTCEndReason) -> Void)?
    /// Reports non-identifying pickup and join milestones on ``clock`` for diagnostics.
    @ObservationIgnored public var onPickupStage: ((ElementCallPickupTiming) -> Void)?
    @ObservationIgnored var pickupStopwatch: (() -> Duration)?
    @ObservationIgnored var hasReportedOwnMediaConnected = false
    @ObservationIgnored var hasReportedAudioSessionActivated = false
    @ObservationIgnored var hasReportedAudioEngineWaiting = false
    @ObservationIgnored var hasReportedAudioEngineStarted = false
    @ObservationIgnored var hasReportedFirstRemoteAudio = false
    @ObservationIgnored private var hasRemoteRingingReceipt = false
    public private(set) var isLoudspeaker = false
    /// Everywhere the call can come out of, external hardware first. Only the speaker and the
    /// receiver means the control bar shows a toggle; anything more and it offers a menu.
    public private(set) var audioOutputs: [CallAudioOutput] = []
    /// Which of ``audioOutputs`` the call is coming out of, or nil before the session has a route.
    public private(set) var audioOutput: CallAudioOutput?
    public private(set) var isMaximized = true
    public private(set) var isTileStatsVisible = false
    /// Whether received reactions rise as bubbles, from ``preferences``; set with
    /// ``setShowsReactions(_:)`` (043 R6).
    public private(set) var showsReactions: Bool
    /// Whether received reactions play their sound, from ``preferences``; set with
    /// ``setPlaysReactionSounds(_:)``. Kept while ``showsReactions`` is off, and ignored then (043 R7).
    public private(set) var playsReactionSounds: Bool
    /// The format the next join publishes its membership in, from ``preferences``; set with
    /// ``setMembershipFormat(_:)``. A call in progress keeps the one it joined with (043 R14).
    public private(set) var membershipFormat: MatrixRTCMembershipFormat
    /// The codec the next join publishes video with, from ``preferences``; set with
    /// ``setVideoCodec(_:)`` (043 R16a).
    public private(set) var videoCodec: MatrixRTCVideoCodec
    /// Whether the next join may take its LiveKit token from the homeserver's `get_token`, from
    /// ``preferences``; set with ``setAllowsLiveKitGetToken(_:)`` (spec 049).
    public private(set) var allowsLiveKitGetToken: Bool
    /// How loud the call's sound effects play, from ``preferences``; set with
    /// ``setSoundEffectsVolume(_:)``.
    public private(set) var soundEffectsVolume: Float
    
    /// The room the current call is in, for as long as there is one.
    public private(set) var room: (any ElementCallRoomContextProtocol)?
    
    /// The last failure worth telling the user about; the screen shows it once and clears it.
    public var errorMessage: String?
    
    /// Whether our homeserver answers, from the start of a call until it ends (034 C4).
    ///
    /// Unreachable if either source says so: the client's, which is the only one while there is
    /// no media yet and the controls are already live, or the copy in the media session's
    /// interruptions record. In a real call the two agree a hop apart, and taking the worse keeps
    /// that hop from re-enabling the hand. A scripted call has no client, so its record is all it
    /// has.
    public var signalling: MatrixRTCSignallingHealth {
        if !followedSignalling.isReachable {
            return followedSignalling
        }
        return call?.interruptions.signalling ?? .reachable
    }
    
    /// The service interruptions list, which the stage's indicator and the minimized bar both show
    /// (034 R13, R35, R37). Empty until some cause has lasted ``interruptionHold``, and emptied
    /// the moment none is left.
    public private(set) var interruptions: [ElementCallInterruption] = []
    /// Whether the host's CallKit session currently holds this call so the UI can offer Resume.
    public private(set) var isCallKitHeld = false
    
    /// How long a cause has to last before the list shows it. The indicator is an alarm for the
    /// whole call: a blip shorter than this is nothing the user can act on, an indicator that
    /// comes up at every one is soon ignored, and a screen reader announces each coming and going
    /// (R40). Once up the list follows the causes without a wait, and the tiles never wait for it:
    /// what a tile shows is about that tile.
    public static let interruptionHold: Duration = .milliseconds(2500)
    /// How long a failed microphone publish waits for the core to end the call with its own reason
    /// before failing the call as a microphone failure. The core reports within a few task hops.
    static let publishFailureGrace: Duration = .seconds(2)
    
    /// What the hold and the wait for a room to open are timed on; a test's manual clock. Set
    /// before the first call: the room's wait reads it when the client is made.
    @ObservationIgnored var clock: any Clock<Duration> = ContinuousClock() {
        didSet {
            reporter.clock = clock
        }
    }
    
    /// Tests only: false keeps a scripted join off the audio session and engine, which a test
    /// process has no microphone usage string for. Every session call is under it, the category
    /// and the deactivation too: the session is the process's, and a test deactivating it under
    /// another suite's running engine stalls the audio server until it aborts the whole run.
    @ObservationIgnored var isAudioEnabled = true
    @ObservationIgnored private var interruptionsTask: Task<Void, Never>?
    /// The format the join under way was made in, for what its failure says (043 R18).
    @ObservationIgnored var joiningFormat: MatrixRTCMembershipFormat?
    /// Whether the attempt's room is a DM, read once at its start: the join rings or not from this,
    /// and the analytics report the same value (044 R25, C10).
    @ObservationIgnored var joiningIsDirect = false
    /// The call's analytics, one attempt at a time (044).
    @ObservationIgnored let reporter: ElementCallAnalyticsReporter
    @ObservationIgnored private(set) var interruptionHoldTask: Task<Void, Never>?
    
    private var followedSignalling: MatrixRTCSignallingHealth = .reachable
    
    /// Our membership in the room's call, from the join until the call ends.
    public private(set) var rtcCall: MatrixRTCCall? {
        // Before it makes a sound: the user's volume is the call's from its first effect (037 R22).
        didSet {
            rtcCall?.setSoundEffectsVolume(soundEffectsVolume)
        }
    }
    
    /// Retained through reset for host delivery; cleared when a new call starts.
    public private(set) var lastDeparture: ElementCallDeparture?
    public private(set) var call: MatrixRTCMediaSession?
    
    /// The user's media intent while there is no call to hold it. The control bar is on screen from
    /// `.joining` onwards -- it is drawn whenever the screen is maximized, with no gate on the
    /// connection -- so a tap on mute or camera arrives before `call` does. Those taps used to be
    /// dropped: the button snapped back on the next refresh and the microphone went up unmuted.
    var pendingMicrophoneMuted = false
    var pendingCameraEnabled = false
    var isMediaPublicationReady = false
    private var cameraPermissionRequestID = UUID()
    /// Whether the user has turned the camera on or off since the call started. Their choice wins
    /// over the voice or video intent the join settles on (045 C24).
    var isCameraChosenByUser = false
    /// The microphone's dialog is open: a camera tap only records its intent, and `publishMedia`
    /// asks afterwards, so the two dialogs never stack (042 R2).
    var isAwaitingMicrophone = false
    /// A tap on the camera while it is refused, which the screen explains with a way to the app's
    /// settings (042 R11). The view model clears it once shown, as it does ``errorMessage``.
    public var isCameraRefusalNoticePending = false
    /// A tap on the lobby's microphone or Join while the microphone is refused: the screen says it is
    /// needed, with the app's settings (045 R27). Nothing about the refusal shows before the tap.
    public var isMicrophoneRefusalNoticePending = false
    /// The permissions as last read, for the lobby's controls to look unavailable (045 R27, R28).
    /// Read again whenever the user comes back to the app (R29).
    public internal(set) var isMicrophonePermissionRefused = false
    public internal(set) var isCameraPermissionRefused = false
    
    /// Voice or video, settled once per attempt by the core's order: the host's intent, else the one
    /// the call's members agree on, else video (045 R17). In a lobby while it loads; when the lobby
    /// is skipped, at once from the host's intent, else after the room opens. Nil until then.
    public internal(set) var settledIntent: MatrixRTCCallIntent?
    /// The camera, owned for the attempt rather than by the media session, so a lobby's preview is
    /// the call's camera without a restart (045 R49). Our tile draws its frames in every phase.
    public internal(set) var localCamera: MatrixRTCLocalCamera?
    /// Ours, for our own tile before the core reports it, in the lobby and while joining (045 C5).
    public var ownUserID: String {
        backend.userID
    }
    
    /// The lobby while the call is ``ElementCallConnection/lobby``; nil otherwise.
    var lobby: ElementCallLobby?
    /// Whether the attempt opened on a lobby, which it keeps after Join (045 C5, R46).
    public internal(set) var isOpenedOnLobby = false
    /// The label shown when Join was tapped, which decides the notification (045 R21, R57).
    @ObservationIgnored var joinedLobbyLabel: ElementCallLobbyJoinLabel?
    /// Whether the system call has been claimed, so a mute is only told to a call that exists and an
    /// end only ends one that does (045 R46).
    @ObservationIgnored var isSystemCallClaimed = false
    /// From the media session's creation until our media is published: the session reads the camera
    /// off and the microphone on until told, and our tile must not follow it there (045 C28).
    var isMediaHandoverPending = false
    /// The lobby asks once, when it first loads; a format change does not ask again.
    @ObservationIgnored var hasAskedInLobby = false
    /// The lobby's questions are open: the preview waits for them (R26).
    var isAskingInLobby = false
    /// The lobby's room, handed to the join with the format it was opened in (045 C13).
    @ObservationIgnored var lobbyRoomForJoin: (any MatrixRTCRoomProtocol)?
    @ObservationIgnored var lobbyRoomFormat: MatrixRTCMembershipFormat?
    /// Tests and the harness: whether the camera opens the device.
    @ObservationIgnored var capturesCamera = true
    /// Tests and the harness: opens the lobby's room instead of the core, as ``scriptedJoin`` joins.
    @ObservationIgnored var scriptedRoom: ((MatrixRTCMembershipFormat) async throws -> any MatrixRTCRoomProtocol)?
    /// Tests: rings the phone (R48), and sends the app to the background on a centre of its own
    /// rather than every other test's (R31).
    @ObservationIgnored var phoneCallsMonitor: (any ElementCallPhoneCallsMonitorProtocol)?
    @ObservationIgnored var appNotifications = NotificationCenter.default
    
    /// Computed rather than mirrored, so the call is the single truth the moment it exists and the
    /// two cannot drift -- `applySystemMute(_:)` writes to the call directly.
    public var isMicrophoneMuted: Bool {
        guard !isMediaHandoverPending else { return pendingMicrophoneMuted }
        return call?.isMicrophoneMuted ?? pendingMicrophoneMuted
    }
    
    /// The button follows the outstanding request so the user can turn the camera off before
    /// publication finishes. Video tiles continue to read isCameraEnabled.
    package var isCameraRequested: Bool {
        guard !isMediaHandoverPending else { return pendingCameraEnabled }
        return call?.requestedCameraEnabled ?? pendingCameraEnabled
    }
    
    public var isCameraEnabled: Bool {
        guard !isMediaHandoverPending else { return pendingCameraEnabled }
        return call?.isCameraEnabled ?? pendingCameraEnabled
    }
    
    /// The system window for a minimized call, audio ones included — an audio call shows the
    /// avatar placeholder. Internal because the host drives it through ``requestMinimize()`` and
    /// ``restore()`` rather than directly.
    let pictureInPicture = ElementCallPictureInPictureController()
    
    public var actions: AnyPublisher<ElementCallControllerAction, Never> {
        actionsSubject.eraseToAnyPublisher()
    }
    
    /// Anyone in the call has video to show.
    ///
    /// No longer decides whether minimizing uses the window — every call does — but it still
    /// decides whether *backgrounding* the app opens one by itself, unless the host opted audio
    /// calls in through ``ElementCallOptions/isAutomaticPictureInPictureForAudioCallsEnabled``.
    public var hasVideo: Bool {
        call?.hasVideo ?? false
    }
    
    /// The tile the stage gives its largest slot, written by the screen through
    /// ``setSpotlightTile(_:)``. The Picture in Picture window continues this tile's picture.
    ///
    /// **Stored, and written by the screen rather than computed here**, because the screen's rule
    /// has memory the controller has no business holding: which hero the user swiped to, and who
    /// spoke last while nobody is speaking. Computing "the hero, else the head of the ranking" here
    /// — what this used to do — was the spotlight rule the layout spec names as wrong (003 R3): a
    /// call small enough to see everyone has no spotlight at all.
    ///
    /// Nil between calls, and nil whenever every tile is the same size; the window's candidate
    /// then falls back to the first tile with video (003 R68).
    public private(set) var spotlightTileID: MatrixRTCTileID?
    /// The window shows ``spotlightTileID`` or its placeholder, never somebody else instead. See
    /// `MatrixRTCMediaSession.pictureInPictureCandidate(spotlight:isExact:)`.
    public private(set) var isSpotlightTileExact = false
    
    /// Equality-guarded on purpose: the window re-reads its source inside observation tracking, so
    /// an unguarded write on every roster would re-attach its stream once a second for nothing.
    public func setSpotlightTile(_ tileID: MatrixRTCTileID?, isExact: Bool = false) {
        if tileID != spotlightTileID {
            spotlightTileID = tileID
        }
        if isExact != isSpotlightTileExact {
            isSpotlightTileExact = isExact
        }
    }
    
    public var isInCall: Bool {
        switch connection {
        case .lobby, .joining, .connectingMedia, .calling, .connected: true
        default: false
        }
    }
    
    /// Public so the view module can seed its style environment and read the developer-mode flag.
    public let style: ElementCallStyle
    public let options: ElementCallOptions
    
    @ObservationIgnored private let preferences: any ElementCallPreferencesStoreProtocol
    @ObservationIgnored private let backend: any ElementCallMatrixBackendProtocol
    @ObservationIgnored let permissions: any ElementCallMediaPermissionsProtocol
    /// The example harness's `permission_probe` only: replaces opening the room, the join and the
    /// media connection, so everything around them, the permission gate first, is the shipping path.
    @ObservationIgnored var scriptedJoin: (@MainActor () async throws -> (MatrixRTCCall, MatrixRTCMediaSession))?
    /// Made on first use rather than in `init`, so a test's ``clock`` is set by then.
    @ObservationIgnored lazy var rtcClient = MatrixRTCClient(backend: backend, clock: clock)
    /// The room the call is in, open from before the join until after the leave.
    var rtcRoom: MatrixRTCRoom?
    let system: any ElementCallSystemProvidingProtocol
    let logger: (any ElementCallLoggingProtocol)?
    let actionsSubject = PassthroughSubject<ElementCallControllerAction, Never>()
    private var membershipTask: Task<Void, Never>?
    var isEndingCall = false
    private var isTeardownPending = false
    /// Stamp system controls on the publisher's thread before hopping to the main queue.
    /// A restart in the same room is still a new call, even before media exists.
    private nonisolated let generationID = Mutex(UUID())
    nonisolated var callGeneration: UUID {
        generationID.withLock { $0 }
    }
    
    private var statusTask: Task<Void, Never>?
    /// The media session's events, read for the call's size (044 R26).
    private var eventsTask: Task<Void, Never>?
    private var signallingTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    
    /// `backend` is the call's Matrix port, implemented by the host over its SDK client. This package
    /// carries no SDK of its own, so it never constrains which SDK version a host is on; the example
    /// app's `SDKMatrixBackend` is the reference to copy.
    ///
    /// `permissions` is the system's unless a test answers them: a host's own tests of a real
    /// controller pass ``ElementCallFakeMediaPermissions``, or meet the system's dialog.
    ///
    /// `analytics` receives the call's analytics events, for the host to forward with the user's
    /// consent (044). Without one the call is the same and nothing is kept. Each call's end is
    /// reported before it is torn down, provided it is ended here: call ``hangUp()`` before
    /// discarding a controller with a call in it, on logout too, or that call reports no end.
    public init(backend: any ElementCallMatrixBackendProtocol,
                system: any ElementCallSystemProvidingProtocol,
                options: ElementCallOptions = .init(),
                style: ElementCallStyle = .stock,
                logger: (any ElementCallLoggingProtocol)? = nil,
                preferences: any ElementCallPreferencesStoreProtocol = ElementCallUserDefaultsPreferencesStore(),
                permissions: any ElementCallMediaPermissionsProtocol = ElementCallSystemMediaPermissions(),
                analytics: (any ElementCallAnalyticsProtocol)? = nil) {
        reporter = ElementCallAnalyticsReporter(analytics: analytics, logger: logger)
        self.backend = backend
        self.permissions = permissions
        self.system = system
        self.options = options
        self.preferences = preferences
        showsReactions = preferences.showsReactions
        playsReactionSounds = preferences.playsReactionSounds
        membershipFormat = preferences.membershipFormat
        videoCodec = preferences.videoCodec
        allowsLiveKitGetToken = preferences.allowsLiveKitGetToken
        soundEffectsVolume = preferences.soundEffectsVolume
        self.style = style
        self.logger = logger
        pictureInPicture.logger = logger
        
        observeAudioRouteChanges()
        
        pictureInPicture.actions
            .sink { [weak self] action in
                guard let self else { return }
                switch action {
                case .started:
                    actionsSubject.send(.pictureInPictureStarted)
                case .restoreRequested:
                    actionsSubject.send(.restoreRequested)
                case .failed:
                    actionsSubject.send(.pictureInPictureUnavailable)
                case .closed:
                    // Closing the window is how you leave a call from Picture in Picture, which is
                    // what FaceTime does too.
                    hangUp()
                }
            }
            .store(in: &cancellables)
        
        system.events
            .map { @Sendable [weak self] event in (self?.callGeneration, event) }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] generation, event in
                guard let self else { return }
                switch event {
                case .audioSessionActivated:
                    audioSessionDidActivate()
                case .audioSessionDeactivated:
                    // CallKit released the process's session, but only the call that lost it is on hold.
                    guard generation == callGeneration else {
                        if audioSessionState == .active {
                            audioSessionState = .waiting
                        }
                        return
                    }
                    audioSessionDidDeactivate()
                case .microphoneMuteChanged(let isMuted):
                    guard generation == callGeneration else { return }
                    applySystemMute(isMuted)
                case .endCallRequested(let roomID):
                    guard generation == callGeneration, roomID == room?.roomID else { return }
                    hangUp()
                }
            }
            .store(in: &cancellables)
    }
    
    // MARK: - Lifecycle
    
    isolated deinit {
        interruptionsTask?.cancel()
        interruptionHoldTask?.cancel()
        eventsTask?.cancel()
        peerMediaTask?.cancel()
        membershipTask?.cancel()
    }
    
    /// A group call opens on the lobby, unless the host already ran its own pre-call screen
    /// (``ElementCallData/skipsLobby``); a direct chat never does (045 R1–R3, R5). The decision is
    /// made here, once, from the room's DM flag as it is now (R40).
    public func startCall(_ callData: ElementCallData, room: any ElementCallRoomContextProtocol) {
        guard !isInCall, !isEndingCall, !isTeardownPending else {
            log(.warning, "already in a call, ignoring start for \(room.roomID)")
            return
        }
        runTask?.cancel()
        generationID.withLock { $0 = UUID() }
        let pickupClock = clock
        pickupStopwatch = stopwatch(pickupClock)
        hasReportedOwnMediaConnected = false
        hasReportedAudioSessionActivated = false
        hasReportedAudioEngineWaiting = false
        hasReportedAudioEngineStarted = false
        hasReportedFirstRemoteAudio = false
        hasRemoteRingingReceipt = false
        preferredBuiltInOutput = nil
        let generation = callGeneration
        isMediaPublicationReady = false
        connectedAt = nil
        hasConnectedToCall = false
        resetInterruptionForNewCall()
        cameraPermissionRequestID = UUID()
        isAwaitingMicrophone = false
        isCameraRefusalNoticePending = false
        isMicrophoneRefusalNoticePending = false
        lastDeparture = nil
        // Read once: the join's ring decision and the analytics use this same value (044 R25), and so
        // does the lobby's (045 R40). Nothing waits for a later answer, so nothing falls back on one.
        joiningIsDirect = room.isDirect
        let showsLobby = !joiningIsDirect && !callData.skipsLobby
        // Before anything is joined, and before the permission check, so a refusal is counted too
        // (044 R6). With a lobby the attempt is the tap on Start or Join instead (045 C16).
        if !showsLobby {
            reporter.attempted(callKind: joiningIsDirect ? .dm : .group)
        }
        isHoldingFailure = false
        isEnding = false
        isCloseRequested = false
        isSystemCallClaimed = false
        isOpenedOnLobby = showsLobby
        joinedLobbyLabel = nil
        readPreferences()
        self.callData = callData
        self.room = room
        isMaximized = true
        localCamera = MatrixRTCLocalCamera(capturesCamera: capturesCamera)
        // The microphone starts on, whether starting or joining (045 R19).
        pendingMicrophoneMuted = false
        isCameraChosenByUser = false
        refreshPermissions()
        // The host's intent, when it gave one, is the settled one at once (C24); otherwise the room
        // answers, in the lobby while it loads or before the join.
        settledIntent = showsLobby ? nil : callData.intent
        
        // The system window has to show something when the member on screen has their camera off.
        // Built here rather than in the view layer because everything it needs, the host's avatars
        // and the room's profiles, is already to hand.
        pictureInPicture.placeholderProvider = { [weak self] memberID in
            guard let self else { return AnyView(Color.black) }
            return AnyView(ElementCallPictureInPicturePlaceholder(profile: memberID.flatMap { self.profile(forMemberID: $0) },
                                                                  fallbackName: room.displayName,
                                                                  style: style,
                                                                  call: self.call,
                                                                  memberID: memberID))
        }
        
        if showsLobby {
            openLobby(callData, room: room)
            return
        }
        // When the system will not ask again, the first frame is the failure, never "Connecting"
        // (042 R9). Nothing has been claimed, so the end only tells the system, for a ring a host
        // answered before starting this.
        if permissions.permission(for: .microphone) == .refused {
            fail(.microphoneRefused, reporting: .permissionRefused, generation: generation)
            return
        }
        connection = .joining
        // The starting point for the controls, which are live from here on. A tap before the call
        // exists overwrites these, and `publishMedia` joins with whatever they end up saying. A
        // refused camera reads off from the start rather than on and then off (042 R10). With no
        // intent from the host the camera stays off until the room settles one (045 C24).
        pendingCameraEnabled = settledIntent == .video && permissions.permission(for: .camera) != .refused
        
        followSignalling()
        followInterruptions()
        runTask = Task { await runCall(callData, room: room, generation: generation) }
    }
    
    /// From the host's Matrix client: it has gone offline, or a request has succeeded since it was.
    /// Report the transition out of offline only, never sync merely starting (034 C3). Optional:
    /// without it the core goes by its own sends, which notice an outage at the next one.
    public func reportConnectivity(isOnline: Bool) {
        rtcClient.reportConnectivity(isOnline: isOnline)
    }
    
    /// On a failed call, which has already ended, this is the user closing the screen that says why.
    ///
    /// The call's end reaches the analytics receiver before this returns (044 R13). A host discarding
    /// the controller, on logout as anywhere else, hangs up first.
    public func hangUp() {
        // Nothing was joined, claimed or reported: the lobby just closes (045 R20, C14).
        if connection == .lobby {
            closeLobby()
            return
        }
        if isHoldingFailure {
            isHoldingFailure = false
            actionsSubject.send(.ended)
            return
        }
        // An end the core already reached wins over this hang-up (044 C8): a callee declining as the
        // caller hangs up is a decline. It may not have reached the reporter yet: the status
        // stream's reader, or the `endCall` task `apply` started, runs after this.
        if let end = rtcCall?.reachedEnd {
            reporter.ended(end)
        } else {
            reporter.hungUp()
        }
        // The end under way would hold a failure's screen for the user to close, which this is.
        if isEnding {
            isCloseRequested = true
            return
        }
        beginEnding(.left)
    }
    
    /// The app's own page in the system Settings, from the microphone's failure screen or the
    /// camera's explanation (042 R7, R11).
    public func openSettings() {
        log(.info, "opening the app's settings")
        permissions.openSettings()
    }
    
    /// The view where the system anchors the Picture in Picture shrink animation. The host places it
    /// in the full-screen call layout; AVKit needs it on screen for the window to start by itself
    /// when the app is backgrounded.
    public var pictureInPictureSourceView: UIView {
        pictureInPicture.sourceView
    }
    
    /// Shrinks the call, and says how. Any call with the system window available uses it; every
    /// other case reports ``ElementCallControllerAction/pictureInPictureUnavailable`` so the host
    /// puts up its own minimized presentation, usually a bar.
    ///
    /// Audio calls go to the window too. They used to be excluded on `hasVideo`, which meant that
    /// with every camera off the collapse button silently did nothing — the window shows the
    /// avatar placeholder, which was already built and wired but unreachable. The bar remains the
    /// fallback for the cases that are genuinely not about video: the host disabling the window,
    /// a device that cannot do it, or a screen share holding it.
    public func requestMinimize() {
        // A lobby is not a call to keep around: it never minimises (045 R20, R33).
        guard connection != .lobby else {
            log(.info, "ignoring minimize in the lobby")
            return
        }
        isMaximized = false
        actionsSubject.send(.minimizeRequested)
        if options.isPictureInPictureEnabled, pictureInPicture.isPossible {
            pictureInPicture.start()
        } else {
            actionsSubject.send(.pictureInPictureUnavailable)
        }
    }
    
    /// Back to full screen, from the bar or from the system window.
    public func restore() {
        pictureInPicture.stop()
        isMaximized = true
    }
    
    func setMaximized(_ maximized: Bool) {
        isMaximized = maximized
    }
    
    /// What the session does with a received reaction, from the two switches: nothing without
    /// bubbles, whatever the sound switch remembers (043 R7).
    var reactionsMode: MatrixRTCReactionsMode {
        guard showsReactions else { return .off }
        return playsReactionSounds ? .withSound : .withoutSound
    }
    
    /// Kept for the next call too, and applied at once to this one: to the reactions that arrive
    /// from now on, leaving those already showing or sounding to finish (037 R15, 043 R8).
    public func setShowsReactions(_ isOn: Bool) {
        guard isOn != showsReactions else { return }
        showsReactions = isOn
        preferences.showsReactions = isOn
        call?.reactionsMode = reactionsMode
        log(.info, "reactions \(isOn ? "shown" : "hidden")")
    }
    
    /// As ``setShowsReactions(_:)``. Refused while reactions are hidden: the switch is greyed then and
    /// keeps the position the user left it in (043 R7).
    public func setPlaysReactionSounds(_ isOn: Bool) {
        guard showsReactions, isOn != playsReactionSounds else { return }
        playsReactionSounds = isOn
        preferences.playsReactionSounds = isOn
        call?.reactionsMode = reactionsMode
        log(.info, "reaction sounds \(isOn ? "on" : "off")")
    }
    
    /// Kept for the next call too, and applied at once, to effects already playing as well (037 R22).
    public func setSoundEffectsVolume(_ volume: Float) {
        let volume = min(max(volume, 0), 1)
        guard volume != soundEffectsVolume else { return }
        soundEffectsVolume = volume
        preferences.soundEffectsVolume = volume
        rtcCall?.setSoundEffectsVolume(volume)
    }
    
    /// One short effect at the current volume, for when the user lets go of the slider (037 R24).
    public func playSoundEffectsVolumeSample() {
        log(.info, "sound effects volume \(Int((soundEffectsVolume * 100).rounded())) %")
        rtcCall?.playSoundEffectsVolumeSample()
    }
    
    public func toggleTileStats() {
        guard options.isDeveloperModeEnabled else { return }
        isTileStatsVisible.toggle()
        log(.info, "tile stats \(isTileStatsVisible ? "shown" : "hidden")")
    }
    
    // MARK: - Media controls
    
    /// Apply the user's choice immediately and mirror it to the system call UI.
    public func setMicrophoneMuted(_ muted: Bool) {
        if connection == .lobby {
            guard lobby?.phase == .ready else { return }
            // Unavailable rather than off: a tap says why (045 R27).
            if isMicrophonePermissionRefused {
                isMicrophoneRefusalNoticePending = true
                return
            }
        }
        applySystemMute(muted)
        // Only the system needs a room. The intent above is recorded either way, or a mute made
        // before the call connects is lost. A lobby has no system call to tell (R46): Join tells it
        // once it has claimed one.
        if connection != .lobby, let roomID = room?.roomID {
            system.setMicrophoneEnabled(!muted, roomID: roomID)
        }
    }
    
    /// Apply a system-originated mute synchronously before resuming call setup. The host
    /// filters its own transactions and supplies only actions for this participation.
    /// Unlike ``setMicrophoneMuted(_:)``, this does not request another system action.
    ///
    /// Guarded on the intent rather than on the call, so that muting from the system UI while we are
    /// still joining survives the join the same way muting from our own controls does.
    public func applySystemMute(_ muted: Bool) {
        guard pendingMicrophoneMuted != muted || isMicrophoneMuted != muted else { return }
        pendingMicrophoneMuted = muted
        guard isInCall, !isEnding, !isEndingCall, let call, !call.hasEnded,
              !call.mutePublishingMicrophone(muted) else { return }
        // The media session is attached but publication has not begun. It may be replaced
        // before the queued update. The join itself always reads pendingMicrophoneMuted.
        let generation = callGeneration
        Task {
            guard isCurrentCall(generation), self.call === call, pendingMicrophoneMuted == muted else { return }
            await call.setMicrophoneMuted(muted)
        }
    }
    
    /// Turning the camera on reads its permission at every tap, so a grant made in Settings since
    /// the last one turns it on with no prompt (042 R12).
    public func setCameraEnabled(_ enabled: Bool) {
        guard connection != .lobby || lobby?.phase == .ready else { return }
        let generation = callGeneration
        guard isCurrentCall(generation) else { return }
        cameraPermissionRequestID = UUID()
        let requestID = cameraPermissionRequestID
        if !enabled {
            pendingCameraEnabled = false
            isCameraChosenByUser = true
            if let call {
                call.requestCameraOff()
            } else {
                localCamera?.stop()
            }
            return
        }
        Task {
            guard cameraPermissionRequestID == requestID else { return }
            await setCameraEnabled(true, generation: generation)
        }
    }
    
    func setCameraEnabled(_ enabled: Bool, generation: UUID, cameraAccess: (() async -> Bool)? = nil) async {
        guard isCurrentCall(generation) else { return }
        cameraPermissionRequestID = UUID()
        let requestID = cameraPermissionRequestID
        if enabled {
            let hasAccess: Bool
            if let cameraAccess {
                hasAccess = await cameraAccess()
            } else {
                switch permissions.permission(for: .camera) {
                case .granted:
                    hasAccess = true
                case .refused:
                    // The system no longer asks: explain the refusal with a way to Settings.
                    isCameraRefusalNoticePending = true
                    return
                case .notAsked where isAwaitingMicrophone:
                    // Publishing asks after the microphone, so the dialogs never stack (042 R2).
                    pendingCameraEnabled = true
                    isCameraChosenByUser = true
                    return
                case .notAsked:
                    hasAccess = await permissions.request(.camera)
                }
            }
            guard isCurrentCall(generation), cameraPermissionRequestID == requestID else { return }
            refreshPermissions()
            guard hasAccess else { return }
        }
        guard isCurrentCall(generation), cameraPermissionRequestID == requestID else { return }
        // A permission reply may arrive after a new media session for this same call is installed.
        pendingCameraEnabled = enabled
        isCameraChosenByUser = true
        if let call {
            await applyCameraEnabled(enabled, on: call)
        } else if enabled {
            updateLobbyCamera()
        } else {
            localCamera?.stop()
        }
    }
    
    /// Our camera, in the lobby and in the call alike: the facing is the camera object's and carries
    /// into the call (045 R15).
    public func switchCamera() {
        guard isCurrentCall(callGeneration) else { return }
        do {
            if let call {
                try call.switchCamera()
            } else {
                try localCamera?.switchCamera()
            }
        } catch {
            log(.warning, "could not switch camera: \(error)")
        }
    }
    
    /// ReplayKit refuses to capture, with -5803, while the app holds a Picture in Picture controller,
    /// so the window is given up for the duration of a share and comes back when it ends. A call
    /// minimized meanwhile uses the bar.
    public func setScreenShareEnabled(_ enabled: Bool) {
        // Only starting is gated. Stopping stays available unconditionally so a share already in
        // flight can always be ended, whatever the option says.
        guard options.isScreenSharingEnabled || !enabled else { return }
        Task {
            guard let call else { return }
            if enabled {
                pictureInPicture.unbind()
            }
            do {
                try await call.setScreenShareEnabled(enabled)
            } catch {
                log(.warning, "could not \(enabled ? "start" : "stop") the screen share: \(error)")
                if enabled {
                    errorMessage = "Screen sharing could not start. \(Self.describe(error))"
                }
            }
            if !call.isScreenSharing {
                bindPictureInPictureIfEnabled(call)
            }
        }
    }
    
    // MARK: - Raised hand
    
    /// Read from our tile, which shows the hand the user asked for from the moment they ask: the
    /// core moves it before its first send and keeps sending until the hand lands, through an
    /// outage if need be, and puts it back where it last landed if the homeserver refuses (034 C12,
    /// 009 R5 as sharpened by 034). So nothing here needs undoing either way.
    public var isHandRaised: Bool {
        call?.ownTile?.handRaisedAt != nil
    }
    
    /// A no-op before the join, which has no membership to put a hand on.
    ///
    /// Never gated on a request in flight, as it was while a request lasted one send: one can now
    /// be suspended for as long as the homeserver is away, and a second tap is how the user takes
    /// it back. The core resolves the first quietly and sends the reversal instead.
    public func setHandRaised(_ raised: Bool) {
        guard let rtcCall else { return }
        Task {
            // Throws only for a permanent refusal; the end of the call resolves a request quietly.
            do {
                if raised {
                    try await rtcCall.raiseHand()
                } else {
                    try await rtcCall.lowerHand()
                }
            } catch {
                log(.warning, "could not \(raised ? "raise" : "lower") the hand: \(error)")
                errorMessage = raised ? L10n.handRaiseFailed : L10n.handLowerFailed
            }
        }
    }
    
    /// A no-op before the join. A failure shows nothing (009 R23): inside the cooldown it is a
    /// refusal rather than an error (R12), and a reaction that did not land in time is dropped
    /// rather than shown late, so there is nothing for the user to retry.
    public func sendReaction(_ kind: MatrixRTCReactionKind) {
        guard let rtcCall else { return }
        Task {
            do {
                try await rtcCall.sendReaction(kind)
            } catch {
                log(.info, "reaction \(kind.name) not sent: \(error)")
            }
        }
    }
    
    private func bindPictureInPictureIfEnabled(_ call: MatrixRTCMediaSession) {
        guard options.isPictureInPictureEnabled, !pictureInPicture.isBound else { return }
        pictureInPicture.automaticStartIncludesAudioCalls = options.isAutomaticPictureInPictureForAudioCallsEnabled
        pictureInPicture.bind(call: call) { [weak self] in (self?.spotlightTileID, self?.isSpotlightTileExact ?? false) }
    }
    
    private var preferredBuiltInOutput: CallAudioOutput?
    
    public func setLoudspeaker(_ enabled: Bool) {
        do {
            try CallAudioSessionConfigurator.setLoudspeaker(enabled)
            preferredBuiltInOutput = enabled ? .speaker : .receiver
        } catch {
            log(.warning, "could not switch the audio output: \(error)")
        }
        refreshAudioRoute()
    }
    
    public func selectAudioOutput(_ output: CallAudioOutput) {
        do {
            try CallAudioSessionConfigurator.selectAudioOutput(output)
            preferredBuiltInOutput = output.isBuiltIn ? output : nil
        } catch {
            log(.warning, "could not switch the audio output to \(output.kind): \(error)")
        }
        refreshAudioRoute()
    }
    
    /// Re-reads the route. Logged only when the system changed it, with the ports as the session
    /// names them: that is how a CarPlay route gets diagnosed, from a host's logs after a drive.
    private func refreshAudioRoute(reason: AVAudioSession.RouteChangeReason? = nil) {
        let route = CallAudioSessionConfigurator.audioOutputs(hasReceiver: UIDevice.current.userInterfaceIdiom == .phone)
        audioOutputs = route.outputs
        audioOutput = route.current
        isLoudspeaker = CallAudioSessionConfigurator.isLoudspeaker
        if let reason {
            log(.info, "audio route changed (\(reason.rawValue)): \(CallAudioSessionConfigurator.routeDescription), offering \(route.outputs.map { "\($0.kind)" }), current \(route.current.map { "\($0.kind)" } ?? "none")")
        }
        updateProximityMonitoring()
    }
    
    /// A call on the earpiece is held to the ear, so the screen goes dark and ignores touches there,
    /// or a cheek hangs up or mutes. Element X's web call screen does the same. Not on any other
    /// output, where the phone is looked at.
    static func isProximityMonitored(isInCall: Bool, output: CallAudioOutput?) -> Bool {
        isInCall && output?.kind == .receiver
    }
    
    /// Whether this controller turned the sensor on, and so owes turning it off.
    private var isMonitoringProximity = false
    
    /// The sensor's new state, or nil to leave it alone. Compared with what this controller set
    /// rather than with the device: the sensor is shared, other code may own it between calls, and a
    /// host keeps a controller per account, so an idle one reading the device turned the sensor off
    /// under another's earpiece call on every route change.
    static func proximityMonitoringChange(isMonitoring: Bool, isInCall: Bool, output: CallAudioOutput?) -> Bool? {
        let isMonitored = isProximityMonitored(isInCall: isInCall, output: output)
        return isMonitored != isMonitoring ? isMonitored : nil
    }
    
    private func updateProximityMonitoring() {
        // Nobody holds a lobby to their ear (045 C2).
        guard let isMonitored = Self.proximityMonitoringChange(isMonitoring: isMonitoringProximity,
                                                               isInCall: isInCall && connection != .lobby,
                                                               output: audioOutput) else { return }
        isMonitoringProximity = isMonitored
        UIDevice.current.isProximityMonitoringEnabled = isMonitored
        log(.info, "proximity monitoring \(isMonitored ? "on" : "off")")
    }
    
    // MARK: - System audio session
    
    private enum AudioSessionState {
        case waiting, active, deactivated
    }
    
    private var selfManagedAudio: CallAudioSessionGeneration?
    private var audioSessionState: AudioSessionState = .waiting
    private var isSystemInterrupted = false
    private var isMediaSuspended: Bool {
        isSystemInterrupted || audioSessionState == .deactivated
    }
    
    private func resetInterruptionForNewCall() {
        isSystemInterrupted = false
        isCallKitHeld = false
        // Activation can span calls. A deactivation from the previous call cannot put this one on hold.
        if audioSessionState == .deactivated {
            audioSessionState = .waiting
        }
    }
    
    /// Suspends capture and playback while another call or system audio owns the device.
    /// The host reports availability independently of CallKit's audio session callbacks.
    public func setSystemInterrupted(_ interrupted: Bool, isHeldByCallKit: Bool = false) {
        guard isInCall, !isEnding, !isEndingCall else { return }
        let held = interrupted && isHeldByCallKit
        if isCallKitHeld != held {
            isCallKitHeld = held
            recordPickupStage(.callKitHoldChanged(isHeld: held))
        }
        guard isSystemInterrupted != interrupted else { return }
        isSystemInterrupted = interrupted
        updateMediaAvailability()
    }
    
    /// Asks the host's CallKit session to take a held call off hold.
    public func resumeHeldCall() {
        guard isInCall, !isEnding, !isEndingCall, isCallKitHeld, let roomID = room?.roomID else { return }
        system.resumeCall(roomID: roomID)
    }
    
    /// The system activated the audio session. It may happen before or after media connects, so the
    /// engine starts from whichever comes second.
    func audioSessionDidActivate() {
        audioSessionState = .active
        if isInCall {
            hasReportedAudioSessionActivated = true
            recordPickupStage(.audioSessionActivated)
        }
        updateMediaAvailability()
    }
    
    func audioSessionDidDeactivate() {
        audioSessionState = .deactivated
        if isInCall {
            recordPickupStage(.audioSessionDeactivated)
        }
        updateMediaAvailability()
    }
    
    private func updateMediaAvailability() {
        guard isInCall, !isEnding, !isEndingCall else { return }
        call?.setSystemInterrupted(isMediaSuspended)
        if isMediaSuspended {
            rtcCall?.stopAudio()
        } else {
            startAudioIfReady()
        }
    }
    
    /// A video call is looked at, not held to an ear, so it starts on the loudspeaker. A headset
    /// still wins over both built-in outputs when one is connected. Video as the attempt settled it,
    /// never the camera's state: a video call joined with the camera off is still on the speaker
    /// (045 R54, C10).
    private func startAudioIfReady() {
        guard isAudioEnabled, audioSessionState == .active, !isMediaSuspended, !isEnding, !isEndingCall, let rtcCall else { return }
        rtcCall.startAudio()
        refreshAudioRoute()
        if let route = Self.routeToRestore(preference: preferredBuiltInOutput, current: audioOutput, outputs: audioOutputs, video: (settledIntent ?? rtcCall.intent) == .video) {
            do {
                try CallAudioSessionConfigurator.selectAudioOutput(route)
            } catch {
                log(.warning, "could not restore the audio route: \(error)")
            }
            refreshAudioRoute()
        }
    }
    
    /// Keep a headset selected by the system. The video default applies only without a user choice.
    static func routeToRestore(preference: CallAudioOutput?, current: CallAudioOutput?, outputs: [CallAudioOutput], video: Bool) -> CallAudioOutput? {
        guard let current, current.isBuiltIn,
              let target = preference ?? (video ? .speaker : nil), target.isBuiltIn,
              target != current, outputs.contains(target) else { return nil }
        return target
    }
    
    // MARK: - Private
    
    /// The join in flight, cancelled by ``endCall(leave:)``. Joining takes seconds and a hang-up can
    /// land anywhere inside it; without this the join carried on, published camera and microphone
    /// into a session nobody owned any more, and the app kept both open with no screen left to stop
    /// them.
    ///
    /// A step that throws after the cancel is not a failure, so every catch in the join checks for
    /// the cancel before failing. The cancel is usually why it threw: the wait for the room gives up
    /// on it with `roomNotReady`, and a join or a media connection still in flight has the room or
    /// the call torn down under it by `endCall`. By then `endCall` has ended the call, so failing it
    /// turned `.ended(.left)` into `.failed` and ended the call a second time, and that was the next
    /// call if the host had started one on `.ended`. Nothing needs tearing down there either: a step
    /// that threw made nothing, and `endCall` released what the steps before it made.
    var runTask: Task<Void, Never>?
    
    func fail(_ message: String, diagnostic: String? = nil, generation: UUID) {
        fail(.other(message), diagnostic ?? message, reporting: .failed(.other, .media, .unknown), generation: generation)
    }
    
    private func fail(_ message: String, reporting reported: ElementCallAnalyticsReporter.JoinFailure, generation: UUID) {
        fail(.other(message), message, reporting: reported, generation: generation)
    }
    
    /// A failure on the way into the call. In the MSC format it may be the homeserver lacking what
    /// MSC needs, so it says so (043 R18); never by retrying in Room state, which would split the
    /// call (038 R45). A timeout is a slow homeserver, not a format, and stays what it is.
    ///
    /// `reported` is the analytics' classification, from where the error was caught: the screen's
    /// failure is not the cause, since the MSC format folds several causes into one (044 C7).
    func failJoin(_ failure: ElementCallFailure,
                  _ message: String? = nil,
                  reporting reported: ElementCallAnalyticsReporter.JoinFailure, generation: UUID) {
        let detail = message ?? {
            if case .other(let text) = failure {
                text
            } else {
                "\(failure)"
            }
        }()
        guard joiningFormat == .msc, failure != .joinTimedOut else {
            fail(failure, detail, reporting: reported, generation: generation)
            return
        }
        fail(.mscJoinFailed(detail), "MSC join failed: \(detail)", reporting: reported, generation: generation)
    }
    
    /// `reported` is required, with no default: every failure site says what the analytics count it
    /// as, so none falls to `other` by omission (044 R16).
    private func fail(_ failure: ElementCallFailure,
                      _ message: String? = nil,
                      reporting reported: ElementCallAnalyticsReporter.JoinFailure, generation: UUID) {
        // A refused microphone fails synchronously, before the joining state.
        guard !Task.isCancelled, callGeneration == generation, !isEndingCall, !isEnding,
              isInCall || (failure == .microphoneRefused && room != nil) else { return }
        reporter.joinFailed(reported)
        log(.error, message ?? "call failed: \(failure)")
        isTeardownPending = true
        connection = .failed(failure)
        beginEnding(.left)
    }
    
    /// A failure has ended the call and its screen stays up to say why, until ``hangUp()`` closes
    /// it. Held here rather than left to the host because every host would otherwise dismiss on
    /// ``ElementCallControllerAction/ended`` as before, and the reason would flash and go.
    private var isHoldingFailure = false
    
    /// The call's end has started. A hang-up, a failure and the core's own end can each land while
    /// it runs, and a second teardown sent `.ended` and the system's end twice, or ended the call a
    /// host had started on the first `.ended`. Reset by ``startCall(_:room:)``, never by the end.
    var isEnding = false
    
    /// A hang-up landed while the call was ending: a failure then closes rather than being held.
    private var isCloseRequested = false
    
    /// Starts the call's end, once per call. Synchronous, so two hang-ups in the same turn still end
    /// the call once.
    private func beginEnding(_ reason: MatrixRTCEndReason) {
        guard room != nil, !isEnding else { return }
        isEnding = true
        let generation = callGeneration
        let endingCall = rtcCall
        endingCall?.isRingingConfirmed = false
        onCallEnding?(endingCall?.reachedEnd ?? reason)
        Task { [weak self] in
            guard let self, callGeneration == generation, rtcCall === endingCall else { return }
            await endCall(reason)
        }
    }
    
    /// Tears down what a join produced after the call was ended under it. Leaving is idempotent, so a
    /// call that already left costs nothing to leave again.
    private func abandon(rtcCall: MatrixRTCCall, call: MatrixRTCMediaSession? = nil, roomID: String) async {
        log(.info, "join of \(roomID) was cancelled, releasing what it set up")
        await call?.disconnect()
        await rtcCall.leave()
        // A cancelled join can finish after a replacement starts; only its own room may close.
        if self.rtcCall === rtcCall {
            await shutDownRoom()
        }
        call?.onFirstRemoteAudioDecoded = nil
        rtcCall.setOnAudioEngineStarted(nil)
        rtcCall.setOnAudioEngineWaitingForInput(nil)
        await rtcCall.releaseAudio()
        if self.call === call {
            self.call = nil
        }
        if self.rtcCall === rtcCall {
            self.rtcCall = nil
        }
    }
    
    /// Last, after the leave: the leave goes out through the room.
    private func shutDownRoom() async {
        let rtcRoom = rtcRoom
        self.rtcRoom = nil
        await rtcRoom?.shutdown()
    }
    
    private func endCall(_ reason: MatrixRTCEndReason) async {
        guard !isEndingCall, let roomID = room?.roomID else { return }
        isEndingCall = true
        isTeardownPending = false
        isMediaPublicationReady = false
        reporter.ended(reason)
        log(.info, "ending call in \(roomID): \(reason)")
        runTask?.cancel()
        runTask = nil
        eventsTask?.cancel()
        eventsTask = nil
        peerMediaTask?.cancel()
        peerMediaTask = nil
        membershipTask?.cancel()
        membershipTask = nil
        statusTask?.cancel()
        statusTask = nil
        signallingTask?.cancel()
        signallingTask = nil
        followedSignalling = .reachable
        interruptionsTask?.cancel()
        interruptionsTask = nil
        interruptionHoldTask?.cancel()
        interruptionHoldTask = nil
        interruptions = []
        pictureInPicture.unbind()
        lobby?.close()
        lobby = nil
        isMediaHandoverPending = false
        let shouldEndSystemCall = isSystemCallClaimed || !isOpenedOnLobby
        
        let endedCall = rtcCall
        // Read before the connection is overwritten below: a failure we showed is a failure to the
        // system too, whatever the leave that followed it.
        let systemReason: ElementCallEndReason = if case .failed = connection {
            .failed
        } else {
            Self.systemReason(for: reason)
        }
        call?.onFirstRemoteAudioDecoded = nil
        await call?.disconnect()
        if let rtcCall {
            if reason == .left {
                let result = await rtcCall.leave()
                lastDeparture = .init(roomID: roomID, result: result)
            } else {
                await rtcCall.mediaSession?.disconnect()
            }
        }
        await shutDownRoom()
        await lobbyRoomForJoin?.shutdown()
        lobbyRoomForJoin = nil
        localCamera?.stop()
        call = nil
        rtcCall = nil
        spotlightTileID = nil
        isSpotlightTileExact = false
        
        if case .connectionClosed(let loss, let message) = reason {
            log(.error, "connection lost (\(loss)): \(message)")
            connection = .failed(Self.failure(forLoss: loss, message: message, format: joiningFormat))
        } else if case .failed = connection {
            // Keep the failure visible until the screen is dismissed.
        } else {
            connection = .ended(reason)
        }
        connectedAt = nil
        hasConnectedToCall = false
        updateProximityMonitoring()
        // The screen closes now (030 R13), and the audio after it: a decline's or a timeout's sound
        // plays to its end first (R25), and the system call ends with it, since ending that is
        // what takes the audio session away. A failure keeps it up instead, brought back from a
        // minimized call if need be, since the reason is on the call screen (034 R27).
        let endedGeneration = callGeneration
        let endedAudio = selfManagedAudio
        selfManagedAudio = nil
        if endedAudio != nil {
            audioSessionState = .waiting
        }
        isEndingCall = false
        if case .failed(.other) = connection, !isOpenedOnLobby {
            actionsSubject.send(.ended)
        } else if case .failed = connection, !isCloseRequested {
            isHoldingFailure = true
            if !isMaximized {
                restore()
                actionsSubject.send(.restoreRequested)
            }
        } else {
            actionsSubject.send(.ended)
        }
        endedCall?.setOnAudioEngineStarted(nil)
        endedCall?.setOnAudioEngineWaitingForInput(nil)
        await endedCall?.releaseAudio()
        if shouldEndSystemCall {
            if callGeneration != endedGeneration, room?.roomID == roomID {
                system.retireReplacedCall(roomID: roomID)
            } else {
                system.endCall(roomID: roomID, reason: systemReason)
            }
        }
        // Dismissal may have started another call. Release only this call's audio ticket.
        if let endedAudio {
            await CallAudioSessionConfigurator.deactivateAsync(endedAudio)
        }
        guard callGeneration == endedGeneration else { return }
        isCallKitHeld = false
    }
    
    /// Back to idle once the screen has gone; a new call can start.
    public func reset() {
        guard !isInCall, !isTeardownPending else { return }
        isMediaPublicationReady = false
        connectedAt = nil
        hasConnectedToCall = false
        isHoldingFailure = false
        callData = nil
        room = nil
        joiningFormat = nil
        settledIntent = nil
        localCamera = nil
        isOpenedOnLobby = false
        connection = .idle
    }
    
    /// Previews and tests only: shows a state without joining anything.
    /// `connectedAt` is defaulted because only a joined call normally has one, and it is offered at
    /// all so the minimized bar's duration timer is reachable without one: it is the single branch
    /// of that view no preview, snapshot or harness could otherwise draw.
    func setPreviewState(callData: ElementCallData,
                         room: any ElementCallRoomContextProtocol,
                         connection: ElementCallConnection,
                         connectedAt: Date? = nil,
                         call: MatrixRTCMediaSession? = nil,
                         rtcCall: MatrixRTCCall? = nil,
                         joiningFormat: MatrixRTCMembershipFormat? = nil) {
        generationID.withLock { $0 = UUID() }
        let pickupClock = clock
        pickupStopwatch = stopwatch(pickupClock)
        hasReportedOwnMediaConnected = false
        hasReportedAudioSessionActivated = false
        hasReportedAudioEngineWaiting = false
        hasReportedAudioEngineStarted = false
        hasReportedFirstRemoteAudio = false
        hasRemoteRingingReceipt = false
        preferredBuiltInOutput = nil
        isEnding = false
        resetInterruptionForNewCall()
        isEndingCall = false
        isTeardownPending = false
        self.callData = callData
        // Tests may join from here: freeze the room's kind just as `startCall` does.
        joiningIsDirect = room.isDirect
        self.joiningFormat = joiningFormat
        self.room = room
        self.connection = connection
        isMediaPublicationReady = connection == .connected
        self.connectedAt = connectedAt
        hasConnectedToCall = connection == .connected || connectedAt != nil
        self.call = call
        self.rtcCall = rtcCall
        call?.reactionsMode = reactionsMode
        // The same seed `startCall` makes, so a preview of a connecting call draws the controls a
        // real one would: the camera reads as on for a video call from the moment it is joining,
        // which is what it will join with.
        settledIntent = callData.intent ?? .video
        pendingCameraEnabled = settledIntent == .video && permissions.permission(for: .camera) != .refused
    }
}

extension ElementCallController {
    func runCall(_ callData: ElementCallData, room: any ElementCallRoomContextProtocol, generation: UUID) async {
        guard isCurrentCall(generation) else { return }
        // Before claiming the system call or publishing membership: a refusal leaves neither behind.
        recordPickupStage(.microphonePermissionChecked)
        switch permissions.permission(for: .microphone) {
        case .granted:
            break
        case .refused:
            // The permission can settle between startCall's synchronous check and this task.
            fail(.microphoneRefused, reporting: .permissionRefused, generation: generation)
            return
        case .notAsked:
            log(.info, "asking for the microphone")
            recordPickupStage(.microphonePermissionRequested)
            isAwaitingMicrophone = true
            let granted = await permissions.request(.microphone)
            // A late answer belongs to this generation, never the call that replaced it.
            guard isCurrentCall(generation) else { return }
            isAwaitingMicrophone = false
            guard granted else {
                fail(.microphoneRefused, reporting: .permissionRefused, generation: generation)
                return
            }
            recordPickupStage(.microphonePermissionGranted)
        }
        
        log(.info, "joining \(room.roomID)")
        let scriptedMedia: MatrixRTCMediaSession?
        let rtcCall: MatrixRTCCall
        if let scriptedJoin {
            // No room to ask, so the host's intent, else video.
            settledIntent = settledIntent ?? callData.intent ?? .video
            seedCameraFromSettledIntent()
            await claimSystemCall(for: callData, room: room, generation: generation)
            guard isCurrentCall(generation) else { return }
            do {
                (rtcCall, scriptedMedia) = try await scriptedJoin()
            } catch {
                guard isCurrentCall(generation) else { return }
                fail("Scripted join failed: \(error)", reporting: .failed(.other, .homeserver, .unknown), generation: generation)
                return
            }
            guard isCurrentCall(generation) else {
                await abandon(rtcCall: rtcCall, call: scriptedMedia, roomID: room.roomID)
                return
            }
            self.rtcCall = rtcCall
        } else {
            guard let joined = await joinCall(for: callData, room: room, generation: generation) else { return }
            rtcCall = joined
            scriptedMedia = nil
        }
        guard isCurrentCall(generation), self.rtcCall === rtcCall else { return }
        rtcCall.setOnAudioEngineStarted { [weak self, weak rtcCall] in
            Task { @MainActor [weak self, weak rtcCall] in
                guard let self, let rtcCall, isCurrentCall(generation), self.rtcCall === rtcCall, !hasReportedAudioEngineStarted else { return }
                hasReportedAudioEngineStarted = true
                recordPickupStage(.audioEngineStarted)
            }
        }
        rtcCall.setOnAudioEngineWaitingForInput { [weak self, weak rtcCall] in
            Task { @MainActor [weak self, weak rtcCall] in
                guard let self, let rtcCall, isCurrentCall(generation), self.rtcCall === rtcCall, !hasReportedAudioEngineWaiting else { return }
                hasReportedAudioEngineWaiting = true
                recordPickupStage(.audioEngineWaitingForInput)
            }
        }
        // No correction from the joined call's intent: the attempt settled it before the join, and
        // what the user left the camera at is what joins (045 C6, R15).
        follow(rtcCall, roomID: room.roomID)
        // From the join rather than from media: the ring goes out now, and its ringback with it.
        await activateAudio(generation: generation)
        guard isCurrentCall(generation), self.rtcCall === rtcCall else { return }
        
        recordPickupStage(.mediaAttachStarted)
        let call: MatrixRTCMediaSession
        do {
            if let scriptedMedia {
                call = scriptedMedia
            } else {
                call = try await rtcCall.connectMedia(isSFUFallbackEnabled: options.isSFUFallbackEnabled,
                                                      allowsLiveKitGetToken: allowsLiveKitGetToken,
                                                      camera: localCamera)
            }
        } catch {
            guard isCurrentCall(generation), self.rtcCall === rtcCall else { return }
            failJoin(.other(style.strings.callMediaFailed), "Media failed: \(error)",
                     reporting: .failed(.other, .media, .unknown), generation: generation)
            return
        }
        recordPickupStage(.mediaAttached)
        // Before anything else: from here on the session is handling the core's events.
        call.participantCapForJoinLeaveSounds = options.participantCapForJoinLeaveSounds
        call.reactionsMode = reactionsMode
        call.videoCodec = MatrixRTCClient.supportedVideoCodecs().contains(videoCodec) ? videoCodec : .auto
        guard !Task.isCancelled, self.rtcCall === rtcCall, !isEndingCall, isInCall else {
            await abandon(rtcCall: rtcCall, call: call, roomID: room.roomID)
            return
        }
        isMediaHandoverPending = true
        installMediaSession(call)
        
        await publishMedia(on: call, rtcCall: rtcCall, room: room)
        if isCurrentCall(generation), self.call === call {
            isMediaHandoverPending = false
        }
    }
    
    /// Configures the audio session and claims the system call, after the microphone is answered.
    func claimSystemCall(for callData: ElementCallData, room: any ElementCallRoomContextProtocol, generation: UUID) async {
        guard isCurrentCall(generation) else { return }
        recordPickupStage(.systemCallClaimStarted)
        // Claim before membership: its echo must not be mistaken for an answer on another device.
        if isAudioEnabled {
            do {
                try await Task.detached(priority: .userInitiated) { try CallAudioSessionConfigurator.configure() }.value
            } catch {
                log(.warning, "could not configure the audio session: \(error)")
            }
        }
        guard isCurrentCall(generation) else { return }
        isSystemCallClaimed = true
        await system.startCall(roomID: room.roomID, displayName: room.displayName, isVideo: (settledIntent ?? callData.intent) != .audio)
        guard isCurrentCall(generation) else { return }
        recordPickupStage(.systemCallClaimed)
        // A mute made in the lobby, which had no system call to tell (045 R46): without this the
        // system's call UI would show a microphone on that the user turned off.
        if isOpenedOnLobby {
            system.setMicrophoneEnabled(!pendingMicrophoneMuted, roomID: room.roomID)
        }
    }
    
    /// Claims the system call, opens the room and joins its call, which puts our membership out.
    func joinCall(for callData: ElementCallData,
                  room: any ElementCallRoomContextProtocol,
                  generation: UUID) async -> MatrixRTCCall? {
        guard isCurrentCall(generation) else { return nil }
        // The user's, from Developer options, and nobody else's (043 R13); Room state until changed.
        // Read once: the call keeps it whatever the setting does meanwhile (R14).
        let format = membershipFormat
        joiningFormat = format
        log(.info, "joining with membership format \(format)")
        
        guard let rtcRoom = await openRoomWhileClaimingSystemCall(for: callData, room: room, format: format, generation: generation) else {
            return nil
        }
        recordPickupStage(.roomSeeded)
        self.rtcRoom = rtcRoom
        
        // Skipped, with no intent from the host: the room settles it now, before the join (045 C24).
        if settledIntent == nil {
            do {
                let intent = try await rtcRoom.callIntent(requested: callData.intent)
                guard isCurrentCall(generation) else { return nil }
                settledIntent = intent
            } catch {
                guard isCurrentCall(generation) else { return nil }
                log(.warning, "could not read the call's intent, joining as video: \(error)")
                settledIntent = .video
            }
            seedCameraFromSettledIntent()
        }
        guard isCurrentCall(generation) else { return nil }
        
        recordPickupStage(.membershipJoinStarted)
        let rtcCall: MatrixRTCCall
        do {
            // The DM decision the attempt reported, not a second read of the room (044 C10). The
            // settled intent goes with every join, notifying or not, so our membership states it
            // and the core does not settle it again (045 C6).
            let kind = Self.kind(isStartingCall: callData.isStartingCall,
                                 lobbyLabel: joinedLobbyLabel,
                                 intent: settledIntent ?? .video,
                                 isDirect: joiningIsDirect)
            rtcCall = try await rtcRoom.joinCall(kind: kind, intent: settledIntent)
        } catch {
            if isCurrentCall(generation) {
                let reported = ElementCallAnalyticsReporter.JoinFailure.forJoinError(error)
                switch error as? MatrixRTCError {
                case .joinTimedOut:
                    fail(.joinTimedOut, reporting: reported, generation: generation)
                case .joinRefused(let errorCode, let reason):
                    failJoin(.joinRefused, "Join refused: \(errorCode ?? "no code") \(reason)", reporting: reported, generation: generation)
                default:
                    failJoin(.other(style.strings.callJoinFailed), "Join failed: \(error)", reporting: reported, generation: generation)
                }
            } else {
                await rtcRoom.shutdown()
            }
            return nil
        }
        guard isCurrentCall(generation) else {
            await rtcCall.leave()
            await rtcRoom.shutdown()
            return nil
        }
        recordPickupStage(.membershipJoined)
        self.rtcCall = rtcCall
        return rtcCall
    }
    
    /// Whether the core ends `rtcCall` within `grace`: the status follower then shows why.
    private func callEnds(_ rtcCall: MatrixRTCCall, within grace: Duration) async -> Bool {
        let step = Duration.milliseconds(50)
        var waited = Duration.zero
        while true {
            if case .ended = rtcCall.status {
                return true
            }
            guard waited < grace, !Task.isCancelled, self.rtcCall === rtcCall, !isEndingCall else {
                return false
            }
            // On the injected clock, so a test's manual clock drives the wait.
            try? await clock.sleep(for: step)
            waited += step
        }
    }
    
    /// Publish the microphone before asking for the camera. Connection still follows the core:
    /// publishing our own media does not mean the other person answered a ringing Direct call.
    func publishMedia(on call: MatrixRTCMediaSession,
                      rtcCall: MatrixRTCCall,
                      room: any ElementCallRoomContextProtocol,
                      prepareAudio: (() -> Void)? = nil,
                      cameraAccess: (() async -> Bool)? = nil) async {
        let generation = callGeneration
        guard isCurrentCall(generation), self.call === call, !call.hasEnded else { return }
        if let prepareAudio {
            prepareAudio()
        } else {
            await activateAudio(generation: generation)
            guard isCurrentCall(generation), self.call === call, !call.hasEnded else { return }
        }
        // Read current control intent rather than the fresh media session's initial defaults.
        recordPickupStage(.microphonePublishStarted)
        do {
            try await call.publishMicrophone(muted: pendingMicrophoneMuted)
        } catch {
            guard isCurrentCall(generation), self.call === call, !call.hasEnded else { return }
            // The core may be ending under a failed publish; its reason wins over a microphone error.
            if await callEnds(rtcCall, within: Self.publishFailureGrace) {
                log(.info, "publishing the microphone failed as the call ended: \(error)")
                return
            }
            guard isCurrentCall(generation), self.call === call, !call.hasEnded else { return }
            fail(.other(style.strings.microphoneStartFailed), "Microphone failed: \(error)",
                 reporting: .failed(.microphoneFailed, .media, .mediaConnection), generation: generation)
            return
        }
        guard isCurrentCall(generation), self.call === call, !call.hasEnded else {
            await abandon(rtcCall: rtcCall, call: call, roomID: room.roomID)
            return
        }
        recordPickupStage(.microphonePublished)
        if reporter.microphonePublished(memberCount: rtcCall.memberCount) {
            recordPickupStage(.connected)
        }
        log(.info, "connected as \(call.localMemberID)")
        completeMediaStartup(on: call, roomID: room.roomID)
        if pendingCameraEnabled {
            // Camera permission and capture cannot hold an otherwise connected audio call open.
            let requestID = cameraPermissionRequestID
            let hasAccess: Bool
            if let cameraAccess {
                hasAccess = await cameraAccess()
            } else if permissions.permission(for: .camera) == .granted {
                hasAccess = true
            } else {
                hasAccess = await permissions.request(.camera)
            }
            guard isCurrentCall(generation), self.call === call, !call.hasEnded,
                  cameraPermissionRequestID == requestID else { return }
            guard hasAccess else {
                pendingCameraEnabled = false
                return
            }
            guard pendingCameraEnabled else { return }
            await applyCameraEnabled(true, on: call)
        }
    }
    
    func installMediaSession(_ call: MatrixRTCMediaSession) {
        let generation = callGeneration
        isMediaPublicationReady = false
        peerMediaTask?.cancel()
        peerMediaTask = nil
        self.call = call
        call.onFirstRemoteAudioDecoded = { [weak self, weak call] in
            guard let self, let call, isCurrentCall(generation), self.call === call, !hasReportedFirstRemoteAudio else { return }
            hasReportedFirstRemoteAudio = true
            recordPickupStage(.firstRemoteAudioDecoded)
        }
        call.setSystemInterrupted(isMediaSuspended)
        observeMediaSession(call)
        bindPictureInPictureIfEnabled(call)
    }
    
    func observeMediaSession(_ call: MatrixRTCMediaSession) {
        eventsTask?.cancel()
        eventsTask = Task { [weak self] in
            for await event in call.events {
                guard !Task.isCancelled, let self, self.call === call else { return }
                handle(event, from: call)
            }
        }
        guard joiningIsDirect, connectedAt == nil else { return }
        let generation = callGeneration
        peerMediaTask = observeCallChanges { [weak self, weak call] in
            guard let self, let call, isCurrentCall(generation), self.call === call else { return }
            _ = call.tiles.order
            recordConnectedAtIfReady(on: call, groupSince: nil)
        }
    }
    
    private func recordConnectedAtIfReady(on call: MatrixRTCMediaSession, groupSince: Date?) {
        guard connectedAt == nil, !call.hasEnded, !isEndingCall, isInCall, connection == .connected,
              isMediaPublicationReady, !call.isOwnMediaDegraded, case .connected = rtcCall?.status else { return }
        if joiningIsDirect {
            guard call.hasRemotePublication(excluding: ownUserID) else { return }
            connectedAt = now()
            peerMediaTask?.cancel()
            peerMediaTask = nil
        } else {
            connectedAt = groupSince ?? now()
        }
    }
    
    func completeMediaStartup(on call: MatrixRTCMediaSession, roomID: String) {
        guard !Task.isCancelled, self.call === call, !call.hasEnded, !isEndingCall,
              isInCall, room?.roomID == roomID else { return }
        isMediaPublicationReady = true
        updateOwnMediaConnection(on: call, roomID: roomID)
    }
    
    func handle(_ event: MatrixRTCCallEvent, from call: MatrixRTCMediaSession) {
        guard !Task.isCancelled, self.call === call, !isEndingCall, isInCall else { return }
        switch event {
        case .participantJoined(_, _, let count), .participantLeft(_, let count):
            reporter.participants(count)
        case .streamStarted(_, let kind),
             .streamMuted(_, let kind),
             .streamUnmuted(_, let kind):
            if kind != .data {
                recordConnectedAtIfReady(on: call, groupSince: nil)
            }
        case .ownMediaConnectionDegraded:
            guard let roomID = room?.roomID else { return }
            updateOwnMediaConnection(on: call, roomID: roomID)
        default:
            // Aggregate degradation includes remote transports; it is not our connection state.
            break
        }
    }
    
    private func updateOwnMediaConnection(on call: MatrixRTCMediaSession, roomID: String) {
        guard !Task.isCancelled, self.call === call, !call.hasEnded, !isEndingCall,
              isInCall, room?.roomID == roomID else { return }
        // Read current health: buffered obsolete events must not replay an outage after recovery.
        if call.isOwnMediaDegraded {
            guard connection == .connected else { return }
            connection = .connectingMedia
            system.reportDisconnected(roomID: roomID)
        } else {
            guard isMediaPublicationReady, connection == .connectingMedia,
                  case .connected = rtcCall?.status else { return }
            connection = .connected
            hasConnectedToCall = true
            recordConnectedAtIfReady(on: call, groupSince: nil)
            reportOwnMediaConnected(memberCount: rtcCall?.memberCount ?? 0)
            refreshAudioRoute()
            system.reportConnected(roomID: roomID)
        }
    }
    
    func applyCameraEnabled(_ enabled: Bool, on call: MatrixRTCMediaSession) async {
        guard !Task.isCancelled, self.call === call, !call.hasEnded, !isEndingCall, isInCall else { return }
        do {
            try await call.setCameraEnabled(enabled)
        } catch {
            guard !Task.isCancelled, self.call === call, !call.hasEnded, !isEndingCall, isInCall else { return }
            log(.warning, "could not \(enabled ? "enable" : "disable") the camera: \(error)")
            errorMessage = "The camera could not \(enabled ? "start" : "stop"). \(Self.describe(error))"
        }
    }
}

extension ElementCallController {
    /// The host has authenticated a peer receipt for this attempt's invitation.
    /// The receipt can arrive before the join returns its call.
    public func confirmRemoteRinging() {
        guard isInCall, !isEnding, joiningIsDirect, callData?.isStartingCall == true,
              !hasConnectedToCall, connectedAt == nil, !hasRemoteRingingReceipt else { return }
        hasRemoteRingingReceipt = true
        rtcCall?.isRingingConfirmed = true
        guard let rtcCall, case .calling(let callee, let ring, _) = rtcCall.status else { return }
        connection = .calling(callee: callee, ring: ring)
    }
    
    /// The connection follows the core from the join on.
    func followSignalling() {
        signallingTask?.cancel()
        let updates = rtcClient.signallingUpdates()
        signallingTask = Task { [weak self] in
            for await health in updates {
                guard let self, !Task.isCancelled else { return }
                if health != followedSignalling {
                    log(.info, "signalling \(health)")
                    followedSignalling = health
                }
            }
        }
    }
    
    func followInterruptions() {
        interruptionsTask?.cancel()
        interruptionsTask = observeCallChanges { [weak self] in
            guard let self else { return }
            hold(currentInterruptions)
        }
    }
    
    private var currentInterruptions: [ElementCallInterruption] {
        ElementCallInterruption.entries(signalling: signalling, record: call?.interruptions)
    }
    
    /// Publishes `entries` once something has been interrupted for the hold, and at once while
    /// the list is already up or when nothing is.
    private func hold(_ entries: [ElementCallInterruption]) {
        if entries.isEmpty {
            interruptionHoldTask?.cancel()
            interruptionHoldTask = nil
            if !interruptions.isEmpty {
                interruptions = []
            }
        } else if !interruptions.isEmpty {
            if entries != interruptions {
                interruptions = entries
            }
        } else if interruptionHoldTask == nil {
            interruptionHoldTask = clock.schedule(after: Self.interruptionHold) { [weak self] in
                guard let self else { return }
                interruptionHoldTask = nil
                interruptions = currentInterruptions
            }
        }
    }
    
    /// The connection follows the core from the join on.
    func follow(_ rtcCall: MatrixRTCCall, roomID: String) {
        let generation = callGeneration
        rtcCall.isRingingConfirmed = hasRemoteRingingReceipt
        apply(rtcCall.status, roomID: roomID)
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            for await status in rtcCall.statusUpdates {
                guard !Task.isCancelled, let self, self.rtcCall === rtcCall, callGeneration == generation else { return }
                apply(status, roomID: roomID)
            }
        }
    }
    
    /// A failure is ours and is kept.
    private func apply(_ status: MatrixRTCCallStatus, roomID: String) {
        guard isInCall, !isEnding, !isEndingCall, room?.roomID == roomID else { return }
        switch status {
        case .connecting:
            connection = .connectingMedia
        case .calling(let callee, let ring, let media):
            connection = .calling(callee: callee, ring: hasRemoteRingingReceipt ? ring : .sending)
            // Our own media up while it rings: a DM connects here, not at the pickup (044 R8).
            if case .connected = media {
                reportOwnMediaConnected(memberCount: rtcCall?.memberCount ?? 0)
            }
        case .connected(let since, _):
            // The core can report pickup before attachment, during publication or during an
            // outage. In each case the last readiness event must be able to finish the join.
            guard let call, !call.hasEnded, isMediaPublicationReady, !call.isOwnMediaDegraded else {
                // Transport timing is independent of the microphone and the system call timer.
                if let call, !call.hasEnded, !call.isOwnMediaDegraded {
                    reportOwnMediaConnected(memberCount: rtcCall?.memberCount ?? 0)
                }
                switch connection {
                case .calling, .joining: connection = .connectingMedia
                default: break
                }
                return
            }
            if connection == .connectingMedia {
                // Both readers can win the race, including on the very first connection.
                updateOwnMediaConnection(on: call, roomID: roomID)
                return
            }
            connection = .connected
            reportOwnMediaConnected(memberCount: rtcCall?.memberCount ?? 0)
            // Once: the system call connects at pickup and holds through a reconnect; a Direct
            // call's live timer waits for a remote account's media rather than early membership.
            if !hasConnectedToCall {
                hasConnectedToCall = true
                system.reportConnected(roomID: roomID)
            }
            recordConnectedAtIfReady(on: call, groupSince: since)
        case .ended(let reason):
            // From a different task than the status reader: teardown cancels that task.
            beginEnding(reason)
        }
    }
}

extension ElementCallController {
    /// Again at each call, not only in `init`: the store is the device's, and a host keeps a
    /// controller per account, so another controller may have changed it since.
    private func readPreferences() {
        showsReactions = preferences.showsReactions
        playsReactionSounds = preferences.playsReactionSounds
        membershipFormat = preferences.membershipFormat
        videoCodec = preferences.videoCodec
        allowsLiveKitGetToken = preferences.allowsLiveKitGetToken
        soundEffectsVolume = preferences.soundEffectsVolume
    }
    
    private func observeAudioRouteChanges() {
        // In `cancellables`, so it goes with the controller: a host keeps one per account and drops
        // it with the account, and the observer this replaced was never removed.
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .map { ($0.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init) }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] reason in
                self?.refreshAudioRoute(reason: reason)
            }
            .store(in: &cancellables)
    }
    
    func isCurrentCall(_ generation: UUID) -> Bool {
        !Task.isCancelled && callGeneration == generation && !isEndingCall && !isEnding && isInCall
    }
    
    /// A voice call follows the core's join intent unless the user already chose their camera.
    static func systemReason(for reason: MatrixRTCEndReason) -> ElementCallEndReason {
        switch reason {
        case .left: .local
        case .declined, .othersLeft, .empty, .slotClosed: .remoteEnded
        case .unanswered: .unanswered
        case .ringNotSent, .connectionClosed: .failed
        }
    }
    
    private static func describe(_ error: Error) -> String {
        if case MatrixRTCError.media(let message) = error {
            return message
        }
        return "\(error)"
    }
    
    /// The host's profile for whoever is on a tile. A member ID identifies a device rather than a
    /// person, so it goes through the participant list to find the user first. Falls back to a
    /// bare profile, because a member can be in the call before their room membership has loaded.
    public func profile(forMemberID memberID: String) -> ElementCallMemberProfile? {
        guard let call else { return nil }
        // The tile roster's references carry the user id for exactly this; our own tile is beside it.
        let userID = call.tiles.order.first { $0.id.memberID == memberID }?.userID
            ?? (call.ownTile?.memberID == memberID ? call.ownTile?.userID : nil)
            ?? call.participants.first { $0.memberID == memberID }?.userID
        guard let userID else { return nil }
        return room?.memberProfiles[userID]
            ?? ElementCallMemberProfile(userID: userID, displayName: nil, avatarURL: nil)
    }
    
    /// Forwards the caller's position rather than its own, or every line in this file would be
    /// attributed to the line below.
    func log(_ level: ElementCallLogLevel, _ message: String, file: String = #fileID, line: Int = #line) {
        logger?.log(level, message, file: file, line: line)
    }
    
    /// The failure a lost connection shows. In MSC, a homeserver without `get_token` is one that may
    /// lack what MSC needs, so it reads as the format's failure and offers Room state (043 R18,
    /// R18a). Matched by reason and format together: a Room state call whose transport names only an
    /// SFU `url` asks the same endpoint, and there the format is not the cause.
    static func failure(forLoss loss: MatrixRTCConnectionLossReason,
                        message: String,
                        format: MatrixRTCMembershipFormat?) -> ElementCallFailure {
        if loss == .tokenEndpointUnsupported, format == .msc {
            .mscJoinFailed("connection lost (\(loss)): \(message)")
        } else {
            .connectionLost(loss)
        }
    }
}

private extension ElementCallController {
    func activateAudio(generation: UUID) async {
        guard isCurrentCall(generation), isAudioEnabled else { return }
        // Where nothing else owns the session, we do: the simulator, and an iOS app on macOS,
        // where the host's system-call port is inert because CallKit is unavailable. Runtime
        // rather than `#if`, because an iOS-on-Mac binary is indistinguishable from an iOS one at
        // compile time.
        if CallAudioSessionConfigurator.isSelfActivating, selfManagedAudio == nil || audioSessionState != .active {
            let ticket = CallAudioSessionGeneration()
            selfManagedAudio = ticket
            do {
                try await CallAudioSessionConfigurator.activateAsync(ticket)
                guard isCurrentCall(generation) else { return }
                audioSessionState = .active
                hasReportedAudioSessionActivated = true
                recordPickupStage(.audioSessionActivated)
            } catch {
                log(.error, "could not activate the audio session: \(error)")
            }
        }
        guard isCurrentCall(generation) else { return }
        if audioSessionState == .active, !hasReportedAudioSessionActivated {
            hasReportedAudioSessionActivated = true
            recordPickupStage(.audioSessionActivated)
        }
        // The system usually activated the session while we were still joining.
        startAudioIfReady()
    }
}

extension Clock where Duration == Swift.Duration {
    /// Runs `body` on the main actor once `duration` has passed on this clock, unless cancelled
    /// first. The deadline is taken now, so a manual clock advanced before the task first runs
    /// still fires it.
    func schedule(after duration: Duration, _ body: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        let deadline = now.advanced(by: duration)
        return Task { @MainActor in
            try? await sleep(until: deadline, tolerance: nil)
            guard !Task.isCancelled else { return }
            body()
        }
    }
}

// MARK: - The next join's preferences

/// Out of the class body only to keep it under SwiftLint's length limit: in this file, so they still
/// write the properties whose setters are private.
public extension ElementCallController {
    /// Kept for the next join, and nothing else: a call in progress keeps its format (043 R14).
    /// Either format can be chosen; one the homeserver cannot carry fails that join (R18). A lobby
    /// reads the call in it again, since that is the call it will join (045 R52, C23).
    func setMembershipFormat(_ format: MatrixRTCMembershipFormat) {
        guard format != membershipFormat else { return }
        membershipFormat = format
        preferences.membershipFormat = format
        log(.info, "membership format \(format.rawValue) from the next join")
        lobby?.reload(format: format)
    }
    
    /// Kept for the next join; the call in progress keeps the codec it joined with (043 R16a).
    func setVideoCodec(_ codec: MatrixRTCVideoCodec) {
        guard codec != videoCodec else { return }
        videoCodec = codec
        preferences.videoCodec = codec
        log(.info, "video codec \(codec.rawValue) from the next join")
    }
    
    /// Kept for the next join; the call in progress keeps the token flow it joined with (spec 049).
    func setAllowsLiveKitGetToken(_ allows: Bool) {
        guard allows != allowsLiveKitGetToken else { return }
        allowsLiveKitGetToken = allows
        preferences.allowsLiveKitGetToken = allows
        log(.info, "LiveKit get_token \(allows ? "allowed" : "not allowed") from the next join")
    }
}

package extension MatrixRTCRingPhase {
    func progressLabel(isAudioCall: Bool) -> String {
        switch self {
        case .sending: isAudioCall ? LetroL10n.voiceCalling : LetroL10n.videoCalling
        case .ringing: isAudioCall ? LetroL10n.voiceRinging : LetroL10n.videoRinging
        }
    }
}
