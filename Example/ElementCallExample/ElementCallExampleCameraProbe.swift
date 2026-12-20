//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import AVFoundation
import ElementCall
import SwiftUI

/// This phone's real camera through the same `MatrixRTCLocalCamera` a call uses, with what decided
/// which way up its frames are sent, so a device whose picture goes out sideways can be checked
/// without a homeserver or anyone to call.
///
/// The picture is the self view, mirrored for the front camera as in a call. The other end sees it
/// unmirrored but the same way up, and the way up is what this is for. `-cameraProbe` opens it.
struct ElementCallExampleCameraProbe: View {
    static let launchArgument = "-cameraProbe"
    
    let onClose: () -> Void
    @State private var probe = CameraProbe()
    
    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            VideoTileView(slot: probe.picture, presentation: VideoPresentation(fit: 1))
                .ignoresSafeArea()
            Button("Close", systemImage: "xmark", action: onClose)
                .labelStyle(.iconOnly)
                .font(.title2)
                .foregroundStyle(.white)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 8) {
                Text(probe.readout)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("example.cameraProbe.readout")
                Button("Flip camera") { probe.flip() }
                    .disabled(!MatrixRTCLocalCamera.canSwitch)
            }
            .padding()
            .foregroundStyle(.white)
            .background(.black.opacity(0.6), in: .rect(cornerRadius: 12))
            .padding()
        }
        .onAppear { probe.start() }
        .onDisappear { probe.stop() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            probe.orientationChanged()
        }
    }
}

@MainActor
@Observable
private final class CameraProbe {
    let picture = VideoFrameSlot()
    private(set) var readout = "Waiting for the camera…"
    
    /// A second consumer of the same frames, for their tag: taking from the picture's slot would
    /// steal frames from the renderer.
    @ObservationIgnored private let tags = VideoFrameSlot()
    @ObservationIgnored private let camera = MatrixRTCLocalCamera()
    /// Our own, on the camera the capturer picks for the same facing, to show its angle beside our
    /// tag: the capturer's is internal.
    @ObservationIgnored private var coordinator: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var problem: String?
    
    func start() {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        camera.video.attach(picture)
        camera.video.attach(tags)
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                problem = "Camera access refused: allow it in Settings."
                refresh()
                return
            }
            orientationChanged()
            do {
                try camera.start()
            } catch {
                problem = "The camera did not open: \(error)"
            }
            makeCoordinator()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }
    
    func stop() {
        timer?.invalidate()
        camera.stop()
        camera.video.detach(picture)
        camera.video.detach(tags)
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }
    
    func flip() {
        do {
            try camera.switchCamera()
        } catch {
            problem = "The camera did not flip: \(error)"
        }
        makeCoordinator()
    }
    
    func orientationChanged() {
        camera.setInterfaceOrientation(Self.interfaceOrientation)
        refresh()
    }
    
    private func makeCoordinator() {
        let position: AVCaptureDevice.Position = camera.isFrontFacing ? .front : .back
        let device = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: position).devices.first
        coordinator = device.map { AVCaptureDevice.RotationCoordinator(device: $0, previewLayer: nil) }
    }
    
    private var lastTag: MatrixRTCVideoRotation?
    private var frameSize: String?
    
    private func refresh() {
        if let frame = tags.take() {
            lastTag = frame.rotation
            frameSize = "\(frame.width)x\(frame.height)"
        }
        let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
        let state = [
            problem,
            "Model \(Self.modelIdentifier), iOS \(UIDevice.current.systemVersion)",
            "Screen \(scene.map { Self.describe($0.screen) } ?? "?")",
            "Screen fixed origin \(scene.map { Self.fixedOrigin(of: $0.screen) } ?? "?")",
            "Screens \(UIScreen.screens.count), scene on main \(scene.map { $0.screen === UIScreen.main } ?? false)",
            "Camera \(camera.isCapturing ? (camera.isFrontFacing ? "front" : "back") : "off")",
            "Interface \(Self.name(of: Self.interfaceOrientation)) (\(Self.interfaceOrientation.rawValue)), "
                + "effective \(scene.map { "\($0.effectiveGeometry.interfaceOrientation.rawValue)" } ?? "?")",
            "Device \(Self.name(of: UIDevice.current.orientation)) (\(UIDevice.current.orientation.rawValue))",
            "Coordinator \(coordinator.map { "\(Int($0.videoRotationAngleForHorizonLevelCapture))°" } ?? "none")"
        ]
        let frame = "Frame \(frameSize ?? "none"), tagged \(lastTag.map { "\($0.rawValue)°" } ?? "none")"
        readout = (state.compactMap(\.self) + [frame]).joined(separator: "\n")
        logIfChanged(state.compactMap(\.self) + ["Tag \(lastTag.map { "\($0.rawValue)°" } ?? "none")"])
    }
    
    /// One line in the console each time anything but the frame size changes, so a log read after
    /// the run shows every state the probe went through, not only the one on screen at the end.
    @ObservationIgnored private var lastLogged: [String] = []
    
    private func logIfChanged(_ state: [String]) {
        guard state != lastLogged else { return }
        lastLogged = state
        // Standard error is unbuffered, so the line reaches `devicectl --console` straight away.
        FileHandle.standardError.write(Data("[camera_probe] \(state.joined(separator: " | "))\n".utf8))
    }
    
    /// Points, then the panel's own pixels, which are in its native orientation whatever the
    /// interface does: a panel wider than tall natively is mounted a quarter turn from an iPhone's.
    private static func describe(_ screen: UIScreen) -> String {
        "\(Int(screen.bounds.width))x\(Int(screen.bounds.height)) pt, "
            + "native \(Int(screen.nativeBounds.width))x\(Int(screen.nativeBounds.height)) px @\(screen.nativeScale)x, "
            + "\(screen.maximumFramesPerSecond) Hz"
    }
    
    /// Where the panel's native top left corner is in the interface's coordinates: (0, 0) when the
    /// interface stands the way the panel does, another corner when the interface is turned from it.
    private static func fixedOrigin(of screen: UIScreen) -> String {
        let origin = screen.coordinateSpace.convert(CGPoint.zero, from: screen.fixedCoordinateSpace)
        return "(\(Int(origin.x)), \(Int(origin.y)))"
    }
    
    private static var interfaceOrientation: UIInterfaceOrientation {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.interfaceOrientation ?? .unknown
    }
    
    private static var modelIdentifier: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
    
    private static func name(of orientation: UIInterfaceOrientation) -> String {
        switch orientation {
        case .portrait: "portrait"
        case .portraitUpsideDown: "portrait upside down"
        case .landscapeLeft: "landscape left"
        case .landscapeRight: "landscape right"
        default: "unknown"
        }
    }
    
    private static func name(of orientation: UIDeviceOrientation) -> String {
        switch orientation {
        case .portrait: "portrait"
        case .portraitUpsideDown: "portrait upside down"
        case .landscapeLeft: "landscape left"
        case .landscapeRight: "landscape right"
        case .faceUp: "face up"
        case .faceDown: "face down"
        default: "unknown"
        }
    }
}
