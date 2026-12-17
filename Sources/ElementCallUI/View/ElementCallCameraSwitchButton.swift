//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import ElementCallHost
import SwiftUI

/// On the local tile, or in the safe top bar while the local picture fills the stage.
struct ElementCallCameraSwitchButton: View {
    @Environment(\.elementCallStyle) private var style
    let isFrontCamera: Bool
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            style.icons.icon(.switchCamera, size: .small, relativeTo: .bodySM)
                .foregroundStyle(style.theme.iconPrimary)
                .padding(6)
                // Interactive, and it has to be: see `ElementCallGlass`.
                .elementCallGlass(in: Circle(), fallback: style.theme.bgSubtleSecondary, isInteractive: true)
        }
        .accessibilityLabel(L10n.a11ySwitchCamera)
        // Which camera is in use, so a VoiceOver user hears what the button changed, and a UI test
        // can tell a tap that reached it from one that did not (019 R22).
        .accessibilityValue(isFrontCamera ? L10n.a11yFrontCamera : L10n.a11yBackCamera)
    }
}
