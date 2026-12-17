//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import CoreGraphics

/// Fractions of the travel available to the floating box, independent of its occupant.
struct ElementCallFloatingPosition: Equatable {
    let x: CGFloat
    let y: CGFloat
    
    init(x: CGFloat, y: CGFloat) {
        self.x = x.isFinite ? min(1, max(0, x)) : 1
        self.y = y.isFinite ? min(1, max(0, y)) : 1
    }
    
    init(_ corner: ElementCallOwnTileCorner) {
        self.init(x: corner.isLeft ? 0 : 1, y: corner.isTop ? 0 : 1)
    }
    
    var corner: ElementCallOwnTileCorner? {
        ElementCallOwnTileCorner.allCases.first { self == Self($0) }
    }
}
