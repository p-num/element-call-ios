//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import ElementCallKit
import SwiftUI

/// What the system Picture in Picture window shows when the member on screen has no video: a card on
/// the call's canvas with their avatar, ringed while they speak, their name, and one line of status
/// when the call is on hold or their media is interrupted.
///
/// It lives here rather than in the view module because the window is hosted by the controller,
/// which is the thing AVKit talks to, and because it must keep drawing after the call screen itself
/// has gone away.
struct ElementCallPictureInPicturePlaceholder: View {
    let profile: ElementCallMemberProfile?
    let fallbackName: String
    let style: ElementCallStyle
    /// Read in `body`, so the card follows speaking, mute and hold without the controller rebuilding
    /// it. Weak, as the controller's own reference is: the window must not keep an ended call alive.
    weak var call: MatrixRTCMediaSession?
    var memberID: String?
    
    private var name: String {
        profile?.displayName ?? profile?.userID ?? fallbackName
    }
    
    private var tile: MatrixRTCTile? {
        guard let call, let memberID else { return nil }
        return call.tiles.detail[MatrixRTCTileID(memberID: memberID)]
    }
    
    /// Ours first: being on hold is what the user needs to know before anything about the other side.
    private var status: String? {
        if call?.isSystemInterrupted == true {
            return LetroL10n.onHold
        }
        switch tile?.peerInterruption {
        case .interrupted: return LetroL10n.onHold
        case .resuming: return LetroL10n.captureResuming
        case .unavailable: return LetroL10n.mediaInterrupted
        case nil: return nil
        }
    }
    
    var body: some View {
        let tile = tile
        let status = status
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let avatarSide = side * 0.42
            VStack(spacing: 0) {
                ZStack {
                    speakingRing(diameter: avatarSide + max(6, side * 0.05))
                        .opacity(tile?.isSpeaking == true && status == nil ? 1 : 0)
                        .animation(.easeInOut(duration: 0.3), value: tile?.isSpeaking)
                    ScaledToFit(side: avatarSide) {
                        style.avatars.avatar(userID: profile?.userID ?? fallbackName,
                                             displayName: profile?.displayName,
                                             avatarURL: profile?.avatarURL,
                                             size: .full)
                    }
                }
                .padding(.bottom, side * 0.06)
                
                HStack(spacing: 4) {
                    if tile?.isMicrophoneMuted == true {
                        Image(systemName: "mic.slash.fill")
                            .font(.caption2)
                            .foregroundStyle(style.theme.iconSecondary)
                            .accessibilityLabel(L10n.a11yMicrophoneMuted)
                    }
                    Text(name)
                        .font(style.theme.bodySMSemibold)
                        .foregroundStyle(style.theme.textPrimary)
                        .lineLimit(1)
                        // The window is as small as the user drags it, and a truncated name is
                        // worse than a small one when it is the only thing identifying the call.
                        .minimumScaleFactor(0.5)
                }
                
                if let status {
                    let isUnavailable = status == LetroL10n.mediaInterrupted
                    let accent: Color = isUnavailable
                        ? Color(red: 0.94, green: 0.27, blue: 0.27)
                        : Color(red: 0.96, green: 0.62, blue: 0.04)
                    let iconName = isUnavailable
                        ? "exclamationmark.triangle.fill"
                        : status == LetroL10n.captureResuming ? "arrow.clockwise.circle.fill" : "pause.circle.fill"
                    HStack(spacing: 4) {
                        Image(systemName: iconName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accent)
                            .accessibilityHidden(true)
                        Text(status)
                            .font(style.theme.bodySMSemibold)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.92), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(accent, lineWidth: 1)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(side * 0.08)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .background { canvas }
        .environment(\.colorScheme, .dark)
    }
    
    /// The call screen's canvas with a soft light behind the avatar, so the card reads as the call
    /// rather than a flat box with a circle in it.
    private var canvas: some View {
        style.theme.bgCanvasDefault
            .overlay {
                if let gradient = style.theme.callBackgroundGradient {
                    LinearGradient(gradient: gradient, startPoint: .top, endPoint: .bottom)
                }
            }
            .overlay {
                EllipticalGradient(colors: [style.theme.bgSubtleSecondary, .clear],
                                   center: UnitPoint(x: 0.5, y: 0.42),
                                   startRadiusFraction: 0,
                                   endRadiusFraction: 0.75)
            }
            .accessibilityHidden(true)
    }
    
    private func speakingRing(diameter: CGFloat) -> some View {
        let size = CGSize(width: diameter, height: diameter)
        return ZStack {
            ForEach(Array(style.theme.activeSpeakerBorder(in: size).enumerated()), id: \.offset) { _, layer in
                Circle()
                    .strokeBorder(layer, lineWidth: 2)
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}

/// Shrinks whatever the host produced to fit a square of `side`, never enlarging it.
///
/// The host sizes `.full` for a full-bleed tile on the call screen, which is several times the
/// height of a Picture in Picture window, and it is entitled to: the same case draws the stage.
/// An outer `.frame` will not shrink a view that set its own, so the natural size is measured and
/// the result scaled — which works whatever the host's avatar turns out to be.
private struct ScaledToFit<Content: View>: View {
    let side: CGFloat
    @ViewBuilder let content: Content
    
    @State private var naturalSide: CGFloat = 0
    
    var body: some View {
        content
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { max($0.size.width, $0.size.height) } action: { naturalSide = $0 }
            .scaleEffect(naturalSide > 0 ? min(1, side / naturalSide) : 1)
            .frame(width: side, height: side)
    }
}

/// Compact floating status pill drawn over live video inside system Picture in Picture
/// whenever local or remote capture is on hold, resuming, or unavailable.
struct ElementCallPictureInPictureVideoStatusOverlay: View {
    private struct HoldStatus {
        let text: String
        let icon: String
        let accent: Color
    }
    
    weak var call: MatrixRTCMediaSession?
    var memberID: String?
    
    private var status: HoldStatus? {
        guard let call else { return nil }
        let amber = Color(red: 0.96, green: 0.62, blue: 0.04)
        let red = Color(red: 0.94, green: 0.27, blue: 0.27)
        if call.isSystemInterrupted {
            return HoldStatus(text: LetroL10n.onHold, icon: "pause.circle.fill", accent: amber)
        }
        let tile = memberID.flatMap { call.tiles.detail[MatrixRTCTileID(memberID: $0)] }
        let peerStatus = tile?.peerInterruption ?? call.tiles.detail.values.first { !$0.isLocal && $0.peerInterruption != nil }?.peerInterruption
        switch peerStatus {
        case .interrupted:
            return HoldStatus(text: LetroL10n.onHold, icon: "pause.circle.fill", accent: amber)
        case .resuming:
            return HoldStatus(text: LetroL10n.captureResuming, icon: "arrow.clockwise.circle.fill", accent: amber)
        case .unavailable:
            return HoldStatus(text: LetroL10n.mediaInterrupted, icon: "exclamationmark.triangle.fill", accent: red)
        case nil:
            return nil
        }
    }
    
    var body: some View {
        if let status {
            VStack(spacing: 0) {
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: status.icon)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(status.accent)
                        .accessibilityHidden(true)
                    Text(status.text)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.92), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(status.accent, lineWidth: 1.25)
                }
                .shadow(color: .black.opacity(0.4), radius: 6, y: 2)
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
        }
    }
}
