//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import CompoundDesignTokens
import SwiftUI

// MARK: - Theme

/// Colours and fonts, supplied by the host.
///
/// Every member is a computed property read at draw time, never a value captured once. That matters
/// for a host whose design system can be re-branded at runtime: a snapshot taken at construction
/// would leave the call screen on stock colours while the rest of the app changed.
public nonisolated protocol ElementCallThemeProtocol: Sendable {
    // Backgrounds
    @MainActor var bgCanvasDefault: Color { get }
    /// An optional vertical wash over the canvas, behind media and controls.
    @MainActor var callBackgroundGradient: Gradient? { get }
    @MainActor var bgCanvasDefaultLevel: Color { get }
    @MainActor var bgSubtleSecondary: Color { get }
    @MainActor var bgAccentRest: Color { get }
    @MainActor var bgActionPrimaryRest: Color { get }
    @MainActor var bgCriticalPrimary: Color { get }
    
    // Icons
    @MainActor var iconPrimary: Color { get }
    @MainActor var iconSecondary: Color { get }
    @MainActor var iconQuaternary: Color { get }
    @MainActor var iconAccentPrimary: Color { get }
    @MainActor var iconCriticalPrimary: Color { get }
    /// For an icon drawn on top of a filled button, where the usual icon colour would disappear.
    @MainActor var iconOnSolidPrimary: Color { get }
    
    // Text
    @MainActor var textPrimary: Color { get }
    @MainActor var textSecondary: Color { get }
    @MainActor var textCriticalPrimary: Color { get }
    /// A setting that can't be changed now, such as the reaction sound while reactions are hidden.
    @MainActor var textDisabled: Color { get }
    
    // Borders
    @MainActor var borderSuccessSubtle: Color { get }
    @MainActor var borderInteractiveSecondary: Color { get }
    
    // Fonts
    @MainActor var bodySM: Font { get }
    @MainActor var bodySMSemibold: Font { get }
    @MainActor var bodyLGSemibold: Font { get }
    @MainActor var bodyLG: Font { get }
    @MainActor var headingMDBold: Font { get }
    
    /// The ring round a grid tile whose member is speaking, as layers drawn bottom first. Asked for
    /// with the tile's own size because the design's diagonal is a CSS angle, and where that puts
    /// the colours depends on the tile's proportions: computed once for the screen, a narrow tile
    /// would show only the middle of the sweep. Return a single colour for a plain ring.
    @MainActor func activeSpeakerBorder(in size: CGSize) -> [AnyShapeStyle]
    
    /// The ring round a tile whose member has a hand up, the same way.
    @MainActor func raisedHandBorder(in size: CGSize) -> [AnyShapeStyle]
    
    /// The waves round a one-to-one call's avatar while the other person speaks, innermost first:
    /// where a card has its speaking ring on its edge, a picture filling the screen has none.
    @MainActor var soundWaveFills: [Color] { get }
    /// The edge of each wave.
    @MainActor var soundWaveEdge: Color { get }
    /// The glow at the end of the stage, under the controls, across its width; the stage fades it
    /// into ``bgCanvasDefault`` upwards.
    @MainActor var stageGlow: AnyShapeStyle { get }
    /// Whether the stage draws ``stageGlow`` and its fade overlay over the canvas. Return `false`
    /// to omit both so a custom canvas continues uninterrupted under the controls.
    @MainActor var showsStageGlow: Bool { get }
}

@MainActor
public extension ElementCallThemeProtocol {
    var callBackgroundGradient: Gradient? {
        nil
    }
    
    /// The design's gradients, so a host theme written before these existed keeps compiling and
    /// gets the designed rings rather than none.
    func activeSpeakerBorder(in size: CGSize) -> [AnyShapeStyle] {
        ElementCallBorderGradient.activeSpeaker.layers(in: size)
    }
    
    func raisedHandBorder(in size: CGSize) -> [AnyShapeStyle] {
        ElementCallBorderGradient.raisedHand.layers(in: size)
    }
    
    /// The design's teal to blue, Android's same values, so a host theme written before this existed
    /// keeps compiling and draws the glow as designed.
    var stageGlow: AnyShapeStyle {
        AnyShapeStyle(LinearGradient(colors: [Color(red: 0x0D / 255, green: 0xBD / 255, blue: 0xA8 / 255).opacity(0.6),
                                              Color(red: 0x0D / 255, green: 0x5C / 255, blue: 0xBD / 255).opacity(0.6)],
                                     startPoint: .leading,
                                     endPoint: .trailing))
    }
    
    var showsStageGlow: Bool {
        true
    }
    
    /// Compound's sizes as system text styles, as the token theme draws every font, so a host theme
    /// written before these existed keeps compiling and the failure screen still scales.
    var bodyLG: Font {
        .system(.body)
    }
    
    var headingMDBold: Font {
        .system(.title2, weight: .bold)
    }
    
    /// Compound's own, which follows the colour scheme, so a host theme written before this existed
    /// keeps compiling and draws the name tag's spinner as designed.
    var iconSecondary: Color {
        CompoundCoreColorTokens.gray900
    }
    
    /// Compound's own, as ``iconSecondary`` is, so a host theme written before this existed keeps
    /// compiling and greys a disabled setting as designed.
    var textDisabled: Color {
        CompoundCoreColorTokens.gray800
    }
    
    /// Element Call web's: the dark theme's translucent greys, since the call screen is always dark.
    var soundWaveFills: [Color] {
        [CompoundCoreColorTokens.alphaGray400, CompoundCoreColorTokens.alphaGray300, CompoundCoreColorTokens.alphaGray200]
    }
    
    var soundWaveEdge: Color {
        CompoundCoreColorTokens.alphaGray300
    }
}

/// The design's tile rings: a vertical gradient over a diagonal one between the same two colours,
/// as the Figma's CSS layers them, the diagonal at 0.7 and the vertical at 0.9. Literal colours
/// because Compound has no token for any of them; Android's `ActiveSpeakerBrush` uses the same
/// speaking pair.
public nonisolated struct ElementCallBorderGradient: Sendable {
    /// Blue to teal.
    public static let activeSpeaker = ElementCallBorderGradient(top: Color(red: 13 / 255, green: 92 / 255, blue: 189 / 255),
                                                                bottom: Color(red: 13 / 255, green: 189 / 255, blue: 168 / 255))
    /// Orange to yellow.
    public static let raisedHand = ElementCallBorderGradient(top: Color(red: 220 / 255, green: 103 / 255, blue: 0),
                                                             bottom: Color(red: 241 / 255, green: 189 / 255, blue: 0))
    
    private static let diagonalCSSDegrees = 119.36
    
    public let top: Color
    public let bottom: Color
    
    public init(top: Color, bottom: Color) {
        self.top = top
        self.bottom = bottom
    }
    
    public func layers(in size: CGSize) -> [AnyShapeStyle] {
        let diagonal = Self.diagonalEnds(in: size)
        return [
            AnyShapeStyle(LinearGradient(colors: [top.opacity(0.7), bottom.opacity(0.7)],
                                         startPoint: diagonal.start,
                                         endPoint: diagonal.end)),
            AnyShapeStyle(LinearGradient(colors: [top.opacity(0.9), bottom.opacity(0.9)],
                                         startPoint: .top,
                                         endPoint: .bottom))
        ]
    }
    
    /// Where CSS puts a gradient line: through the centre, at the angle measured clockwise from up,
    /// and |w·sin θ| + |h·cos θ| long, which is exactly long enough for the end colours to land in
    /// the corners. In unit points, since that is what a gradient filling a shape is laid out in.
    static func diagonalEnds(in size: CGSize) -> (start: UnitPoint, end: UnitPoint) {
        guard size.width > 0, size.height > 0 else { return (.topLeading, .bottomTrailing) }
        let angle = diagonalCSSDegrees * .pi / 180
        let dx = sin(angle)
        let dy = -cos(angle)
        let half = (abs(size.width * dx) + abs(size.height * dy)) / 2
        let offsetX = dx * half / size.width
        let offsetY = dy * half / size.height
        return (UnitPoint(x: 0.5 - offsetX, y: 0.5 - offsetY), UnitPoint(x: 0.5 + offsetX, y: 0.5 + offsetY))
    }
}

// MARK: - Icons

public nonisolated enum ElementCallIcon: Sendable, CaseIterable {
    case endCall
    case micOn
    case micOff
    case videoCall
    case videoCallOff
    /// Beside "Calling…" in a voice call, where a video call shows ``videoCall``.
    case voiceCall
    case switchCamera
    case shareScreen
    case volumeOn
    case volumeOff
    case headphones
    case bluetooth
    case raisedHand
    /// The control bar's way into the reaction picker, and its row in the More sheet (009 R16).
    case reaction
    case userProfile
    case overflow
    /// The overflow menu's way into the Preferences sheet (037 R12).
    case preferences
    /// The top bar's settings menu (043 R1).
    case settings
    /// Developer options, in the settings menu (043 R3).
    case developerOptions
    case collapse
    /// The service interruptions indicator, and the arrow saying it opens something.
    case info
    case chevronRight
    /// A sheet's way out (037 R12a).
    case close
    /// The chosen row of a settings choice, such as the format or the codec (043 R11, R15).
    case check
    /// The failure screen.
    case error
    /// A tile whose media is not arriving; turned by the view.
    case spinner
    /// A tile whose member's keys have not come for long enough to say so (034 Q8).
    case keyOff
}

public nonisolated enum ElementCallIconSize: Sendable {
    case xSmall, small, medium
}

/// The text style an icon scales alongside, so it grows with Dynamic Type the way its label does.
public nonisolated enum ElementCallTextStyle: Sendable {
    case bodySM, bodySMSemibold, bodyLGSemibold
}

/// Icons, supplied by the host so they match the rest of its app and scale with Dynamic Type.
public nonisolated protocol ElementCallIconRenderingProtocol: Sendable {
    @MainActor
    func icon(_ icon: ElementCallIcon, size: ElementCallIconSize, relativeTo textStyle: ElementCallTextStyle?) -> AnyView
}

@MainActor
public extension ElementCallIconRenderingProtocol {
    func icon(_ icon: ElementCallIcon, size: ElementCallIconSize = .medium) -> AnyView {
        self.icon(icon, size: size, relativeTo: nil)
    }
}

// MARK: - Avatars

public nonisolated enum ElementCallAvatarSize: Sendable {
    /// Not requested by the built-in stage.
    case thumbnail
    /// Every tile, and the Picture in Picture placeholder. The stage scales it to 140 pt on a large
    /// tile and 52 pt in the grid, so it grows from one to the other as one picture. Render it at
    /// 140 pt, or a photo is drawn larger than it was loaded.
    case full
}

/// Avatars, supplied by the host. Keeping this on the host's side means the package never loads or
/// caches media, and avatars keep whatever placeholder colours and initials the host already uses.
public nonisolated protocol ElementCallAvatarRenderingProtocol: Sendable {
    @MainActor
    func avatar(userID: String, displayName: String?, avatarURL: URL?, size: ElementCallAvatarSize) -> AnyView
}

// MARK: - The bag

/// Everything presentational the host supplies, gathered so it can be handed to the view tree once.
public nonisolated struct ElementCallStyle: Sendable {
    public let theme: any ElementCallThemeProtocol
    public let icons: any ElementCallIconRenderingProtocol
    public let avatars: any ElementCallAvatarRenderingProtocol
    public let strings: ElementCallStrings
    
    public init(theme: any ElementCallThemeProtocol,
                icons: any ElementCallIconRenderingProtocol,
                avatars: any ElementCallAvatarRenderingProtocol,
                strings: ElementCallStrings = .init()) {
        self.theme = theme
        self.icons = icons
        self.avatars = avatars
        self.strings = strings
    }
    
    /// The real Compound design tokens, for previews, snapshots and any host with no design system
    /// of its own to plug in. Tokens only, never the Compound component library: see
    /// `ElementCallTokenStyle.swift` for why that distinction matters.
    public static let stock = ElementCallStyle(theme: ElementCallTokenTheme(),
                                               icons: ElementCallTokenIcons(),
                                               avatars: ElementCallTokenAvatars())
}
