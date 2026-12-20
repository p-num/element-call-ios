//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@preconcurrency import AVFoundation
import CoreMedia
import MatrixRtc
import Synchronization
import UIKit

/// The local camera, published straight from the capture queue (`captureVideo` is synchronous).
///
/// Turning the camera off releases the device — the indicator going out is the point — while the
/// track stays published and muted at the transport, so peers see a deliberate camera-off rather
/// than a track disappearing.
final nonisolated class CameraCapturer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// The cameras the capturer chooses between. One query for both it and ``hasFrontAndBack``, so
    /// the flip button is offered on exactly the devices where flipping changes something.
    private static func discoverCameras() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified).devices
    }
    
    /// The requested camera, or whatever exists rather than refusing.
    private static func camera(front: Bool) -> AVCaptureDevice? {
        let devices = discoverCameras()
        return devices.first { $0.position == (front ? .front : .back) } ?? devices.first
    }
    
    /// The camera's format and the size its frames are sent at, from the formats our pixel format
    /// comes in: another subtype would be converted on every frame.
    private static func captureFormat(of device: AVCaptureDevice) -> (AVCaptureDevice.Format, CameraCaptureFormat)? {
        let formats = device.formats.filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == pixelFormat }
        let candidates = formats.map { format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return CameraCaptureFormat.Candidate(width: Int(dimensions.width),
                                                 height: Int(dimensions.height),
                                                 maxFrameRate: format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0,
                                                 fieldOfView: Double(format.videoFieldOfView),
                                                 isBinned: format.isVideoBinned)
        }
        return CameraCaptureFormat.choose(from: candidates).map { (formats[$0.candidate], $0) }
    }
    
    private static let pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    
    /// The size the camera that ``start(track:)`` opens will send, for the publish that precedes it:
    /// the layers are derived from it, so it has to be what the frames really are.
    var publishedSize: CameraCaptureFormat.Size {
        Self.camera(front: isFrontFacing).flatMap(Self.captureFormat)?.1.output ?? CameraCaptureFormat.fallbackOutput
    }
    
    static var hasFrontAndBack: Bool {
        let positions = Set(discoverCameras().map(\.position))
        return positions.contains(.front) && positions.contains(.back)
    }
    
    /// Every format a camera offers, one per line: what a bug report needs to answer "what could this
    /// phone have captured", since the choice between them is ours.
    static func describeFormats(of device: AVCaptureDevice) -> String {
        let lines = device.formats.map { format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            let fourCC = String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: subtype >> $0) }, encoding: .ascii) ?? "\(subtype)"
            let rates = format.videoSupportedFrameRateRanges.map { "\(Int($0.minFrameRate))-\(Int($0.maxFrameRate))" }.joined(separator: ",")
            return "  \(dimensions.width)x\(dimensions.height) \(fourCC) \(rates) fps fov \(String(format: "%.1f", format.videoFieldOfView))\(format.isVideoBinned ? " binned" : "")"
        }
        return (["Camera formats, \(device.position == .front ? "front" : "back") \(device.localizedName):"] + lines).joined(separator: "\n")
    }
    
    private let queue = DispatchQueue(label: "io.element.matrixrtc.camera", qos: .userInitiated)
    private let state = Mutex<State>(.init())
    private let onLocalFrame: @Sendable (MatrixRTCVideoFrame) -> Void
    /// The system took the camera away (app in the background, another app using it) or gave it back.
    /// Without the multitasking-camera entitlement this fires on every backgrounding.
    @MainActor var onInterruption: (@MainActor @Sendable () async -> Void)?
    private var interruptionObservers: [NSObjectProtocol] = []
    @MainActor private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    @MainActor private var rotationObservation: NSKeyValueObservation?
    
    private struct State {
        var session: AVCaptureSession?
        var output: AVCaptureVideoDataOutput?
        var isSuspended = false
        var isInterrupted = false
        var recovery = MediaRestart()
        var track: FfiLocalTrack?
        var camera = CameraRotation(isFrontFacing: true, coordinatorAngle: nil)
        var interfaceOrientation: UIInterfaceOrientation = .portrait
    }
    
    /// - Parameter onLocalFrame: a copy of each published frame for the self view.
    init(onLocalFrame: @escaping @Sendable (MatrixRTCVideoFrame) -> Void) {
        self.onLocalFrame = onLocalFrame
        super.init()
        let center = NotificationCenter.default
        interruptionObservers = [
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: nil, queue: nil) { [weak self] notification in
                guard let self, let session = notification.object as? AVCaptureSession else { return }
                let reason = (notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int).flatMap(AVCaptureSession.InterruptionReason.init)
                MatrixRTCLog.info("Camera interrupted: \(reason.map { "\($0)" } ?? "unknown reason")")
                updateInterruption(true, for: session)
            },
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: nil, queue: nil) { [weak self] notification in
                guard let self, let session = notification.object as? AVCaptureSession else { return }
                MatrixRTCLog.info("Camera interruption ended")
                reconcileCapture(for: session, recovering: true)
            },
            // The one fact about heat a bug report can carry: the camera's encode is the call's
            // largest cost, and whether it heats a phone is measured rather than assumed.
            center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { _ in
                let state = switch ProcessInfo.processInfo.thermalState {
                case .nominal: "nominal"
                case .fair: "fair"
                case .serious: "serious"
                case .critical: "critical"
                @unknown default: "unknown"
                }
                MatrixRTCLog.info("Thermal state \(state)")
            }
        ]
    }
    
    deinit {
        interruptionObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }
    
    var isFrontFacing: Bool {
        state.withLock { $0.camera.isFrontFacing }
    }
    
    var recoveryState: MatrixRTCMediaRecoveryState {
        state.withLock { $0.recovery.reportedState }
    }
    
    func expireRecovery() {
        state.withLock { $0.recovery.expire() }
    }
    
    var isInterrupted: Bool {
        state.withLock { $0.isInterrupted }
    }
    
    func setSuspended(_ suspended: Bool) {
        let session = state.withLock { state -> AVCaptureSession? in
            guard state.isSuspended != suspended else { return nil }
            state.isSuspended = suspended
            state.recovery = MediaRestart(state: !suspended && state.session != nil ? .recovering : .ready)
            if suspended, state.session != nil {
                state.isInterrupted = true
            }
            return state.session
        }
        if let session {
            reconcileCapture(for: session, recovering: !suspended)
        }
    }
    
    @MainActor
    func attach(track: FfiLocalTrack?) {
        state.withLock { $0.track = track }
    }
    
    @MainActor
    func startCapture(continuing publication: MatrixRTCMediaRecoveryState) throws {
        try configureSession(front: isFrontFacing, continuing: publication)
    }
    
    /// Stops on the capture queue (never blocking the caller); the session is kept alive by the
    /// closure until it has really stopped, which is what makes dropping it safe.
    @MainActor
    func stop() {
        rotationObservation = nil
        rotationCoordinator = nil
        let session = state.withLock { state -> AVCaptureSession? in
            defer {
                state.recovery = MediaRestart()
                state.session = nil
                state.output = nil
                state.isInterrupted = false
                state.track = nil
            }
            return state.session
        }
        guard let session else { return }
        queue.async {
            session.stopRunning()
            MatrixRTCLog.info("Camera released")
        }
    }
    
    /// Asynchronous by nature: one camera closes and another opens.
    @MainActor
    func switchCamera() throws -> Bool {
        let front = !isFrontFacing
        try configureSession(front: front)
        return isFrontFacing
    }
    
    /// Fallback when the active camera has no usable capture angle.
    func setInterfaceOrientation(_ orientation: UIInterfaceOrientation) {
        state.withLock { $0.interfaceOrientation = orientation }
    }
    
    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate
    
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let planes = I420Repacker.repack(pixelBuffer) else { return }
        let (active, track, rotation, mirror, attempt) = state.withLock { state in
            (state.output === output && !state.isSuspended && !state.isInterrupted, state.track,
             state.camera.tag(for: state.interfaceOrientation), state.camera.isFrontFacing, state.recovery.frameAttempt)
        }
        guard active else { return }
        onLocalFrame(MatrixRTCVideoFrame(planes: planes, rotation: .init(rotation), isMirrored: mirror))
        guard let track else { return }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let timestampUs = Int64(CMTimeGetSeconds(timestamp) * 1_000_000)
        
        let frame = planes.ffiFrame(rotation: rotation, timestampUs: timestampUs)
        
        do {
            try track.captureVideo(frame: frame)
            if let attempt, state.withLock({ $0.recovery.confirmFrame(attempt) }) {
                notifyInterruption()
            }
        } catch {
            MatrixRTCLog.warning("captureVideo failed: \(error)")
        }
    }
    
    // MARK: - Private
    
    private func notifyInterruption() {
        Task { @MainActor [weak self] in await self?.onInterruption?() }
    }
    
    private func updateInterruption(_ interrupted: Bool, for session: AVCaptureSession) {
        let changed = state.withLock { state in
            guard state.session === session, !state.isSuspended else { return false }
            let previous = state.recovery.state
            if interrupted, previous != .ready {
                state.recovery = MediaRestart(state: .unavailable)
            }
            defer { state.isInterrupted = interrupted }
            return state.isInterrupted != interrupted || previous != state.recovery.state
        }
        if changed {
            notifyInterruption()
        }
    }
    
    private func reconcileCapture(for session: AVCaptureSession, recovering: Bool = false) {
        queue.async { [weak self] in
            guard let self else { return }
            // Re-read after the queue hop. Off, a flip or another hold can retire this start.
            guard let suspended = state.withLock({ $0.session === session ? $0.isSuspended : nil }) else { return }
            if suspended {
                session.stopRunning()
            } else {
                startCapture(session, recovering: recovering)
            }
        }
    }
    
    private func startCapture(_ session: AVCaptureSession, recovering: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        let retry = state.withLock { state -> Bool? in
            guard state.session === session, !state.isSuspended, state.recovery.pending == nil else { return nil }
            let previous = state.recovery.state
            state.recovery.beginRetry()
            return state.recovery.state != previous
        }
        guard let retry else { return }
        if retry {
            notifyInterruption()
        }
        if !session.isRunning, !session.isInterrupted {
            session.startRunning()
        }
        // While the system still owns the camera, its interruption-ended notification will wake us.
        // Only a failed reopen after that handoff warrants polling the device.
        if session.isInterrupted || session.isRunning || !recovering || AVCaptureDevice.authorizationStatus(for: .video) != .authorized {
            updateInterruption(session.isInterrupted || !session.isRunning, for: session)
            return
        }
        let (ticket, changed) = state.withLock { state -> (MediaRestart.Ticket?, Bool) in
            guard state.session === session, !state.isSuspended, state.isInterrupted else { return (nil, false) }
            let previous = state.recovery.state
            let ticket = state.recovery.schedule()
            return (ticket, previous != state.recovery.state)
        }
        if changed {
            notifyInterruption()
        }
        guard let ticket else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(ticket.delayMilliseconds)) { [weak self, weak session] in
            guard let self, let session,
                  state.withLock({ $0.session === session && !$0.isSuspended && $0.recovery.claim(ticket) }) else { return }
            startCapture(session, recovering: true)
        }
    }
    
    @MainActor
    private func observeRotation(of device: AVCaptureDevice, output: AVCaptureVideoDataOutput) {
        rotationObservation = nil
        // On a Mac the camera follows the window and the coordinator always reports zero.
        rotationCoordinator = ProcessInfo.processInfo.isiOSAppOnMac ? nil : AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        // The initial reading arrives synchronously before capture starts. Keep KVO outside the
        // frame lock and reject callbacks from a retired camera, even after a flip back to it.
        rotationObservation = rotationCoordinator?.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self, weak output] _, change in
            guard let self, let output else { return }
            state.withLock { state in
                guard state.output === output else { return }
                state.camera.coordinatorAngle = change.newValue
            }
        }
    }
    
    @MainActor
    private func configureSession(front: Bool, continuing publication: MatrixRTCMediaRecoveryState = .ready) throws {
        guard let device = Self.camera(front: front) else {
            throw MatrixRTCError.media("No camera available")
        }
        MatrixRTCLog.debug(Self.describeFormats(of: device))
        guard let (format, choice) = Self.captureFormat(of: device) else {
            throw MatrixRTCError.media("No camera format in \(Self.pixelFormat)")
        }
        let input = try AVCaptureDeviceInput(device: device)
        
        let output = AVCaptureVideoDataOutput()
        // The output scales to the size the layers were declared for; iOS honours the size keys.
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Self.pixelFormat,
                                kCVPixelBufferWidthKey as String: choice.output.width,
                                kCVPixelBufferHeightKey as String: choice.output.height]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        
        let session = AVCaptureSession()
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw MatrixRTCError.media("Cannot configure the camera session")
        }
        session.addInput(input)
        session.addOutput(output)
        // After the input is added, and with no `sessionPreset`: a preset applies its own format.
        // Setting the format is what moves the session to `.inputPriority`, and it holds through
        // `startRunning`.
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            let maxFrameRate = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? CameraCaptureFormat.frameRate
            // A ceiling only: the camera may still slow down in the dark to keep the picture exposed.
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(min(CameraCaptureFormat.frameRate, maxFrameRate)))
            device.unlockForConfiguration()
        } catch {
            MatrixRTCLog.warning("Cannot choose the camera format: \(error)")
        }
        // Sensor-native frames, with the rotation travelling as metadata: a rotation then changes
        // neither the frame size nor the track. Upright frames would turn 960x720 into 720x960 on
        // every rotation, and each receiver would freeze until the encoder's next key frame.
        if let connection = output.connection(with: .video) {
            if connection.isVideoRotationAngleSupported(0) {
                connection.videoRotationAngle = 0
            }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
        }
        session.commitConfiguration()
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        MatrixRTCLog.info("Camera format \(dimensions.width)x\(dimensions.height)\(format.isVideoBinned ? " binned" : "") "
            + "\(String(format: "%.1f", format.videoFieldOfView))°, sending \(choice.output.width)x\(choice.output.height)")
        
        let previous = state.withLock { state -> AVCaptureSession? in
            defer {
                // A flip during recovery starts a new attempt. Only its own frames can confirm it.
                state.recovery = state.session == nil ? MediaRestart(continuing: publication)
                    : MediaRestart(state: state.recovery.state == .ready ? .ready : .recovering)
                state.session = session
                state.output = output
                // A configured capture session has yet to open its device.
                state.isInterrupted = true
                state.camera = CameraRotation(isFrontFacing: device.position == .front, coordinatorAngle: nil)
            }
            return state.session
        }
        observeRotation(of: device, output: output)
        // startRunning blocks; never on the main thread.
        if let previous {
            queue.async { previous.stopRunning() }
            notifyInterruption()
        }
        reconcileCapture(for: session)
    }
}
