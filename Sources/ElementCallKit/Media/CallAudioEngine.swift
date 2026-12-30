//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import AudioToolbox
import AVFoundation
import Synchronization

/// One `AVAudioEngine` for both directions: the platform's echo cancellation only works when the
/// microphone and the speaker live in the same IO unit.
///
/// Under CallKit the engine must only start once the provider activated the audio session
/// (`didActivate`), never before — starting early yields silence or `-10868`.
final nonisolated class CallAudioEngine: @unchecked Sendable {
    /// Every `AVAudioEngine` mutation happens here, in order, and nothing else does.
    ///
    /// This used to be an `NSLock`, and the difference matters. The engine takes its own recursive
    /// mutex and then the render graph's, so any thread holding a lock across an engine call while
    /// the render thread wants the same lock closes a cycle. A serial queue gives the same mutual
    /// exclusion over the state below with nothing the real-time thread can ever block on, and it
    /// keeps graph reconfiguration off the main thread at hang-up.
    ///
    /// **Never `sync` onto this queue, and never from inside it.**
    /// `AVAudioEngineConfigurationChange` is posted *synchronously* by `attach` and `connect`, so
    /// this queue can be mid-attach at the moment a restart is enqueued.
    private let queue = DispatchQueue(label: "io.element.elementcall.audio-engine", qos: .userInitiated)
    
    private let engine = AVAudioEngine()
    
    /// The hardware input format, published as a value for the render path to read.
    ///
    /// Asking the engine for this is a mutex acquisition, and the microphone sink block used to do
    /// exactly that on the real-time thread — which deadlocked hang-up against `detach`. Readers
    /// take the snapshot; only this class asks the engine.
    let inputFormat = InputFormatSnapshot()
    
    // Everything below is confined to `queue`.
    private var isVoiceProcessingConfigured = false
    private var inputTap: MicrophoneTap?
    private var sinkNode: AVAudioSinkNode?
    private var renderBlocks = [String: SourceRenderBlock]()
    private var sourceNodes = [String: AVAudioSourceNode]()
    private var soundEffectBlock: SourceRenderBlock?
    private var soundEffectNode: AVAudioSourceNode?
    /// An activation can precede the hardware publishing its new input format.
    /// Only an explicit stop retires a start waiting for that configuration change.
    private enum RunState {
        case stopped, waitingForInput, running
    }
    
    private var runState: RunState = .stopped
    private let recoveryStorage = Mutex<(state: MatrixRTCMediaRecoveryState, frameAttempt: UUID?)>((.ready, nil))
    private var recoveryChanged: (@Sendable () -> Void)?
    private var onStarted: (@Sendable () -> Void)?
    private var onWaitingForInput: (@Sendable () -> Void)?
    private var recovery = MediaRestart() {
        didSet {
            recoveryStorage.withLock { $0 = (recovery.reportedState, recovery.frameAttempt) }
            guard recovery.reportedState != oldValue.reportedState else { return }
            recoveryChanged?()
        }
    }
    
    private var configurationObserver: NSObjectProtocol?
    
    /// Boxed rather than stored bare for the reason given in AGENTS.md: a function value copied in
    /// and out of storage reabstracts on every copy, and these are re-read on every restart.
    ///
    /// `@unchecked` because AVFAudio's block typealiases are not `@Sendable`, and the attribute
    /// cannot be applied to a typealias, so there is no way to state what is actually true here:
    /// the only blocks stored here are `AudioPlaybackRenderer.renderBlock`
    /// and `CallSoundEffectRenderer.renderBlock`, and each of those
    /// captures exactly one object, itself
    /// `@unchecked Sendable` and hand-synchronised for the render thread. Re-declaring Apple's
    /// signatures with `@Sendable` would make it checked, at the cost of duplicating them.
    private struct SourceRenderBlock: @unchecked Sendable {
        let block: AVAudioSourceNodeRenderBlock
    }
    
    init() {
        // Posted synchronously on whichever thread reconfigured the graph — which may be `queue`
        // itself, mid-attach — so the restart must be enqueued rather than run here.
        configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                                       object: engine,
                                                                       queue: nil) { [weak self] _ in
            MatrixRTCLog.info("Audio engine configuration changed, restarting")
            self?.restart()
        }
    }
    
    deinit {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        // Safe to touch the engine off the queue only because every block enqueued below upgrades a
        // weak self: none can be running while this is, and none still queued will do anything. If
        // a future change captures self strongly in one of them, deinit becomes unreachable and
        // this stops being true. A running engine that outlives the owner of its render blocks
        // renders from freed memory.
        engine.stop()
    }
    
    /// The tap owns both the real-time callback and the generation of the buffered samples.
    func installInputSink(_ tap: MicrophoneTap) {
        queue.async { [weak self] in
            guard let self else { return }
            inputTap = tap
            attachInputSink()
        }
    }
    
    /// Detaching the sink was missing entirely: `MicrophoneCapturer.stop()` cancelled its drainer
    /// and left the node firing into a ring nobody read for the rest of the process's life, which
    /// is why the render thread was still contending for the engine's mutex during teardown.
    func removeInputSink() {
        queue.async { [weak self] in
            guard let self else { return }
            inputTap = nil
            if let sinkNode {
                engine.detach(sinkNode)
                self.sinkNode = nil
            }
        }
    }
    
    func addSourceNode(for memberID: String, render: @escaping AVAudioSourceNodeRenderBlock) {
        let boxed = SourceRenderBlock(block: render)
        queue.async { [weak self] in
            guard let self else { return }
            renderBlocks[memberID] = boxed
            attachSourceNode(for: memberID)
        }
    }
    
    func removeSourceNode(for memberID: String) {
        queue.async { [weak self] in
            guard let self else { return }
            renderBlocks[memberID] = nil
            guard let node = sourceNodes.removeValue(forKey: memberID) else { return }
            // `detach` disconnects. The explicit `disconnectNodeInput` that used to sit here was a
            // no-op anyway: a source node has no input bus.
            engine.detach(node)
        }
    }
    
    /// The call's sound effects: one node for the life of the call, mixed like a member.
    /// Not keyed with the members, so no member ID can ever collide with it.
    func setSoundEffectSource(render: @escaping AVAudioSourceNodeRenderBlock) {
        let boxed = SourceRenderBlock(block: render)
        queue.async { [weak self] in
            guard let self else { return }
            soundEffectBlock = boxed
            // Decoding can finish before activation or during teardown. Accessing mainMixerNode
            // then opens the output device. startNow installs the saved block on each start.
            guard runState == .running else { return }
            attachSoundEffectNode()
        }
    }
    
    /// Call from CallKit's `didActivate` (or directly on the simulator, where CallKit never activates).
    func start() {
        queue.async { [weak self] in self?.startNow() }
    }
    
    func setOnStarted(_ callback: (@Sendable () -> Void)?) {
        queue.async { [weak self] in
            guard let self else { return }
            onStarted = callback
            if runState == .running {
                callback?()
            }
        }
    }
    
    func setOnWaitingForInput(_ callback: (@Sendable () -> Void)?) {
        queue.async { [weak self] in
            guard let self else { return }
            onWaitingForInput = callback
            if runState == .waitingForInput {
                callback?()
            }
        }
    }
    
    /// Call from CallKit's `didDeactivate`; the session itself is CallKit's to deactivate.
    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            // A successful first start after a hold must notify even when it needs no retries.
            stopNow(resuming: true)
            MatrixRTCLog.info("Audio engine stopped")
        }
    }
    
    /// Takes out what media put in — the microphone sink and every member — in one hop, and leaves
    /// the sound effects playing: the engine is the call's, from the join, and a call that ends by
    /// a decline still has its sound to finish after media is gone (030 R25).
    ///
    /// Stopped around the detach rather than detaching from a running graph, for the reason
    /// ``shutdown()`` gives; the sounds pause for that hop and pick up where they were.
    func releaseMedia() {
        queue.async { [weak self] in
            guard let self else { return }
            recoveryChanged = nil
            let wasRunning = runState == .running
            stopNow()
            if let sinkNode {
                engine.detach(sinkNode)
                self.sinkNode = nil
            }
            for node in sourceNodes.values {
                engine.detach(node)
            }
            sourceNodes.removeAll()
            renderBlocks.removeAll()
            inputTap = nil
            if wasRunning {
                startNow()
            }
            MatrixRTCLog.info("Audio engine released media")
        }
    }
    
    /// Tears the whole graph down in one hop, at the end of the call: straight after a hang-up, and
    /// once the end sound has played after a decline or a timeout.
    ///
    /// Detaching ten remote members one call at a time is ten graph reconfigurations, each able to
    /// post its own configuration-change notification while the previous one is still settling.
    func shutdown() {
        queue.async { [weak self] in
            guard let self else { return }
            stopNow()
            if let sinkNode {
                engine.detach(sinkNode)
                self.sinkNode = nil
            }
            for node in sourceNodes.values {
                engine.detach(node)
            }
            sourceNodes.removeAll()
            renderBlocks.removeAll()
            if let soundEffectNode {
                engine.detach(soundEffectNode)
                self.soundEffectNode = nil
            }
            soundEffectBlock = nil
            inputTap = nil
            onStarted = nil
            onWaitingForInput = nil
            recoveryChanged = nil
            releaseVoiceProcessing()
            MatrixRTCLog.info("Audio engine shut down")
        }
    }
    
    /// A stopped engine still owns its voice-processing I/O unit for as long as it lives, and the
    /// next call's engine cannot enable its own while it does: `setVoiceProcessingEnabled` raises an
    /// Objective-C exception and the app dies. On an iPhone the second call of a run did exactly
    /// that whenever the first call's objects outlived its end. Given up here, at the end of the
    /// call, so nothing depends on when the engine is finally released.
    private func releaseVoiceProcessing() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard isVoiceProcessingConfigured else { return }
        do {
            try engine.inputNode.setVoiceProcessingEnabled(false)
        } catch {
            MatrixRTCLog.warning("Could not turn voice processing off: \(error)")
        }
        isVoiceProcessingConfigured = false
    }
    
    // MARK: - Private
    
    /// What the input node currently reports, as a value. Only meaningful off the render thread.
    private var hardwareInputFormat: InputStreamFormat {
        dispatchPrecondition(condition: .onQueue(queue))
        return InputStreamFormat(engine.inputNode.outputFormat(forBus: 0))
    }
    
    private func stopNow(resuming: Bool = false) {
        dispatchPrecondition(condition: .onQueue(queue))
        if runState == .running {
            engine.stop()
        }
        // Retire the old input before a drainer can see the next recovery's frame token.
        inputTap?.invalidateInput()
        recovery = MediaRestart(state: resuming ? .recovering : .ready)
        runState = .stopped
    }
    
    private func startNow() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard runState != .running, recovery.pending == nil else { return }
        recovery.beginRetry()
        // Checked before *any* graph mutation, not just the input connect: the mixer-to-output
        // connect below is the same unprotected Objective-C call and fails the same way. Bailing
        // whole is also the honest answer -- with no session there is nothing to play out of
        // either. A format change can arrive without another CallKit activation.
        let hardware = hardwareInputFormat
        guard hardware.isUsable else {
            runState = .waitingForInput
            onWaitingForInput?()
            retryStart()
            MatrixRTCLog.warning("Waiting for a usable audio input format (\(hardware))")
            return
        }
        runState = .stopped
        if !isVoiceProcessingConfigured {
            // Voice processing (AEC/AGC/NS) must be enabled before prepare(), and only once the
            // session is active or the input format reads as 0 Hz.
            do {
                try engine.inputNode.setVoiceProcessingEnabled(true)
            } catch {
                // The simulator has no voice processing; a call without AEC still works.
                MatrixRTCLog.warning("Voice processing unavailable: \(error)")
            }
            isVoiceProcessingConfigured = true
        }
        // Keep the output path alive even with no remote member yet, so the mixer format is fixed.
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
        
        // Rebuilt from the stored blocks on every start, not just the first. A configuration change
        // leaves the nodes attached but their connections gone and hands the input node a new
        // format, so a restart that only called `engine.start()` would come back deaf. This is what
        // the old `onConfigurationChange` hook was for — nothing ever assigned it, so the reinstall
        // simply never happened. Doing it here leaves no window in which the graph is up but the
        // sink is not.
        attachInputSink()
        for memberID in renderBlocks.keys {
            attachSourceNode(for: memberID)
        }
        attachSoundEffectNode()
        
        engine.prepare()
        do {
            try engine.start()
        } catch {
            MatrixRTCLog.error("Failed starting the audio engine: \(error)")
            if Self.isTemporaryStartFailure(error) {
                // Keep waiting for a hardware route or configuration change even if backoff retires.
                runState = .waitingForInput
                onWaitingForInput?()
                retryStart()
            } else {
                recovery.stopRetrying()
            }
            return
        }
        runState = .running
        // The hardware format is only real once the engine is running, and a restart after a route
        // change lands here with a different one.
        let format = engine.inputNode.outputFormat(forBus: 0)
        inputFormat.store(InputStreamFormat(format))
        onStarted?()
        MatrixRTCLog.info("Audio engine started, input \(format)")
    }
    
    static func isTemporaryStartFailure(_ error: Error) -> Bool {
        let code = (error as NSError).code
        if code == Int(kAudioUnitErr_CannotDoInCurrentContext) {
            return true
        }
        let temporary: [AVAudioSession.ErrorCode] = [.isBusy, .insufficientPriority, .cannotStartPlaying,
                                                     .cannotStartRecording, .resourceNotAvailable, .sessionNotActive]
        return temporary.contains { Int($0.rawValue) == code }
    }
    
    private func retryStart() {
        guard let ticket = recovery.schedule() else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(ticket.delayMilliseconds)) { [weak self] in
            guard let self, recovery.claim(ticket) else { return }
            startNow()
        }
    }
    
    private func restart() {
        queue.async { [weak self] in
            guard let self, runState != .stopped else { return }
            if runState == .waitingForInput {
                guard hardwareInputFormat.isUsable else { return }
                recovery.cancelPending()
                startNow()
                return
            }
            guard recovery.pending == nil else { return }
            stopNow(resuming: recovery.state != .ready)
            // One hop, so two notifications in quick succession cannot interleave a stop with a
            // start and leave the engine down.
            startNow()
        }
    }
    
    private func attachInputSink() {
        dispatchPrecondition(condition: .onQueue(queue))
        if let sinkNode {
            engine.detach(sinkNode)
            self.sinkNode = nil
        }
        guard let inputTap else { return }
        // installInputSink can land before the session is active -- always on an iOS app running
        // on macOS, where CallKit never activates it, and racily on iOS if the microphone is
        // published first. The receiver stays stored, so `startNow` attaches it once the format
        // is real; connecting against an unusable one would kill the process instead.
        let hardware = hardwareInputFormat
        guard hardware.isUsable else {
            MatrixRTCLog.warning("Input format \(hardware) is unusable; deferring the microphone sink")
            return
        }
        // Published before the node goes live: the block reads the format on its very first
        // callback, and the engine may already be running.
        inputFormat.store(hardware)
        let node = AVAudioSinkNode(receiverBlock: inputTap.receiverBlock)
        engine.attach(node)
        // The sink takes the input node's own format; converting happens off the render thread.
        engine.connect(engine.inputNode, to: node, format: nil)
        sinkNode = node
    }
    
    private func attachSourceNode(for memberID: String) {
        dispatchPrecondition(condition: .onQueue(queue))
        if let existing = sourceNodes.removeValue(forKey: memberID) {
            engine.detach(existing)
        }
        guard let render = renderBlocks[memberID] else { return }
        let node = AVAudioSourceNode(format: AudioFormat.float32, renderBlock: render.block)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: AudioFormat.float32)
        sourceNodes[memberID] = node
    }
    
    private func attachSoundEffectNode() {
        dispatchPrecondition(condition: .onQueue(queue))
        if let soundEffectNode {
            engine.detach(soundEffectNode)
            self.soundEffectNode = nil
        }
        guard let soundEffectBlock else { return }
        let node = AVAudioSourceNode(format: AudioFormat.float32, renderBlock: soundEffectBlock.block)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: AudioFormat.float32)
        soundEffectNode = node
    }
}

// MARK: - Capture recovery

nonisolated extension CallAudioEngine {
    /// Re-read the current state after crossing onto the main actor. An earlier
    /// queued notification can arrive after a stop or a successful restart.
    var recoverySnapshot: (state: MatrixRTCMediaRecoveryState, frameAttempt: UUID?) {
        recoveryStorage.withLock { $0 }
    }
    
    func confirmMicrophoneFrame(_ attempt: UUID) {
        queue.async { [weak self] in
            guard let self, runState == .running else { return }
            recovery.confirmFrame(attempt)
        }
    }
    
    func expireRecovery() {
        queue.async { [weak self] in self?.recovery.expire() }
    }
    
    func observeRecovery(whileSuspended: Bool, continuing publication: MatrixRTCMediaRecoveryState, _ changed: @escaping @Sendable () -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            // A hold before the call attached has no matching stop on this engine.
            if whileSuspended, runState == .stopped {
                recovery = MediaRestart(state: .recovering)
            } else if recovery.state == .ready {
                recovery = MediaRestart(continuing: publication)
            } else if publication == .unavailable {
                recovery.expire()
            }
            recoveryChanged = changed
            changed()
        }
    }
}
