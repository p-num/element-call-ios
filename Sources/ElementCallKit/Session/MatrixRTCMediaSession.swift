//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import MatrixRtc
import Observation
import Synchronization
import UIKit

/// The media half of a session: publishes the microphone, camera and screen, plays every remote
/// member and hands out video frames for tiles. Owned by `MatrixRTCCall`.
@MainActor
@Observable
public final class MatrixRTCMediaSession {
    public let localMemberID: String
    
    /// The transport's roster (not the membership projection; the two can legitimately differ).
    ///
    /// Kept beside ``tiles`` rather than replaced by it. Tiles are a projection of this, and the
    /// questions that are about the *call* rather than about what is drawn — is anyone on video,
    /// what should a single-tile surface show, what did the transport actually report for a member —
    /// are still answered here, un-joined and one row per membership.
    public private(set) var participants: [MatrixRTCParticipant] = []
    /// What to draw, in the order to draw it. See ``MatrixRTCTileRoster``.
    public private(set) var tiles: MatrixRTCTileRoster = .empty
    /// Our own tile and whether we are sharing our screen; nil until our membership reaches the
    /// roster. Prefer ``ownTile``, which covers that gap.
    public private(set) var localState: MatrixRTCLocalState?
    /// What is interrupting the call, cause by cause. Published after the roster and local state of
    /// the same change, so tiles read when this moves already agree with it (034 C5).
    public private(set) var interruptions: MatrixRTCInterruptions = .none
    /// Members the core has reported unable to decrypt for longer than ``keysMissingAfter``, without
    /// a break.
    public private(set) var membersMissingKeys: Set<String> = []
    /// When each member's current spell of being unable to decrypt reaches ``keysMissingAfter``.
    @ObservationIgnored private var keySpells: [String: Task<Void, Never>] = [:]
    
    /// How long a tile shows it is waiting for a member's key before saying the key is missing.
    /// Counted from the core's report, which already waited out a key rotation (its key grace, C6),
    /// so the spinner always has this long. Nothing here can tell why a key does not come — a slow
    /// send, a session that is wedged, a device we do not trust, federation lag — so past this a tile
    /// says only that it is missing, for that one member (feature-hq 034 Q8). On the call's clock so
    /// a scenario can step past it.
    public static let keysMissingAfter: Duration = .seconds(10)
    
    /// Our own tile — and the reason this is not simply `localState?.tile`.
    ///
    /// The model publishes local state only once our membership has reached the roster, a moment or
    /// two after the call connects, and the self view is usually the only picture on screen for that
    /// moment. Waiting for it would flash an empty stage on every single join. The transport roster
    /// already has us by then — `start()` sweeps it synchronously — so the same tile is built from
    /// there until the model publishes its own.
    ///
    /// It also keeps "no tiles" meaning "not connected yet". The ranked list is empty when you are
    /// the only person in the call, and a UI that read emptiness as "nothing to show" would put a
    /// loading spinner over a live call with no way out of it.
    public var ownTile: MatrixRTCTile? {
        if let tile = localState?.tile {
            return tile
        }
        guard let local = participants.first(where: \.isLocal) else { return nil }
        return MatrixRTCTile(id: MatrixRTCTileID(memberID: local.memberID, kind: .person),
                             userID: local.userID,
                             deviceID: local.deviceID,
                             isLocal: true,
                             isHero: false,
                             hasVideo: local.isPublishing(.camera),
                             isMicrophoneMuted: !local.isPublishing(.microphone),
                             isSpeaking: false,
                             handRaisedAt: local.handRaisedAt,
                             connection: local.connection)
    }
    
    public private(set) var audioLevels: [String: MatrixRTCAudioLevel] = [:]
    /// RTP receive counters per remote stream: each composed tile's own, and its member's microphone.
    /// A stream missing here is not yet reported rather than receiving nothing; a stream nobody draws
    /// is not polled at all.
    public private(set) var receiveStats: [MatrixRTCStreamRef: MatrixRTCReceiveStats] = [:]
    public private(set) var frameEncryption: [String: MatrixRTCFrameEncryptionState] = [:]
    public private(set) var isMicrophoneMuted = false
    public private(set) var isCameraEnabled = false
    public private(set) var isSystemInterrupted = false
    @ObservationIgnored private var reportedInterruption: FfiCallInterruption?
    @ObservationIgnored private var captureDeadlines: [MediaRestart.Source: Task<Void, Never>] = [:]
    private var isCameraCaptureInterrupted = false
    public private(set) var microphoneRecovery: MatrixRTCMediaRecoveryState = .ready
    public private(set) var cameraRecovery: MatrixRTCMediaRecoveryState = .ready
    
    /// Either the entire call or only its camera can lose access to the device.
    public var isCameraInterrupted: Bool {
        isCameraEnabled && (isSystemInterrupted || isCameraCaptureInterrupted)
    }
    
    private var isMicrophoneSuppressed: Bool {
        isMicrophoneMuted || isSystemInterrupted || hasEnded
    }
    
    private var isCameraSuppressed: Bool {
        !isCameraEnabled || isCameraInterrupted || hasEnded
    }
    
    public private(set) var isFrontCamera = true
    /// Whether a screen share is actually up.
    ///
    /// The core's answer, derived from publication state — the stream up *and* unmuted — rather than
    /// from what we asked for. That is the point of it: our intent can be wrong, and a share that
    /// failed to come up used to leave this true for the rest of the call.
    ///
    /// ``pendingScreenShare`` is the exception, and it is not a nicety. We publish, start capture,
    /// and unmute only once capture is live (`setScreenShareEnabled`), so between the tap and the
    /// unmute the core is correctly saying *false* — through a second or more of publishing and a
    /// system consent prompt. A banner that appears a second after the button reads as a broken
    /// button. The intent is dropped the instant the core agrees, and on a deadline if it never
    /// does, so it can only ever shorten the truth, never outlive it.
    public var isScreenSharing: Bool {
        pendingScreenShare ?? localState?.isScreenSharing ?? false
    }
    
    private var pendingScreenShare: Bool?
    @ObservationIgnored private var screenShareIntentDeadline: Task<Void, Never>?
    private static let screenShareIntentTimeout = Duration.seconds(10)
    public private(set) var isOwnMediaDegraded = false
    public private(set) var hasEnded = false
    
    /// Every core event, after the call itself reacted to it.
    public let events: AsyncStream<MatrixRTCCallEvent>
    private let eventsContinuation: AsyncStream<MatrixRTCCallEvent>.Continuation
    /// Fired once when the first decoded remote audio frame enters playback, before the periodic RTCP poll.
    @ObservationIgnored public var onFirstRemoteAudioDecoded: (() -> Void)?
    @ObservationIgnored private var hasDecodedRemoteAudio = false
    
    /// The bindings' own protocol rather than the concrete `MediaSession`, so a test can see what
    /// actually reaches the transport -- which is the only place the publish options are observable.
    private let mediaSession: any MediaSessionProtocol
    /// Constraints and windows go to the session off the main actor, since the core may block, and
    /// in order: a queue rather than a detached task, because two requests for one stream a frame
    /// apart must not arrive swapped, or the stale one sticks.
    private let mediaRequests = DispatchQueue(label: "io.element.call.media-requests", qos: .utility)
    /// The call's, borrowed: it outlives this session at both ends (see ``CallAudio``).
    private let audio: CallAudio
    private var audioEngine: CallAudioEngine {
        audio.engine
    }
    
    @ObservationIgnored private lazy var microphone = MicrophoneCapturer(engine: audioEngine) { [weak self] level in
        Task { @MainActor in self?.setAudioLevel(level, for: self?.localMemberID) }
    }
    
    /// The camera, which may already be running: a lobby's preview is handed to the session at Join
    /// rather than restarted (045 R49). The session publishes a track and attaches it.
    public let camera: MatrixRTCLocalCamera
    
    /// Lazy so the handler can capture `self`.
    @ObservationIgnored private lazy var screenShare: ScreenShareCapturer = {
        let capturer = ScreenShareCapturer()
        capturer.setOnUnexpectedStop { [weak self] in
            Task { @MainActor in await self?.handleScreenShareStopped() }
        }
        return capturer
    }()
    
    /// The self view: frames straight from the camera, mirrored for the front one.
    public var localVideo: LocalVideoFanOut {
        camera.video
    }
    
    private var microphoneTrack: FfiLocalTrack?
    private var isPublishingMicrophone = false
    private let localVideoMeter = VideoFrameMeter()
    private var cameraTrack: FfiLocalTrack?
    private var cameraPublication: (id: UUID, task: Task<FfiLocalTrack, any Error>)?
    private var cameraRequestID = UUID()
    package private(set) var requestedCameraEnabled = false
    private var playbackSinks = [String: AudioPlaybackSink]()
    private var membersWithoutMicrophone = Set<String>()
    private var videoSources = [MatrixRTCStreamRef: RemoteVideoSource]()
    private var appliedConstraints = [MatrixRTCStreamRef: MatrixRTCVideoConstraints]()
    private var appliedDetailWindow: MatrixRTCDetailWindow?
    private var appliedRankingThreshold: UInt32?
    /// Streams that are released rather than merely paused. Held per stream rather than per member
    /// because a member can be two tiles: scrolling a sharer's camera away must not take the screen
    /// share filling the spotlight with it, which is exactly what walking both kinds per member did.
    private var releasedVideoStreams = Set<MatrixRTCTileID>()
    /// Streams the stage has composed but is not showing: within a scroll of the screen, so kept
    /// subscribed but not sent, and never released by the linger (003 R56, R58).
    private var pausedVideoStreams = Set<MatrixRTCTileID>()
    /// What the stage last declared, kept apart from the two sets above, which are what is applied.
    private var stageVisibility: (paused: Set<MatrixRTCTileID>, released: Set<MatrixRTCTileID>) = ([], [])
    /// Streams drawn by a surface the stage knows nothing of: Picture in Picture. The stage's sets
    /// stop being updated once it is taken off screen, so a speaker who was a scroll away at that
    /// moment stays paused in them, and the window shows black when the spotlight moves to them.
    private var outsideStageVideoStreams = Set<MatrixRTCTileID>()
    private var tasks = [Task<Void, Never>]()
    
    /// Spec 024's default: no join or leave sound once more than this many are in the call.
    public nonisolated static let defaultParticipantCapForJoinLeaveSounds = 8
    
    /// Above this many people in the call, ourselves included, joins and leaves are silent. A host
    /// setting, applied by whoever connected the call.
    public var participantCapForJoinLeaveSounds: Int {
        get { joinLeaveSoundPolicy.participantCap }
        set { joinLeaveSoundPolicy.participantCap = newValue }
    }
    
    /// The codec the camera and a screen share are published with; the microphone is always Auto.
    /// Set by whoever connected the call, before media is published, and read at each publish
    /// (043 R16a).
    public var videoCodec: MatrixRTCVideoCodec = .auto
    
    /// The reactions showing now, in order of arrival (037). Each joins once its spread is over and
    /// leaves four seconds after it arrived; how long it is drawn for, within that, is the UI's.
    public private(set) var reactions: [MatrixRTCReaction] = []
    
    /// What the call does with reactions, from the user's preference. Read as each reaction arrives,
    /// so a change applies to the next one and leaves those already showing or sounding to finish
    /// (037 R15). Off until whoever connected the call says otherwise.
    public var reactionsMode: MatrixRTCReactionsMode = .off {
        didSet {
            if reactionsMode == .withSound {
                audio.prepareReactionSounds()
            }
        }
    }
    
    /// Up to half a second, at random, so reactions that one sync delivered together neither rise in
    /// a line nor fuse into one blare (037 R2b).
    public nonisolated static let maximumReactionSpread: Duration = .milliseconds(500)
    
    @ObservationIgnored private var nextReactionID: UInt64 = 0
    /// Each reaction's spread and its end, on ``clock``, so a scenario can step through both. Read
    /// by tests, to know a reaction has been received before they move the clock.
    @ObservationIgnored private(set) var reactionTimers: [UInt64: [Task<Void, Never>]] = [:]
    @ObservationIgnored private let reactionSpread: () -> Duration
    
    /// Whether a join or leave sounds. They play through the call's ``CallAudio``.
    @ObservationIgnored private var joinLeaveSoundPolicy: JoinLeaveSoundPolicy
    /// Time on ``clock`` since the session was made: what the sound throttle measures against.
    @ObservationIgnored private let elapsed: () -> Duration
    
    /// Size and frame rate of the streams being drawn (or captured), refreshed about once a second.
    private var videoInfos = [MatrixRTCStreamRef: MatrixRTCVideoInfo]()
    
    public func videoInfo(memberID: String, kind: MatrixRTCStreamKind = .camera) -> MatrixRTCVideoInfo? {
        videoInfos[MatrixRTCStreamRef(memberID: memberID, kind: kind)]
    }
    
    /// Upright aspect ratio of a stream seen so far, so a surface can be sized before its first frame.
    public func videoAspect(memberID: String, kind: MatrixRTCStreamKind = .camera) -> CGFloat? {
        videoInfo(memberID: memberID, kind: kind)?.aspect
    }
    
    /// What was last asked of the SFU for a stream.
    public func requestedVideoConstraints(memberID: String, kind: MatrixRTCStreamKind = .camera) -> MatrixRTCVideoConstraints? {
        appliedConstraints[MatrixRTCStreamRef(memberID: memberID, kind: kind)]
    }
    
    /// What the call's own timers run on: the share intent timeout, the release linger, the audio
    /// level flush and the stats poll. Injected so a scenario can walk through a linger in one
    /// step; the continuous clock everywhere a session makes the call.
    private let clock: any Clock<Duration>
    /// Whether publishing the microphone starts its tap. Off for a scripted call, whose track has no
    /// Rust object to hand frames to; the mute state is still recorded (042's `permission_probe`).
    private let capturesMicrophone: Bool
    
    /// `audio` defaults to one of its own for a session with no call around it: the harness's and
    /// the tests'.
    ///
    /// `camera` is the attempt's, already running when a lobby previewed it. `capturesCamera` only
    /// shapes the one made when none is given: off for a scripted call, which has no track to send
    /// frames into, and whose example app has no camera usage string, so opening the device there
    /// is a privacy abort. The camera state still changes, so our tile follows it and the harness
    /// draws its test pattern there.
    init(localMemberID: String,
         mediaSession: any MediaSessionProtocol,
         audio: CallAudio = CallAudio(),
         clock: any Clock<Duration> = ContinuousClock(),
         camera: MatrixRTCLocalCamera? = nil,
         capturesCamera: Bool = true,
         capturesMicrophone: Bool = true,
         reactionSpread: @escaping () -> Duration = { .milliseconds(Int.random(in: 0...500)) }) {
        self.localMemberID = localMemberID
        self.audio = audio
        self.mediaSession = mediaSession
        self.clock = clock
        self.camera = camera ?? MatrixRTCLocalCamera(capturesCamera: capturesCamera)
        self.capturesMicrophone = capturesMicrophone
        self.reactionSpread = reactionSpread
        joinLeaveSoundPolicy = JoinLeaveSoundPolicy(participantCap: Self.defaultParticipantCapForJoinLeaveSounds)
        elapsed = stopwatch(clock)
        (events, eventsContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(64))
        isFrontCamera = self.camera.isFrontFacing
        let meter = localVideoMeter
        let memberID = localMemberID
        self.camera.setFrameObserver { [weak self] frame in
            if let info = meter.record(frame) {
                Task { @MainActor in self?.videoInfos[MatrixRTCStreamRef(memberID: memberID, kind: .camera)] = info }
            }
        }
        self.camera.setOnInterruption { [weak self] in
            guard let self else { return }
            updateCameraRecovery(self.camera.recoveryState)
            await handleCameraInterruption(self.camera.isInterrupted)
        }
    }
    
    /// Starts the event pump **before** anything announces the call as connected (the stream has no
    /// replay), then sweeps the roster for members already publishing.
    ///
    /// The tile roster and our own state are pumped separately, one task each: both suspend, and a
    /// single loop would have to race them and drop whichever it was not awaiting. Both are seeded
    /// here rather than left to their pumps, which would fill them a turn later — after `connectMedia`
    /// has already handed the call on. Same reason the event pump starts before anything announces
    /// the call connected: there is no replay.
    func start() async {
        tasks.append(Task { [weak self] in await self?.pumpEvents() })
        tasks.append(Task { [weak self] in await self?.pumpTileRoster() })
        tasks.append(Task { [weak self] in await self?.pumpLocalState() })
        tasks.append(Task { [weak self] in await self?.pumpInterruptions() })
        tasks.append(Task { [weak self] in await self?.pollReceiveStats() })
        seedParticipants()
        apply(mediaSession.roster())
        apply(mediaSession.localState())
        apply(mediaSession.interruptions())
    }
    
    // The initial roster is a snapshot. A peer can leave again while our microphone is starting.
    package func hasRemotePublication(excluding ownUserID: String) -> Bool {
        guard !ownUserID.isEmpty else { return false }
        return mediaSession.participants().contains { participant in
            !participant.isLocal && participant.memberId != localMemberID &&
                !participant.userId.isEmpty && participant.userId != ownUserID &&
                participant.streams.contains { $0.kind != .data }
        }
    }
    
    /// Seed our own tile before the core publishes local state. The full roster is expensive,
    /// so only a tie between interrupted peers needs another read for membership order.
    private func seedParticipants() {
        participants = mediaSession.participants().map(MatrixRTCParticipant.init)
        MatrixRTCLog.info("Media roster \(participants.count): \(participants.map { "\($0.memberID)\($0.isLocal ? " (self)" : "")" })")
    }
    
    /// Who we play follows the tile roster, not the event stream: every remote person tile is a
    /// candidate, and a candidate we have no sink for is opened on each roster -- `audioStream`
    /// answers nil at once for a member with no microphone track, so the retries cost nothing and a
    /// microphone that appears later is picked up on the roster it changes. Anyone gone from the
    /// order loses their sink. A missed `streamStarted` can therefore never leave someone silent, and
    /// a missed `participantLeft` never leaks a sink.
    private func reconcilePlayback() {
        let wanted = Self.playbackCandidates(tiles.order, localMemberID: localMemberID)
        for memberID in playbackSinks.keys where !wanted.contains(memberID) {
            stopPlayback(of: memberID)
        }
        for memberID in wanted where playbackSinks[memberID] == nil {
            playAudio(of: memberID)
        }
    }
    
    /// Whose audio we try to play: every remote person tile in the order. Whether they have a
    /// microphone, opening it tells us.
    static func playbackCandidates(_ order: [MatrixRTCTileRef], localMemberID: String) -> Set<String> {
        Set(order.filter { $0.id.kind == .person && $0.id.memberID != localMemberID }.map(\.id.memberID))
    }
    
    // MARK: - Capture availability
    
    private func reportInterruption(_ kind: FfiCallInterruption) {
        guard !hasEnded, kind != reportedInterruption else { return }
        reportedInterruption = kind
        MatrixRTCLog.info("Call interruption publish: \(kind)")
        // The core owns the publisher, grant and write order, including reconnects.
        mediaSession.setInterruption(kind: kind)
    }
    
    /// Match the WebView's ten seconds per requested source, including an engine that starts
    /// but never hands a local frame to the track. A blocked device queue cannot stall this timer.
    private func trackRecovery(_ state: MatrixRTCMediaRecoveryState, for source: MediaRestart.Source) {
        guard state == .recovering, !hasEnded else {
            captureDeadlines.removeValue(forKey: source)?.cancel()
            return
        }
        guard captureDeadlines[source] == nil else { return }
        captureDeadlines[source] = Task { [weak self, clock] in
            try? await clock.sleep(for: .seconds(10))
            guard let self, !Task.isCancelled else { return }
            switch source {
            case .camera:
                camera.expireRecovery()
                updateCameraRecovery(.unavailable)
            case .microphone:
                if capturesMicrophone {
                    audioEngine.expireRecovery()
                }
                updateMicrophoneRecovery(.unavailable)
            }
        }
    }
    
    private func reportCaptureStatus() {
        trackRecovery(microphoneRecovery, for: .microphone)
        trackRecovery(cameraRecovery, for: .camera)
        if isSystemInterrupted {
            reportInterruption(.interrupted)
        } else if microphoneRecovery == .unavailable || cameraRecovery == .unavailable {
            reportInterruption(.unavailable)
        } else if microphoneRecovery == .recovering || cameraRecovery == .recovering {
            reportInterruption(.resuming)
        } else {
            reportInterruption(.normal)
        }
    }
    
    func updateMicrophoneRecovery(_ state: MatrixRTCMediaRecoveryState) {
        let visible: MatrixRTCMediaRecoveryState = isMicrophoneSuppressed || (microphoneTrack == nil && !isPublishingMicrophone) ? .ready : state
        if microphoneRecovery != visible {
            microphoneRecovery = visible
            reportCaptureStatus()
        }
    }
    
    func updateCameraRecovery(_ state: MatrixRTCMediaRecoveryState) {
        let visible: MatrixRTCMediaRecoveryState = !requestedCameraEnabled || isSystemInterrupted || hasEnded ? .ready : state
        if cameraRecovery != visible {
            cameraRecovery = visible
            reportCaptureStatus()
        }
    }
    
    package func setSystemInterrupted(_ interrupted: Bool) {
        guard !hasEnded else { return }
        guard isSystemInterrupted != interrupted else {
            // Only the controller knows if the system put this call on hold while it was joining.
            if reportedInterruption == nil {
                reportCaptureStatus()
            }
            return
        }
        isSystemInterrupted = interrupted
        MatrixRTCLog.info("Call system interruption changed: \(interrupted)")
        microphone.setMuted(isMicrophoneSuppressed)
        if camera.capturesCamera, camera.isCapturing || cameraTrack != nil {
            camera.setSuspended(interrupted)
            // Keep the publication muted while the camera is reopening.
            isCameraCaptureInterrupted = camera.isInterrupted
        }
        // Publish one combined state. A stopped source must not clear the other source's recovery.
        let wantsMicrophone = !isMicrophoneSuppressed && (microphoneTrack != nil || isPublishingMicrophone)
        let wantsCamera = !interrupted && requestedCameraEnabled
        if wantsMicrophone || wantsCamera {
            reportInterruption(.resuming)
        }
        // A publication still in flight must meet the same deadline as a device restart.
        microphoneRecovery = wantsMicrophone && (capturesMicrophone || microphoneTrack == nil) ? .recovering : .ready
        if wantsCamera, !isCameraEnabled {
            cameraRecovery = .recovering
        } else {
            cameraRecovery = wantsCamera ? camera.recoveryState : .ready
        }
        reportCaptureStatus()
        // A slow transport acknowledgement for one source must not delay the other.
        if microphoneTrack != nil {
            Task { [weak self] in await self?.reconcileMicrophoneMute() }
        }
        if cameraTrack != nil {
            Task { [weak self] in await self?.reconcileCameraMute() }
        }
    }
    
    // MARK: - Microphone
    
    /// `muted` goes into the publish itself rather than being applied after it, because the controls
    /// are on screen while the call is still joining: someone who mutes there would otherwise be
    /// published live for the moment between the track reaching the transport and the mute doing so.
    public func publishMicrophone(muted: Bool = false) async throws {
        guard microphoneTrack == nil else { return }
        guard !hasEnded, !Task.isCancelled else { throw CancellationError() }
        isPublishingMicrophone = true
        defer {
            if microphoneTrack == nil, microphoneRecovery != .ready {
                updateMicrophoneRecovery(Task.isCancelled ? .ready : .unavailable)
            }
            isPublishingMicrophone = false
        }
        applyMicrophoneMute(muted)
        let publishedMuted = isMicrophoneSuppressed
        let track: FfiLocalTrack
        do {
            track = try await mediaSession.publish(options: FfiPublishOptions(kind: .microphone,
                                                                              audio: FfiAudioSourceConfig(sampleRate: UInt32(AudioFormat.sampleRate),
                                                                                                          numChannels: UInt32(AudioFormat.channelCount)),
                                                                              video: nil,
                                                                              simulcast: false,
                                                                              muted: publishedMuted,
                                                                              videoCodec: .auto))
        } catch {
            throw MatrixRTCError.media("Failed to publish the microphone: \(error)")
        }
        guard !hasEnded, !Task.isCancelled else { throw CancellationError() }
        microphoneTrack = track
        // Controls remain live while publication is in flight. Close the capture gate before
        // starting it and reconcile only if the mute intent or interruption changed during publish.
        microphone.setMuted(isMicrophoneSuppressed)
        if capturesMicrophone {
            audioEngine.observeRecovery(whileSuspended: isSystemInterrupted, continuing: microphoneRecovery) { [weak self] in
                Task { @MainActor in
                    guard let session = self else { return }
                    session.updateMicrophoneRecovery(session.audioEngine.recoverySnapshot.state)
                }
            }
            microphone.start(track: track)
        } else {
            updateMicrophoneRecovery(.ready)
        }
        if isMicrophoneSuppressed != publishedMuted {
            await reconcileMicrophoneMute()
        }
        MatrixRTCLog.info("Publishing microphone as \(localMemberID)")
    }
    
    /// Stops handing frames over **and** tells the transport, so peers see a deliberate mute rather
    /// than a client that wedged.
    public func setMicrophoneMuted(_ muted: Bool) async {
        guard !hasEnded else { return }
        applyMicrophoneMute(muted)
        await reconcileMicrophoneMute()
    }
    
    /// Record the control synchronously so a same-turn resume cannot reopen the microphone.
    /// Returns false before publication, when the controller still owns the join-time choice.
    package func mutePublishingMicrophone(_ muted: Bool) -> Bool {
        guard !hasEnded, microphoneTrack != nil || isPublishingMicrophone else { return false }
        applyMicrophoneMute(muted)
        if microphoneTrack != nil {
            Task { [weak self] in await self?.reconcileMicrophoneMute() }
        }
        return true
    }
    
    private func applyMicrophoneMute(_ muted: Bool) {
        isMicrophoneMuted = muted
        if microphoneTrack != nil || muted {
            updateMicrophoneRecovery(audioEngine.recoverySnapshot.state)
        }
        microphone.setMuted(isMicrophoneSuppressed)
    }
    
    private func reconcileMicrophoneMute() async {
        guard microphoneTrack != nil, !hasEnded else { return }
        var appliedMute: Bool
        repeat {
            appliedMute = isMicrophoneSuppressed
            await setTransportMuted(.microphone, muted: appliedMute)
        } while !hasEnded && appliedMute != isMicrophoneSuppressed
    }
    
    // MARK: - Camera
    
    /// On: publish muted, start capture, then unmute. Off closes capture immediately and reconciles
    /// the transport, including an enable operation that has not finished yet.
    public func setCameraEnabled(_ enabled: Bool) async throws {
        requestedCameraEnabled = enabled
        // Even an already-enabled request supersedes an earlier operation's cancellation cleanup.
        cameraRequestID = UUID()
        let requestID = cameraRequestID
        if enabled, isCameraEnabled {
            return
        }
        if enabled {
            defer {
                if requestID == cameraRequestID, !isCameraEnabled {
                    if cameraRecovery != .ready {
                        updateCameraRecovery(Task.isCancelled ? .ready : .unavailable)
                    }
                    requestedCameraEnabled = false
                    camera.stop()
                }
            }
            guard !hasEnded, !Task.isCancelled else { throw CancellationError() }
            let track = try await publishedCameraTrack()
            guard !hasEnded, !Task.isCancelled else { throw CancellationError() }
            guard requestID == cameraRequestID, requestedCameraEnabled else { return }
            try startCameraCapture(track)
            isCameraEnabled = true
            await reconcileCameraMute()
            if hasEnded || Task.isCancelled {
                // A cancelled old operation must not undo a newer camera request.
                if cameraRequestID == requestID {
                    stopCameraCapture()
                }
                await reconcileCameraMute()
                throw CancellationError()
            }
        } else {
            stopCameraCapture()
            await reconcileCameraMute()
        }
        MatrixRTCLog.info("Camera \(isCameraEnabled ? "enabled" : "disabled") for \(localMemberID)")
    }
    
    /// Retire both active capture and pending starts before the caller can receive a resume.
    package func requestCameraOff() {
        guard !hasEnded else { return }
        stopCameraCapture()
        if cameraTrack != nil {
            Task { [weak self] in await self?.reconcileCameraMute() }
        }
    }
    
    private func startCameraCapture(_ track: FfiLocalTrack) throws {
        camera.setSuspended(isSystemInterrupted)
        camera.setInterfaceOrientation(currentInterfaceOrientation)
        do {
            try camera.publish(to: track, continuing: cameraRecovery)
        } catch {
            camera.stop()
            throw error
        }
        if !camera.capturesCamera {
            updateCameraRecovery(.ready)
        }
        isCameraCaptureInterrupted = camera.isInterrupted
        isFrontCamera = camera.isFrontFacing
    }
    
    private func stopCameraCapture() {
        cameraRequestID = UUID()
        requestedCameraEnabled = false
        isCameraEnabled = false
        isCameraCaptureInterrupted = false
        updateCameraRecovery(.ready)
        camera.stop()
    }
    
    /// Concurrent enable requests share one muted publication. A later off request can keep the
    /// track for a retry without ever starting capture or advertising it as unmuted.
    private func publishedCameraTrack() async throws -> FfiLocalTrack {
        if let cameraTrack {
            return cameraTrack
        }
        let publication: (id: UUID, task: Task<FfiLocalTrack, any Error>)
        if let pending = cameraPublication {
            publication = pending
        } else {
            let size = camera.publishedSize
            // A single simulcast layer lets dynacast pause the only encoding, leaving no video.
            let options = FfiPublishOptions(kind: .camera, audio: nil,
                                            video: FfiVideoSourceConfig(width: UInt32(size.width), height: UInt32(size.height)),
                                            simulcast: true, muted: true, videoCodec: videoCodec.ffi)
            publication = (UUID(), Task { [mediaSession] in try await mediaSession.publish(options: options) })
            cameraPublication = publication
        }
        defer {
            if cameraPublication?.id == publication.id {
                cameraPublication = nil
            }
        }
        let track: FfiLocalTrack
        do {
            track = try await publication.task.value
        } catch {
            throw MatrixRTCError.media("Failed to publish the camera: \(error)")
        }
        guard !hasEnded else { throw CancellationError() }
        cameraTrack = track
        return track
    }
    
    /// A mute acknowledgement can arrive after a newer toggle. Reconcile again in that case so
    /// the final transport state agrees with the capture state, including interruptions.
    private func reconcileCameraMute() async {
        guard cameraTrack != nil, !hasEnded else { return }
        var appliedMute: Bool
        repeat {
            appliedMute = isCameraSuppressed
            await setTransportMuted(.camera, muted: appliedMute)
        } while !hasEnded && appliedMute != isCameraSuppressed
    }
    
    /// Whether the device has both a front and a back camera. Without them ``switchCamera()`` falls
    /// back to the one camera there is, so a flip button would do nothing visible (019 R24).
    public static var canSwitchCamera: Bool {
        CameraCapturer.hasFrontAndBack
    }
    
    public func switchCamera() throws {
        guard !hasEnded, isCameraEnabled else { return }
        let retry = cameraRecovery == .unavailable
        if retry {
            updateCameraRecovery(.recovering)
        }
        do {
            try camera.switchCamera()
            isFrontCamera = camera.isFrontFacing
        } catch {
            if retry {
                updateCameraRecovery(.unavailable)
            }
            throw error
        }
    }
    
    /// Anyone (us included) has video worth showing.
    public var hasVideo: Bool {
        (isCameraEnabled && !isCameraInterrupted) || tiles.detail.values.contains { $0.hasVideo }
    }
    
    /// What a single-tile surface (Picture in Picture) should show: the spotlight tile if it still
    /// has a picture, else the highest-ranked remote tile with video, else our own camera.
    ///
    /// Reads the tile roster: it is the one surface kept live for the whole call, and its order puts
    /// a shared screen first, which is what a window with room for one thing should show.
    ///
    /// `isExact` is for a screen that has named the one person the window must show, as a small
    /// call names its speaker (019 R15): while that tile is in the call, it is shown if it has a
    /// picture and nobody else is shown if it has not, so the window falls to its placeholder
    /// rather than to whoever ranks first. A tile that has left falls back as ever.
    public func pictureInPictureCandidate(spotlight: MatrixRTCTileID?, isExact: Bool = false) -> MatrixRTCTileID? {
        Self.pictureInPictureCandidate(tiles: tiles,
                                       localMemberID: localMemberID,
                                       isLocalCameraAvailable: isCameraEnabled && !isCameraInterrupted,
                                       spotlight: spotlight,
                                       isExact: isExact)
    }
    
    public nonisolated static func pictureInPictureCandidate(tiles: MatrixRTCTileRoster,
                                                             localMemberID: String,
                                                             isLocalCameraAvailable: Bool,
                                                             spotlight: MatrixRTCTileID?,
                                                             isExact: Bool = false) -> MatrixRTCTileID? {
        if let spotlight, isExact {
            // Ourselves, named because we are alone: our camera, or the placeholder.
            if spotlight.memberID == localMemberID {
                return isLocalCameraAvailable ? MatrixRTCTileID(memberID: localMemberID, kind: .person) : nil
            }
            if tiles.order.contains(where: { $0.id == spotlight }) {
                return tiles.detail[spotlight]?.hasVideo == true ? spotlight : nil
            }
        }
        // The spotlight names its own stream, so this only has to check the one it names still has
        // a picture -- a share can stop while the window is continuing it.
        if let spotlight, spotlight.memberID != localMemberID, tiles.detail[spotlight]?.hasVideo == true {
            return spotlight
        }
        if let remote = tiles.order.first(where: { tiles.detail[$0.id]?.hasVideo == true }) {
            return remote.id
        }
        if isLocalCameraAvailable {
            return MatrixRTCTileID(memberID: localMemberID, kind: .person)
        }
        return nil
    }
    
    /// Who the single-tile surface should *name* when nobody has video and it falls back to an
    /// avatar. Separate from ``pictureInPictureCandidate(spotlight:)``, which answers what stream to
    /// show and returns nil in exactly that case.
    ///
    /// A member rather than a tile, because this names a person.
    public func pictureInPicturePlaceholderMemberID(spotlight: MatrixRTCTileID?) -> String? {
        Self.pictureInPicturePlaceholderMemberID(tiles: tiles, spotlight: spotlight)
    }
    
    public nonisolated static func pictureInPicturePlaceholderMemberID(tiles: MatrixRTCTileRoster,
                                                                       spotlight: MatrixRTCTileID?) -> String? {
        // The order never holds our own tile, so a spotlight found in it is somebody else -- showing
        // the user their own avatar would tell them nothing about who they are talking to.
        if let spotlight, tiles.order.contains(where: { $0.id.memberID == spotlight.memberID }) {
            return spotlight.memberID
        }
        return tiles.order.first?.id.memberID
    }
    
    func handleCameraInterruption(_ interrupted: Bool) async {
        guard !hasEnded, isCameraEnabled, isCameraCaptureInterrupted != interrupted else { return }
        isCameraCaptureInterrupted = interrupted
        // The user's camera choice stays what it was; only the transport state follows the interruption.
        await reconcileCameraMute()
    }
    
    public func updateInterfaceOrientation(_ orientation: UIInterfaceOrientation) {
        camera.setInterfaceOrientation(orientation)
    }
    
    // MARK: - Screen share
    
    /// A screen has no "off": stopping **unpublishes** rather than mutes, otherwise every peer keeps
    /// drawing an empty tile for a share that ended.
    public func setScreenShareEnabled(_ enabled: Bool) async throws {
        guard isScreenSharing != enabled else { return }
        setPendingScreenShare(enabled)
        if enabled {
            let track: FfiLocalTrack
            do {
                track = try await mediaSession.publish(options: FfiPublishOptions(kind: .screenShare,
                                                                                  audio: nil,
                                                                                  video: FfiVideoSourceConfig(width: UInt32(ScreenShareCapturer.maxLongEdge),
                                                                                                              height: UInt32(ScreenShareCapturer.maxLongEdge * 9 / 16)),
                                                                                  simulcast: true,
                                                                                  muted: false,
                                                                                  videoCodec: videoCodec.ffi))
            } catch {
                throw MatrixRTCError.media("Failed to publish the screen share: \(error)")
            }
            do {
                try await screenShare.start(track: track)
            } catch {
                try? await mediaSession.unpublish(kind: .screenShare)
                // The intent goes back now rather than waiting out the deadline: the banner should
                // not sit there for ten seconds after a share that never started.
                setPendingScreenShare(nil)
                throw error
            }
            await setTransportMuted(.screenShare, muted: false)
        } else {
            await screenShare.stop()
            do {
                try await mediaSession.unpublish(kind: .screenShare)
            } catch {
                MatrixRTCLog.warning("Could not unpublish the screen share: \(error)")
            }
        }
        MatrixRTCLog.info("Screen share \(enabled ? "started" : "stopped") requested for \(localMemberID)")
        reconcileScreenShare()
    }
    
    /// ReplayKit stopped without us asking — Control Centre, another app taking the recorder, a
    /// restriction. The publication is still up, so the core still reports us as sharing, because
    /// from the transport's point of view we are: it cannot see ReplayKit and learns a share ended
    /// only because we unpublished.
    ///
    /// Retracting the publication is the only thing that makes both true again. Unpublish rather
    /// than mute, for the same reason stopping deliberately does: a screen has no "off" state a mute
    /// could stand for, so peers would go on drawing an empty tile — and under the tile model that
    /// tile is a hero, sitting in the largest slot every one of them has.
    private func handleScreenShareStopped() async {
        guard isScreenSharing || pendingScreenShare == true else { return }
        MatrixRTCLog.info("Screen capture ended without us asking; unpublishing the share")
        setPendingScreenShare(false)
        await screenShare.stop()
        do {
            try await mediaSession.unpublish(kind: .screenShare)
        } catch {
            MatrixRTCLog.warning("Could not unpublish after an unexpected screen capture stop: \(error)")
        }
        reconcileScreenShare()
    }
    
    private func setPendingScreenShare(_ pending: Bool?) {
        screenShareIntentDeadline?.cancel()
        pendingScreenShare = pending
        guard pending != nil else {
            screenShareIntentDeadline = nil
            return
        }
        let clock = clock
        screenShareIntentDeadline = Task { [weak self] in
            try? await clock.sleep(for: Self.screenShareIntentTimeout)
            guard !Task.isCancelled, let self, pendingScreenShare != nil else { return }
            MatrixRTCLog.warning("Screen share intent was never confirmed by the core; deferring to its state")
            setPendingScreenShare(nil)
        }
    }
    
    /// Drops the optimistic value once the core says the same thing, so from then on there is one
    /// answer rather than two that can drift.
    private func reconcileScreenShare() {
        guard let pendingScreenShare, pendingScreenShare == localState?.isScreenSharing else { return }
        setPendingScreenShare(nil)
    }
    
    // MARK: - Remote video
    
    /// Attaches a tile's slot to the member's stream, opening the decoder on first attach.
    ///
    /// A surface outside the stage passes `isOutsideStage`, and its stream is then exempt from
    /// whatever the stage says about pausing or releasing it until that surface detaches.
    public func attachVideo(_ slot: VideoFrameSlot, memberID: String, kind: MatrixRTCStreamKind = .camera, isOutsideStage: Bool = false) {
        let key = MatrixRTCStreamRef(memberID: memberID, kind: kind)
        if isOutsideStage, let tile = key.tileID, outsideStageVideoStreams.insert(tile).inserted {
            applyVideoVisibility()
        }
        let source = videoSources[key] ?? {
            let mediaSession = mediaSession
            let source = RemoteVideoSource(label: "\(memberID)/\(kind)", open: {
                mediaSession.videoStream(memberId: memberID, kind: kind.ffi).map(VideoFrameStreamBox.init)
            }, onIdle: { [weak self] in
                // Recheck after the hop. A surface may have returned, or the stage may have
                // disabled the stream. A late pause would subscribe it again.
                Task { @MainActor [weak self] in
                    guard let self, !hasEnded, let tile = key.tileID,
                          !releasedVideoStreams.contains(tile), videoSources[key]?.isIdle == true else { return }
                    setVideoConstraints(.init(isVisible: false, pixelSize: nil), memberID: memberID, kind: kind)
                }
            }, clock: clock)
            source.onVideoInfo = { [weak self] info in
                Task { @MainActor in self?.videoInfos[key] = info }
            }
            videoSources[key] = source
            return source
        }()
        source.attach(slot)
        // A stage tile is visible again. A Picture in Picture slot only borrows the stream
        // until it detaches, so preserve the stage's release for that case.
        if !isOutsideStage, let tile = key.tileID {
            releasedVideoStreams.remove(tile)
            stageVisibility.released.remove(tile)
        }
        // A tile that comes back after the stream went idle (or was released) needs the SFU sending
        // again; the tile's own size report refines this shortly after. A tile mounting into the
        // paused band is subscribed but not sent: it is the stage that says when it is looked at.
        let applied = appliedConstraints[key]
        let isPaused = key.tileID.map { pausedVideoStreams.contains($0) } ?? false
        if applied == nil || applied?.isVisible == false || applied?.isEnabled == false {
            setVideoConstraints(.init(isVisible: !isPaused, pixelSize: applied?.pixelSize), memberID: memberID, kind: kind)
        }
    }
    
    public func detachVideo(_ slot: VideoFrameSlot, memberID: String, kind: MatrixRTCStreamKind = .camera, isOutsideStage: Bool = false) {
        let key = MatrixRTCStreamRef(memberID: memberID, kind: kind)
        videoSources[key]?.detach(slot)
        reportDrawnSize(nil, slot: slot, memberID: memberID, kind: kind)
        // Back under the stage's say: paused or released again if that is what it last declared.
        if isOutsideStage, let tile = key.tileID, outsideStageVideoStreams.remove(tile) != nil {
            applyVideoVisibility()
        }
    }
    
    /// Drawn sizes per surface, so the SFU is asked for the largest of everything currently showing
    /// a stream rather than for whichever surface happened to lay out last.
    private var drawnSizes = [MatrixRTCStreamRef: [UUID: CGSize]]()
    /// Streams paused and waiting out ``releaseLinger`` before they are released.
    private var pendingReleases = [MatrixRTCTileID: Task<Void, Never>]()
    
    /// A surface reports how big it draws a stream (nil when it stops drawing it).
    public func reportDrawnSize(_ size: CGSize?, slot: VideoFrameSlot, memberID: String, kind: MatrixRTCStreamKind = .camera) {
        guard memberID != localMemberID else { return }
        let key = MatrixRTCStreamRef(memberID: memberID, kind: kind)
        // A surface that is still laid out but paused or released (a paused tile keeps its view
        // mounted so its last picture is there when it scrolls in; Picture in Picture keeps one
        // alive) must not re-subscribe the stream behind the stage's back. The size is kept, so
        // the stream comes back at the right size when the stage says so.
        guard let tile = key.tileID, !releasedVideoStreams.contains(tile), !pausedVideoStreams.contains(tile) else {
            if size != nil, let tile = key.tileID, pausedVideoStreams.contains(tile) {
                var sizes = drawnSizes[key] ?? [:]
                sizes[slot.id] = size
                drawnSizes[key] = sizes
            }
            return
        }
        // A drawn slot no source holds (one closed under it) is attached again: a backstop for a
        // returning member whose stream never announced itself, since the tile's size reports go on.
        if size != nil, videoSources[key]?.holds(slot) != true {
            MatrixRTCLog.info("Video \(memberID)/\(kind): a drawn slot is not attached; attaching it again")
            attachVideo(slot, memberID: memberID, kind: kind)
        }
        var sizes = drawnSizes[key] ?? [:]
        sizes[slot.id] = size
        drawnSizes[key] = sizes.isEmpty ? nil : sizes
        guard let largest = sizes.values.max(by: { $0.width * $0.height < $1.width * $1.height }) else {
            // The idle path (linger) tells the SFU to stop; nothing to ask for meanwhile.
            return
        }
        setVideoConstraints(.init(isVisible: true, pixelSize: largest), memberID: memberID, kind: kind)
    }
    
    /// Say how big the tile really is; the SFU then sends the layer that fits. De-duplicated: layout
    /// recomputes on every pass and most land on the same numbers.
    public func setVideoConstraints(_ constraints: MatrixRTCVideoConstraints, memberID: String, kind: MatrixRTCStreamKind = .camera) {
        // Our own streams are not subscribed from the SFU; and layout jitters by a pixel between
        // passes, which is not news worth a round trip: snap to a 16 px grid.
        guard memberID != localMemberID else { return }
        let constraints = MatrixRTCVideoConstraints(isEnabled: constraints.isEnabled,
                                                    isVisible: constraints.isEnabled && constraints.isVisible,
                                                    pixelSize: constraints.pixelSize.map { size in
                                                        CGSize(width: (size.width / 16).rounded() * 16, height: (size.height / 16).rounded() * 16)
                                                    })
        let key = MatrixRTCStreamRef(memberID: memberID, kind: kind)
        guard appliedConstraints[key] != constraints else { return }
        appliedConstraints[key] = constraints
        MatrixRTCLog.info("Constraints for \(memberID) (\(kind)): enabled=\(constraints.isEnabled) visible=\(constraints.isVisible) size=\(constraints.pixelSize.map { "\(Int($0.width))x\(Int($0.height))" } ?? "auto")")
        
        let detail: FfiVideoDetail = if constraints.isVisible, let size = constraints.pixelSize {
            .dimensions(width: UInt32(size.width), height: UInt32(size.height))
        } else {
            .auto
        }
        let mediaSession = mediaSession
        mediaRequests.async {
            mediaSession.setConstraints(memberId: memberID,
                                        kind: kind.ffi,
                                        constraints: MatrixRTCBindings.constraints(enabled: constraints.isEnabled, visible: constraints.isVisible, detail: detail))
        }
    }
    
    /// Returns once every constraint and window declared so far has reached the session.
    func drainMediaRequests() async {
        await withCheckedContinuation { continuation in
            mediaRequests.async { continuation.resume() }
        }
    }
    
    /// How long a member stays merely paused before being released outright. Long enough to cover
    /// looking at one tile and changing your mind, short enough that actually settling on one frees
    /// the call's bandwidth.
    private static let releaseLinger = Duration.seconds(3)
    
    /// The streams the stage is no longer drawing, hidden because they are more than a viewport
    /// away or because one tile has the whole screen. Nothing is paused.
    public func setReleasedVideoStreams(_ tileIDs: Set<MatrixRTCTileID>) {
        setVideoVisibility(paused: [], released: tileIDs)
    }
    
    /// What the stage is not showing, in the two ways the core tells apart (003 R48, R56, R58).
    ///
    /// **Per stream, not per member, and that is the whole point.** This used to take member IDs and
    /// walk both kinds for each, which was right for exactly as long as a member was one tile. A
    /// member publishing a camera and a screen share is two tiles that are drawn in different places
    /// and go off screen at different times: their share is the hero in the spotlight while their
    /// camera can be a scroll away in the grid. Releasing "the member" then takes down the picture
    /// everybody is looking at, three seconds after a scroll, and nothing catches it — it compiles,
    /// and no fixture in the test suite has one member on two tiles.
    ///
    /// **Paused** streams are within a scroll of the screen: subscribed but not sent, so they resume
    /// the instant they are looked at and their tile keeps its last picture meanwhile. They are never
    /// released by the linger. **Released** streams are further away, or hidden: paused at once and
    /// released only if still named a few seconds later, because releasing frees the subscription
    /// but costs a visible re-negotiation to undo. Going full screen and straight back out, or a
    /// tile bouncing at the edge of the band, then costs nothing, while settling somewhere still
    /// gives a two-hundred-person call its bandwidth back. A stream no tile has ever asked for has
    /// nothing to come back to, and is released at once.
    ///
    /// A stream leaving both sets while its tile is still mounted is asked for again at the size
    /// that tile last reported: a paused tile does not re-attach when it scrolls back in, so its
    /// own attach cannot be what says it is being drawn again.
    ///
    /// Sets rather than per-tile calls so there is one place that knows what is not shown. An
    /// earlier shape had each tile release itself on the way out, and members who left while off
    /// screen were never restored, because the tile that owed them the call had gone.
    public func setVideoVisibility(paused pausedIDs: Set<MatrixRTCTileID>, released releasedIDs: Set<MatrixRTCTileID>) {
        stageVisibility = (pausedIDs, releasedIDs)
        applyVideoVisibility()
    }
    
    private func applyVideoVisibility() {
        let exempt = outsideStageVideoStreams
        let released = stageVisibility.released.filter { $0.memberID != localMemberID }.subtracting(exempt)
        let paused = stageVisibility.paused.filter { $0.memberID != localMemberID }.subtracting(released).subtracting(exempt)
        guard released != releasedVideoStreams || paused != pausedVideoStreams else { return }
        // Only the streams that changed side need a round trip; setVideoConstraints de-duplicates
        // the rest anyway, but a big call would otherwise walk every stream on every scroll.
        let changed = released.symmetricDifference(releasedVideoStreams).union(paused.symmetricDifference(pausedVideoStreams))
        releasedVideoStreams = released
        pausedVideoStreams = paused
        for tile in changed {
            // Whichever way this stream just went, any release still waiting on it is stale.
            pendingReleases.removeValue(forKey: tile)?.cancel()
            let key = MatrixRTCStreamRef(tile)
            let applied = appliedConstraints[key]
            if released.contains(tile) {
                // A surface going away reports a nil size, and `reportDrawnSize` drops that report
                // when the stream is already released. Releasing and unmounting happen in one pass
                // and in no defined order, so whenever the release lands first the departing
                // surface's size would stay here for the rest of the call and go on inflating the
                // maximum for whoever draws the stream next.
                drawnSizes[key] = nil
                // Never drawn, so nothing to come back to: the linger would only hold the core's
                // default subscription open. At a join of two hundred that is most of the call.
                guard let applied else {
                    setVideoConstraints(.init(isEnabled: false, isVisible: false, pixelSize: nil),
                                        memberID: tile.memberID,
                                        kind: tile.kind.videoStreamKind)
                    continue
                }
                setVideoConstraints(.init(isEnabled: true, isVisible: false, pixelSize: applied.pixelSize),
                                    memberID: tile.memberID,
                                    kind: tile.kind.videoStreamKind)
                pendingReleases[tile] = clock.schedule(after: Self.releaseLinger) { [weak self] in self?.release(tile) }
            } else if paused.contains(tile) {
                setVideoConstraints(.init(isEnabled: true, isVisible: false, pixelSize: applied?.pixelSize),
                                    memberID: tile.memberID,
                                    kind: tile.kind.videoStreamKind)
            } else if let largest = drawnSizes[key]?.values.max(by: { $0.width * $0.height < $1.width * $1.height }) {
                // Back on screen with its view still mounted: nothing else will ask for it.
                setVideoConstraints(.init(isEnabled: true, isVisible: true, pixelSize: largest),
                                    memberID: tile.memberID,
                                    kind: tile.kind.videoStreamKind)
            }
            // Otherwise it is the tile's own attach that says it is being drawn again and at
            // what size.
        }
    }
    
    /// Declares which tiles the layout wants full records for (003 R52, R55). The core republishes
    /// the roster on every declaration, so an equal window must never reach it: the layout
    /// recomputes on every scroll and most passes land on the same rows.
    public func setDetailWindow(_ window: MatrixRTCDetailWindow) {
        guard window != appliedDetailWindow else { return }
        appliedDetailWindow = window
        MatrixRTCLog.info("Detail window ranks \(window.ranks.lowerBound)..<\(window.ranks.upperBound) also \(window.also.map { "\($0.memberID)/\($0.kind)" })")
        let mediaSession = mediaSession
        let also = window.also.map { FfiTileId(memberId: $0.memberID, kind: $0.kind.ffi) }
        mediaRequests.async {
            mediaSession.setDetailWindow(offset: UInt32(clamping: window.ranks.lowerBound),
                                         len: UInt32(clamping: window.ranks.count),
                                         also: also)
        }
    }
    
    /// At or below this many remote tiles the core orders them by join time, heroes first, rather
    /// than by what people are doing, so a small call does not shuffle.
    public func setRankingThreshold(_ tiles: Int) {
        let threshold = UInt32(clamping: tiles)
        guard threshold != appliedRankingThreshold else { return }
        appliedRankingThreshold = threshold
        let mediaSession = mediaSession
        mediaRequests.async {
            mediaSession.setRankingThreshold(tiles: threshold)
        }
    }
    
    /// The last window declared, for a dump or a test.
    public var detailWindow: MatrixRTCDetailWindow? {
        appliedDetailWindow
    }
    
    /// The second step of ``setVideoVisibility(paused:released:)``, once the stream has stayed unwatched.
    private func release(_ tile: MatrixRTCTileID) {
        pendingReleases[tile] = nil
        // It may have come back while this was waiting, in which case the cancel above raced us.
        guard releasedVideoStreams.contains(tile) else { return }
        let applied = appliedConstraints[MatrixRTCStreamRef(tile)]
        setVideoConstraints(.init(isEnabled: false, isVisible: false, pixelSize: applied?.pixelSize),
                            memberID: tile.memberID,
                            kind: tile.kind.videoStreamKind)
    }
    
    // MARK: - Teardown
    
    public func disconnect() async {
        hasEnded = true
        stopCameraCapture()
        cameraPublication?.task.cancel()
        // First: everything below tears the call down, and none of it may sound like people leaving.
        joinLeaveSoundPolicy.silence()
        pendingReleases.values.forEach { $0.cancel() }
        pendingReleases.removeAll()
        tasks.forEach { $0.cancel() }
        keySpells.values.forEach { $0.cancel() }
        reactionTimers.values.joined().forEach { $0.cancel() }
        reactionTimers.removeAll()
        reactions.removeAll()
        tasks.removeAll()
        audioLevelFlush?.cancel()
        audioLevelFlush = nil
        updateMicrophoneRecovery(.ready)
        updateCameraRecovery(.ready)
        microphone.stop()
        await screenShare.stop()
        playbackSinks.values.forEach { $0.stop() }
        playbackSinks.removeAll()
        videoSources.values.forEach { $0.close() }
        videoSources.removeAll()
        releasedVideoStreams.removeAll()
        stageVisibility = ([], [])
        outsideStageVideoStreams.removeAll()
        // Detaches every node media added in one hop. Each `stop()` above only flips a flag and
        // enqueues its detach, so the whole audio teardown costs this actor microseconds rather
        // than blocking it on graph reconfiguration — which is what the render thread used to
        // deadlock against. The engine itself is the call's, and outlives this.
        audioEngine.releaseMedia()
        do {
            try await mediaSession.disconnect()
        } catch {
            MatrixRTCLog.warning("Failed to disconnect the media session: \(error)")
        }
        eventsContinuation.finish()
    }
    
    // MARK: - Private
    
    private var currentInterfaceOrientation: UIInterfaceOrientation {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.interfaceOrientation ?? .portrait
    }
    
    /// The ranked tiles, pushed. Latest-value-wins on the far side, so falling behind costs the
    /// intermediate rosters rather than building a backlog of superseded ones.
    private func pumpTileRoster() async {
        while !Task.isCancelled, let roster = await mediaSession.nextRoster() {
            apply(roster)
        }
        MatrixRTCLog.debug("Tile roster pump stopped")
    }
    
    private func pumpLocalState() async {
        while !Task.isCancelled, let state = await mediaSession.nextLocalState() {
            apply(state)
        }
        MatrixRTCLog.debug("Local state pump stopped")
    }
    
    private func pumpInterruptions() async {
        while !Task.isCancelled, let record = await mediaSession.nextInterruptions() {
            apply(record)
        }
        MatrixRTCLog.debug("Interruptions pump stopped")
    }
    
    private func apply(_ roster: FfiTileRoster) {
        guard !hasEnded else { return }
        let mapped = MatrixRTCTileRoster(roster, localMemberID: localMemberID, previous: tiles, participants: mediaSession.participants)
        // Bail before assigning, for the reason `refreshParticipants` gives: every tile view reads
        // this, and per-tile state publishes immediately rather than waiting out the model's
        // reorder window, so an unconditional write would rebuild the stage on every flicker.
        guard mapped != tiles else { return }
        if mapped.order.map(\.id) != tiles.order.map(\.id) {
            MatrixRTCLog.info("Tiles (\(mapped.order.count)): \(mapped.order.map { "\($0.id.memberID)/\($0.id.kind)\($0.isHero ? " hero" : "")" })")
        }
        if mapped.detail.values.compactMap(\.peerInterruption) != tiles.detail.values.compactMap(\.peerInterruption) {
            MatrixRTCLog.info("Peer interruptions changed: \(mapped.detail.values.compactMap(\.peerInterruption))")
        }
        tiles = mapped
        reconcilePlayback()
        reconcileKeySpells()
    }
    
    /// From both the tiles and the record: a change reaches the tiles first (C5), and a spell has to
    /// have begun by then or the tile draws its spinner for the moment in between.
    private func reconcileKeySpells() {
        let unableToDecrypt = Set(interruptions.unableToDecrypt)
            .union(tiles.detail.values.filter { $0.unableToDecrypt != nil }.map(\.memberID))
        for memberID in Set(keySpells.keys).subtracting(unableToDecrypt) {
            keySpells.removeValue(forKey: memberID)?.cancel()
            membersMissingKeys.remove(memberID)
        }
        // Kept once it has fired, so a spell that outlasts the wait is not granted a second one.
        for memberID in unableToDecrypt where keySpells[memberID] == nil {
            keySpells[memberID] = clock.schedule(after: Self.keysMissingAfter) { [weak self] in
                self?.membersMissingKeys.insert(memberID)
            }
        }
    }
    
    private func apply(_ state: FfiLocalState?) {
        let mapped = state.map { MatrixRTCLocalState($0, localMemberID: localMemberID) }
        guard mapped != localState else { return }
        localState = mapped
        reconcileScreenShare()
    }
    
    /// Logged whole on every change: it is a handful of short lists, and a rageshake of a call that
    /// went wrong is read for exactly when each cause came and went.
    private func apply(_ record: FfiInterruptions) {
        let mapped = MatrixRTCInterruptions(record)
        guard mapped != interruptions else { return }
        MatrixRTCLog.info("Interruptions: \(mapped)")
        interruptions = mapped
        reconcileKeySpells()
    }
    
    private func pumpEvents() async {
        while !Task.isCancelled, let ffiEvent = await mediaSession.nextEvent() {
            guard let event = MatrixRTCCallEvent(ffiEvent) else { continue }
            handle(event)
            eventsContinuation.yield(event)
        }
        MatrixRTCLog.debug("Media event pump stopped")
    }
    
    private func handle(_ event: MatrixRTCCallEvent) {
        switch event {
        case .frameEncryptionState(let memberID, let state):
            if frameEncryption[memberID] != state {
                MatrixRTCLog.warning("Frame encryption \(state) for \(memberID) (was \(frameEncryption[memberID].map { "\($0)" } ?? "unknown"))")
            }
            frameEncryption[memberID] = state
        case .keyDiscarded(let memberID, let reason):
            MatrixRTCLog.warning("Key for \(memberID) discarded: \(reason)")
        case .keyImported(let memberID, let keyIndex):
            MatrixRTCLog.info("Key index \(keyIndex) imported for \(memberID)")
        case .ownMediaConnectionDegraded(let degraded):
            isOwnMediaDegraded = degraded
        case .participantJoined(let memberID, _, let participantCount):
            playJoinLeaveSound(.join, for: memberID, participantCount: participantCount)
        case .participantLeft(let memberID, let participantCount):
            playJoinLeaveSound(.leave, for: memberID, participantCount: participantCount)
        case .handRaised(let memberID, _):
            playRaisedHandSound(for: memberID)
        case .reaction(let memberID, let emoji, let name, let sound):
            receiveReaction(from: memberID, emoji: emoji, name: name, sound: sound)
        case .streamStarted(let memberID, let kind):
            reopenStream(of: memberID, kind: kind)
        default:
            break
        }
    }
    
    // MARK: - Sound effects
    
    /// One line per announced change, played or not, so a rageshake can show how often a membership
    /// lapses and returns (024's open question).
    private func playJoinLeaveSound(_ sound: CallSoundEffect, for memberID: String, participantCount: Int) {
        let plays = joinLeaveSoundPolicy.shouldPlay(sound, participantCount: participantCount, at: elapsed())
        MatrixRTCLog.info("\(memberID) \(sound == .join ? "joined" : "left"), \(participantCount) in the call: \(plays ? "playing" : "silent")")
        if plays {
            audio.play(sound)
        }
    }
    
    private func playRaisedHandSound(for memberID: String) {
        let plays = RaisedHandSoundPolicy.shouldPlay(order: tiles.order, localMemberID: localMemberID)
        MatrixRTCLog.info("\(memberID) raised a hand: \(plays ? "playing" : "silent, one-to-one")")
        if plays {
            audio.play(.raiseHand)
        }
    }
    
    // MARK: - Reactions
    
    /// Which reactions arrive at all is the core's: only while we are in the call, never a replay,
    /// and never a member's second inside three seconds. What is left here is the user's preference,
    /// the spread, and how long it lasts.
    private func receiveReaction(from memberID: String, emoji: String, name: String, sound: String) {
        let mode = reactionsMode
        MatrixRTCLog.info("\(memberID) reacted \(name): \(mode)")
        guard mode != .off else { return }
        nextReactionID += 1
        let id = nextReactionID
        let spread = min(max(reactionSpread(), .zero), Self.maximumReactionSpread)
        let reaction = MatrixRTCReaction(id: id, memberID: memberID, emoji: emoji, sound: sound, spread: spread)
        let show = clock.schedule(after: spread) { [weak self] in
            guard let self else { return }
            reactions.append(reaction)
            // With its bubble, not on arrival (R2b); and by the preference it arrived under (R15).
            if mode == .withSound {
                audio.playReaction(reaction.sound)
            }
        }
        let end = clock.schedule(after: MatrixRTCReaction.lifetime) { [weak self] in
            self?.reactions.removeAll { $0.id == id }
            self?.reactionTimers[id] = nil
        }
        reactionTimers[id] = [show, end]
    }
    
    /// Reached from the roster only; the dictionary claim keeps a member from being played twice.
    private func playAudio(of memberID: String) {
        guard memberID != localMemberID, playbackSinks[memberID] == nil else { return }
        guard let stream = mediaSession.audioStream(memberId: memberID, kind: .microphone) else {
            // Said once: a member the SFU relays to everyone else but whose microphone never reaches
            // our roster used to look exactly like a quiet participant. The next roster tries again.
            if membersWithoutMicrophone.insert(memberID).inserted {
                MatrixRTCLog.warning("\(memberID) publishes no microphone stream, so they cannot be heard here")
            }
            return
        }
        membersWithoutMicrophone.remove(memberID)
        let sink = AudioPlaybackSink(memberID: memberID,
                                     engine: audioEngine,
                                     onFirstFrame: { [weak self] _ in
                                         Task { @MainActor in
                                             guard let self, !self.hasEnded, !self.hasDecodedRemoteAudio else { return }
                                             self.hasDecodedRemoteAudio = true
                                             self.onFirstRemoteAudioDecoded?()
                                         }
                                     },
                                     onLevel: { [weak self] memberID, level in
                                         Task { @MainActor in self?.setAudioLevel(level, for: memberID) }
                                     })
        playbackSinks[memberID] = sink
        sink.start(stream: stream)
        MatrixRTCLog.info("Playing audio of \(memberID)")
    }
    
    /// A stream that starts while we already read it is a new track under the same name: the core
    /// reports a stream started only after it stopped, and a LiveKit full restart replaces every
    /// track that way. What we hold reads the old track, which sends nothing again and whose
    /// `next()` never returns, so neither the roster nor a tile would ever open the new one: after
    /// a phone came back from 30 s offline, everyone stayed frozen on their last frame.
    private func reopenStream(of memberID: String, kind: MatrixRTCStreamKind) {
        switch kind {
        case .microphone:
            guard let sink = playbackSinks.removeValue(forKey: memberID) else { return }
            MatrixRTCLog.info("Reopening the audio of \(memberID) on its new track")
            sink.stop()
            playAudio(of: memberID)
        case .camera, .screenShare:
            guard let source = videoSources[MatrixRTCStreamRef(memberID: memberID, kind: kind)] else { return }
            MatrixRTCLog.info("Reopening the \(kind) of \(memberID) on its new track")
            source.reopen()
        case .screenShareAudio, .data:
            break
        }
    }
    
    private func stopPlayback(of memberID: String) {
        playbackSinks.removeValue(forKey: memberID)?.stop()
        audioLevels[memberID] = nil
        pendingAudioLevels[memberID] = nil
        // Suspended rather than closed: see `RemoteVideoSource.suspend`. A tile that does go away
        // detaches as usual, and the source goes idle like any other.
        for (key, source) in videoSources where key.memberID == memberID {
            source.suspend()
        }
    }
    
    /// Meters report ten times a second *per member*; published one by one, an eleven-person call
    /// would rebuild every tile over a hundred times a second. Levels are collected here and
    /// published in one batch per sample period, which is all a meter needs.
    ///
    /// This is the *level*, not whether somebody is speaking. Those used to be the same code: the
    /// level was thresholded here to synthesise a speaker set, because the transport's own
    /// active-speaker events had not been seen through the core. The model ranks on its own signal
    /// now and publishes `speaking` on each tile, so a locally derived answer would only be a second
    /// opinion for the ring to disagree with the order about.
    private static let audioLevelSamplePeriod: Duration = .milliseconds(100)
    @ObservationIgnored private var pendingAudioLevels: [String: MatrixRTCAudioLevel] = [:]
    @ObservationIgnored private var audioLevelFlush: Task<Void, Never>?
}

// MARK: - Transport levels, statistics and mute

extension MatrixRTCMediaSession {
    private func setAudioLevel(_ level: MatrixRTCAudioLevel, for memberID: String?) {
        guard let memberID else { return }
        pendingAudioLevels[memberID] = level
        guard audioLevelFlush == nil else { return }
        let clock = clock
        audioLevelFlush = Task { [weak self] in
            try? await clock.sleep(for: Self.audioLevelSamplePeriod)
            guard !Task.isCancelled else { return }
            self?.flushAudioLevels()
        }
    }
    
    private func flushAudioLevels() {
        audioLevelFlush = nil
        guard !pendingAudioLevels.isEmpty else { return }
        var levels = audioLevels
        for (memberID, level) in pendingAudioLevels {
            levels[memberID] = level
        }
        pendingAudioLevels.removeAll(keepingCapacity: true)
        // Deliberately unguarded, unlike `refreshParticipants()` above: `MatrixRTCAudioLevel` carries
        // a monotonic `frameCount`, so two flushes for a live member never compare equal and the
        // guard could not fire. Nothing observing this may project it into a view.
        audioLevels = levels
    }
    
    /// RTCP reports arrive about once a second; polling faster only repeats values.
    private func pollReceiveStats() async {
        while !Task.isCancelled {
            try? await clock.sleep(for: .seconds(1))
            // One round trip for the streams we draw, not one per member: at two hundred participants
            // the old loop was two hundred sequential awaits a second, for tiles nobody was looking at.
            let streams = Self.streamsToPoll(tiles: tiles, released: releasedVideoStreams, localMemberID: localMemberID)
            var stats = [MatrixRTCStreamRef: MatrixRTCReceiveStats]()
            if !streams.isEmpty {
                let answered = await mediaSession.receiveStatsFor(streams: streams.map { FfiStreamRef(memberId: $0.memberID, kind: $0.kind.ffi) })
                for entry in answered {
                    // Null until the first RTCP report, which is not the same as zero.
                    if let counters = entry.stats {
                        stats[MatrixRTCStreamRef(memberID: entry.memberId, kind: .init(entry.kind))] = .init(counters)
                    }
                }
            }
            // The same guard as `refreshParticipants()` above. Its reach is modest -- the counters
            // move whenever audio is arriving -- but alone in a call this is empty every second.
            if stats != receiveStats {
                receiveStats = stats
            }
        }
    }
    
    /// The streams one stats sample asks about: every remote tile we are drawing -- the order minus
    /// what ``setReleasedVideoStreams(_:)`` has released -- then one microphone per member among
    /// them. In that order, without repeats, so the answer reads as the stage does.
    static func streamsToPoll(tiles: MatrixRTCTileRoster, released: Set<MatrixRTCTileID>, localMemberID: String) -> [MatrixRTCStreamRef] {
        let drawn = tiles.order.map(\.id).filter { $0.memberID != localMemberID && !released.contains($0) }
        var seen = Set<String>()
        let microphones = drawn.compactMap { tile -> MatrixRTCStreamRef? in
            seen.insert(tile.memberID).inserted ? MatrixRTCStreamRef(memberID: tile.memberID, kind: .microphone) : nil
        }
        return drawn.map(MatrixRTCStreamRef.init) + microphones
    }
    
    private func setTransportMuted(_ kind: MatrixRTCStreamKind, muted: Bool) async {
        do {
            try await mediaSession.setLocalMuted(kind: kind.ffi, muted: muted)
        } catch {
            MatrixRTCLog.warning("Could not tell the transport \(kind) is \(muted ? "muted" : "unmuted"): \(error)")
        }
    }
}

/// Fans the local camera frames out to every self-view slot.
public final nonisolated class LocalVideoFanOut: Sendable {
    private let slots = Mutex<[UUID: VideoFrameSlot]>([:])
    
    public func attach(_ slot: VideoFrameSlot) {
        slots.withLock { $0[slot.id] = slot }
    }
    
    public func detach(_ slot: VideoFrameSlot) {
        slots.withLock { $0[slot.id] = nil }; slot.clear()
    }
    
    func offer(_ frame: MatrixRTCVideoFrame) {
        for slot in slots.withLock({ Array($0.values) }) {
            slot.offer(frame)
        }
    }
}

private extension Clock where Duration == Swift.Duration {
    /// Runs `body` on the main actor once `duration` has passed on this clock, unless cancelled first.
    ///
    /// The deadline is taken now, not in the task: a `sleep(for:)` there reads the clock whenever the
    /// task first runs, which on a manual clock can be after it was advanced past the deadline.
    func schedule(after duration: Duration, _ body: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        let deadline = now.advanced(by: duration)
        return Task { @MainActor in
            try? await sleep(until: deadline, tolerance: nil)
            guard !Task.isCancelled else { return }
            body()
        }
    }
}
