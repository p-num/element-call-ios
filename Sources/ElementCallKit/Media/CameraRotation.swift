//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import CoreGraphics
import UIKit

/// The rotation a camera frame is tagged with: degrees clockwise that a sensor-native frame turns to
/// stand level with the horizon.
///
/// `AVCaptureDevice.RotationCoordinator` answers this for the camera as it is really mounted. A
/// table keyed on the interface orientation cannot: it assumes every phone mounts its cameras one
/// way, and the iPhone Duo mounts its outer front camera upside down and its inner panel a quarter
/// turn from the body.
///
/// On a Mac there is no coordinator, and the table decides: see `CameraCapturer`.
///
/// The coordinator follows gravity, not the interface: with rotation lock on and the phone turned,
/// the other end still sees the room level, while the self view, drawn in the locked interface,
/// shows it turned.
nonisolated enum CameraRotation {
    /// The coordinator's angle, or the table's while it has none: before the camera's first
    /// reading, or not a quarter turn, which it never answers but a frame could not be tagged with.
    static func degrees(coordinatorAngle: CGFloat?, interfaceOrientation: UIInterfaceOrientation, isFrontFacing: Bool) -> Int {
        if let coordinatorAngle {
            let angle = Int(coordinatorAngle.rounded())
            if angle % 90 == 0 {
                return (angle % 360 + 360) % 360
            }
        }
        return degrees(for: interfaceOrientation, isFrontFacing: isFrontFacing)
    }
    
    /// libwebrtc's `RTCCameraVideoCapturer` table, for a camera mounted the usual way. Interface
    /// landscapeLeft is the device turned to landscapeRight.
    static func degrees(for orientation: UIInterfaceOrientation, isFrontFacing: Bool) -> Int {
        switch orientation {
        case .portrait: 90
        case .portraitUpsideDown: 270
        case .landscapeLeft: isFrontFacing ? 0 : 180
        case .landscapeRight: isFrontFacing ? 180 : 0
        default: 90
        }
    }
}
