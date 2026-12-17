//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Combine
import ElementCallHost
import SwiftUI

/// The ongoing call, shrunk to a bar at the top of the app. Tapping it restores the full screen.
///
/// The host places this itself, because only the host knows where the top of its own chrome is. It
/// is offered whenever the system window is not available, which arrives as
/// ``ElementCallControllerAction/pictureInPictureUnavailable``.
///
/// That is no longer about whether anyone has video — an audio call minimizes to the window too,
/// showing the avatar placeholder. What is left is the cases that were never about video: a host
/// that turned the window off, a device that cannot show one, and a screen share, which gives up
/// Picture in Picture for its duration.
public struct ElementCallMinimizedBar: View {
    private let controller: ElementCallController
    private let onTap: () -> Void
    
    @Environment(\.elementCallStyle) private var style
    @State private var roomName: String
    
    public init(controller: ElementCallController, onTap: @escaping () -> Void) {
        self.controller = controller
        self.onTap = onTap
        roomName = controller.room?.displayName ?? L10n.call
    }
    
    public var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                style.icons.icon(.videoCall, size: .small, relativeTo: .bodySMSemibold)
                Text(roomName)
                    .lineLimit(1)
                // In the timer's place while anything is interrupted: the bar's one text line has
                // room for one of them, and an outage is the more useful (034 R37). Tapping still
                // restores the call rather than opening the list, which lives on the call screen.
                if let hold = holdStatus {
                    Image(systemName: hold.icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(hold.accent)
                        .accessibilityHidden(true)
                    Text(hold.text)
                        .lineLimit(1)
                } else if isInterrupted {
                    style.icons.icon(.info, size: .small, relativeTo: .bodySMSemibold)
                        .accessibilityHidden(true)
                    Text(L10n.interruptions)
                        .lineLimit(1)
                } else if let connectedAt = controller.connectedAt {
                    Text(connectedAt, style: .timer)
                        .monospacedDigit()
                }
                Spacer()
                style.icons.icon(controller.call?.isMicrophoneMuted == true ? .micOff : .micOn,
                                 size: .small,
                                 relativeTo: .bodySMSemibold)
                Text(L10n.actionReturnIos)
            }
            .font(style.theme.bodySMSemibold)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(holdStatus != nil ? Color(red: 0.14, green: 0.16, blue: 0.21) : style.theme.bgAccentRest, in: Capsule())
            .overlay {
                if let hold = holdStatus {
                    Capsule().strokeBorder(hold.accent, lineWidth: 1.5)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }
        .buttonStyle(.plain)
        // The bar's own label replaces what is drawn in it, so the indicator is said here or not
        // at all.
        .accessibilityLabel(holdStatus.map { L10n.a11yReturnToCallInterruptedIos($0.text) } ?? (isInterrupted ? L10n.a11yReturnToCallInterruptedIos(L10n.interruptions) : L10n.a11yReturnToCallIos))
        .accessibilityIdentifier(ElementCallAccessibilityIdentifiers.minimizedBar)
        .environment(\.elementCallStyle, controller.style)
        .onReceive(namePublisher) { roomName = $0 }
    }
    
    private struct HoldStatus {
        let text: String
        let icon: String
        let accent: Color
    }
    
    private var holdStatus: HoldStatus? {
        guard let call = controller.call else { return nil }
        let amber = Color(red: 0.96, green: 0.62, blue: 0.04)
        let red = Color(red: 0.94, green: 0.27, blue: 0.27)
        if call.isSystemInterrupted {
            return HoldStatus(text: LetroL10n.onHold, icon: "pause.circle.fill", accent: amber)
        }
        if let peer = call.tiles.detail.values.first(where: { !$0.isLocal && $0.peerInterruption != nil })?.peerInterruption {
            return switch peer {
            case .interrupted: HoldStatus(text: LetroL10n.onHold, icon: "pause.circle.fill", accent: amber)
            case .resuming: HoldStatus(text: LetroL10n.captureResuming, icon: "arrow.clockwise.circle.fill", accent: amber)
            case .unavailable: HoldStatus(text: LetroL10n.mediaInterrupted, icon: "exclamationmark.triangle.fill", accent: red)
            }
        }
        return nil
    }
    
    private var isInterrupted: Bool {
        !controller.interruptions.isEmpty
    }
    
    /// A room opened moments ago may not have its name yet, so the bar follows it rather than
    /// capturing whatever was known when the call started.
    private var namePublisher: AnyPublisher<String, Never> {
        controller.room?.displayNamePublisher ?? Empty().eraseToAnyPublisher()
    }
}
