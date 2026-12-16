//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import MatrixRtc
import UIKit

nonisolated struct CameraRotation {
    let isFrontFacing: Bool
    var coordinatorAngle: CGFloat?
    
    func tag(for orientation: UIInterfaceOrientation) -> FfiVideoRotation {
        // Interface landscapeLeft is the device turned to landscapeRight.
        switch orientation {
        case .portrait: .deg90
        case .portraitUpsideDown: .deg270
        case .landscapeLeft: isFrontFacing ? .deg0 : .deg180
        case .landscapeRight: isFrontFacing ? .deg180 : .deg0
        default: .deg90
        }
    }
}
