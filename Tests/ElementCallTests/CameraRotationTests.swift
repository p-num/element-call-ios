//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import ElementCallKit
import Testing
import UIKit

nonisolated struct CameraRotationTests {
    @Test
    func flipRetagsTheFirstFrameWithoutAnInterfaceTurn() {
        var camera = CameraRotation(isFrontFacing: true, coordinatorAngle: 0)
        #expect(camera.tag(for: .portrait) == .deg0)
        camera = CameraRotation(isFrontFacing: false, coordinatorAngle: 90)
        #expect(camera.tag(for: .portrait) == .deg90)
        camera = CameraRotation(isFrontFacing: true, coordinatorAngle: 0)
        #expect(camera.tag(for: .portrait) == .deg0)
    }
    
    @Test
    func cameraTurnsWhileTheInterfaceIsLocked() {
        var camera = CameraRotation(isFrontFacing: true, coordinatorAngle: 270)
        #expect(camera.tag(for: .portrait) == .deg270)
        camera.coordinatorAngle = 0
        #expect(camera.tag(for: .portrait) == .deg0)
        camera.coordinatorAngle = 180
        #expect(camera.tag(for: .portrait) == .deg180)
    }
    
    // Device readings from element-hq/element-call-ios#117.
    @Test(arguments: [
        (270.0, UIInterfaceOrientation.portrait, true, MatrixRTCVideoRotation.deg270),
        (0.0, .landscapeRight, true, .deg0),
        (0.0, .portrait, false, .deg0),
        (270.0, .landscapeLeft, true, .deg270)
    ])
    func cameraMountingWinsOverTheInterface(angle: Double, orientation: UIInterfaceOrientation, front: Bool, expected: MatrixRTCVideoRotation) {
        let camera = CameraRotation(isFrontFacing: front, coordinatorAngle: angle)
        #expect(MatrixRTCVideoRotation(camera.tag(for: orientation)) == expected)
    }
    
    @Test
    func normalisesQuarterTurns() {
        var camera = CameraRotation(isFrontFacing: false, coordinatorAngle: 360)
        #expect(camera.tag(for: .portrait) == .deg0)
        camera.coordinatorAngle = -90
        #expect(camera.tag(for: .portrait) == .deg270)
        camera.coordinatorAngle = 89.9999
        #expect(camera.tag(for: .landscapeRight) == .deg90)
    }
    
    @Test
    func fallsBackToTheCurrentLensWhenTheAngleIsMissingOrInvalid() {
        let angles: [CGFloat?] = [nil, .nan, .infinity, -.infinity, 45]
        for angle in angles {
            let front = CameraRotation(isFrontFacing: true, coordinatorAngle: angle)
            let back = CameraRotation(isFrontFacing: false, coordinatorAngle: angle)
            #expect(front.tag(for: .portrait) == .deg90)
            #expect(back.tag(for: .portraitUpsideDown) == .deg270)
            #expect(front.tag(for: .landscapeLeft) == .deg0)
            #expect(back.tag(for: .landscapeLeft) == .deg180)
            #expect(front.tag(for: .landscapeRight) == .deg180)
            #expect(back.tag(for: .landscapeRight) == .deg0)
        }
    }
}
