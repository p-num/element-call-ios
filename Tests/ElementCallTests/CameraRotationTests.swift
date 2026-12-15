//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import ElementCallKit
import Testing
import UIKit

/// The tag a camera frame carries: the rotation coordinator's angle, and libwebrtc's table only
/// while there is none.
nonisolated struct CameraRotationTests {
    /// Readings from an iPhone Duo (element-call-ios#93), where the table is wrong: the outer front
    /// camera is mounted upside down, and the inner panel a quarter turn from the body. In each the
    /// coordinator's angle was the upright tag.
    @Test(arguments: [
        // Folded, upright, front: the table says 90°.
        (270.0, UIInterfaceOrientation.portrait, true, 270),
        // Folded, landscape, front: the table says 180°.
        (0.0, .landscapeRight, true, 0),
        // Unfolded, inner panel upright, back: the table says 90°.
        (0.0, .portrait, false, 0),
        // Unfolded, inner panel landscape, front: the table says 180°.
        (270.0, .landscapeLeft, true, 270)
    ])
    func theCoordinatorsAngleIsTheTag(angle: Double, interface: UIInterfaceOrientation, isFrontFacing: Bool, expected: Int) {
        #expect(CameraRotation.degrees(coordinatorAngle: angle, interfaceOrientation: interface, isFrontFacing: isFrontFacing) == expected)
    }
    
    @Test
    func anAngleIsNormalisedToAQuarterTurn() {
        #expect(CameraRotation.degrees(coordinatorAngle: 360, interfaceOrientation: .portrait, isFrontFacing: true) == 0)
        #expect(CameraRotation.degrees(coordinatorAngle: -90, interfaceOrientation: .portrait, isFrontFacing: true) == 270)
        #expect(CameraRotation.degrees(coordinatorAngle: 89.9999, interfaceOrientation: .portrait, isFrontFacing: true) == 90)
    }
    
    /// Before the camera's first reading, and for an angle no frame can carry, the interface decides.
    @Test
    func withoutAnAngleTheTableDecides() {
        #expect(CameraRotation.degrees(coordinatorAngle: nil, interfaceOrientation: .landscapeLeft, isFrontFacing: false) == 180)
        #expect(CameraRotation.degrees(coordinatorAngle: 45, interfaceOrientation: .landscapeLeft, isFrontFacing: true) == 0)
    }
    
    @Test
    func theTableIsLibWebRTCs() {
        #expect(CameraRotation.degrees(for: .portrait, isFrontFacing: true) == 90)
        #expect(CameraRotation.degrees(for: .portraitUpsideDown, isFrontFacing: false) == 270)
        #expect(CameraRotation.degrees(for: .landscapeLeft, isFrontFacing: true) == 0)
        #expect(CameraRotation.degrees(for: .landscapeLeft, isFrontFacing: false) == 180)
        #expect(CameraRotation.degrees(for: .landscapeRight, isFrontFacing: true) == 180)
        #expect(CameraRotation.degrees(for: .landscapeRight, isFrontFacing: false) == 0)
    }
}
