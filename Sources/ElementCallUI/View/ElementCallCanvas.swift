//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import ElementCallHost
import SwiftUI

struct ElementCallCanvas: View {
    @Environment(\.elementCallStyle) private var style
    @Environment(\.colorSchemeContrast) private var contrast
    
    var body: some View {
        style.theme.bgCanvasDefault.overlay {
            if contrast == .standard, let gradient = style.theme.callBackgroundGradient {
                LinearGradient(gradient: gradient, startPoint: .top, endPoint: .bottom)
            }
        }
        .accessibilityHidden(true)
    }
}
