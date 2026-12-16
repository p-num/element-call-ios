//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import ElementCallKit
import simd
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
    
    /// Track an off-centre mark near the top left of the scene through the renderer's transform.
    @Test(arguments: [
        (0.0, SIMD4<Float>(-0.25, 0.5, 0, 1)),
        (90.0, SIMD4<Float>(-0.5, -0.25, 0, 1)),
        (180.0, SIMD4<Float>(0.25, -0.5, 0, 1)),
        (270.0, SIMD4<Float>(0.5, 0.25, 0, 1))
    ])
    func frontPreviewMirrorsHorizontallyAfterTurningUpright(angle: Double, sensorMark: SIMD4<Float>) {
        let camera = CameraRotation(isFrontFacing: true, coordinatorAngle: angle)
        let sideways = angle == 90 || angle == 270
        func mark(mirrored: Bool) -> SIMD4<Float> {
            VideoPresentation.fill.transform(frameWidth: sideways ? 960 : 720,
                                             frameHeight: sideways ? 720 : 960,
                                             rotation: MatrixRTCVideoRotation(camera.tag(for: .portrait)),
                                             isMirrored: mirrored,
                                             drawableSize: CGSize(width: 720, height: 960)) * sensorMark
        }
        let remote = mark(mirrored: false)
        let preview = mark(mirrored: camera.isFrontFacing)
        #expect(abs(remote.x + 0.25) < 0.001)
        #expect(abs(remote.y - 0.5) < 0.001)
        #expect(preview.x == -remote.x)
        #expect(preview.y == remote.y)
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
