//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import MatrixRtc
import UIKit

/// Clockwise correction for sensor-native frames. Cameras on one device can have different mountings.
nonisolated struct CameraRotation {
    let isFrontFacing: Bool
    var coordinatorAngle: CGFloat?
    
    func tag(for orientation: UIInterfaceOrientation) -> FfiVideoRotation {
        if let angle = coordinatorAngle, angle.isFinite {
            switch angle.rounded().truncatingRemainder(dividingBy: 360) {
            case 0: return .deg0
            case 90, -270: return .deg90
            case 180, -180: return .deg180
            case 270, -90: return .deg270
            default: break
            }
        }
        
        // Interface landscapeLeft is the device turned to landscapeRight.
        return switch orientation {
        case .portrait: .deg90
        case .portraitUpsideDown: .deg270
        case .landscapeLeft: isFrontFacing ? .deg0 : .deg180
        case .landscapeRight: isFrontFacing ? .deg180 : .deg0
        default: .deg90
        }
    }
}
