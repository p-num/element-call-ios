//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import ElementCallHost
@testable import ElementCallUI
import SwiftUI
import Testing
import UIKit

/// Verifies that `showsStageGlow == false` lets a host's call canvas continue uninterrupted under
/// the controls without a seam, while the stock theme and custom `stageGlow` implementations keep
/// drawing through `ElementCallThemeProtocol`.
@Suite("Stage glow rendering")
@MainActor
struct StageGlowRenderingTests {
    private static let renderSize = CGSize(width: 375, height: 812)
    private static let renderScale: CGFloat = 2
    
    @Test("Disabling showsStageGlow lets a host canvas gradient continue seamlessly under controls")
    func showsStageGlowFalsePreservesContinuousCanvasWithoutSeam() throws {
        let theme: any ElementCallThemeProtocol = GlowOptOutTheme()
        #expect(!theme.showsStageGlow)
        let style = ElementCallStyle(theme: theme,
                                     icons: ElementCallTokenIcons(),
                                     avatars: ElementCallTokenAvatars())
        let ringing = try render(ringingVoiceCall(style: style), contrast: .normal)
        let canvas = try render(bareCanvas(style: style), contrast: .normal)
        
        let seamY = ringing.height - Int(ElementCallStage.glowHeight * Self.renderScale)
        let sampleX = 40
        
        for y in (seamY - 6)...(seamY + 6) {
            let step = ringing.pixel(x: sampleX, y: y).maxDifference(ringing.pixel(x: sampleX, y: y + 1))
            #expect(step <= 2)
            #expect(ringing.pixel(x: sampleX, y: y).maxDifference(canvas.pixel(x: sampleX, y: y)) <= 2)
        }
        
        let bottomY = ringing.height - 60
        let bottomLeft = ringing.pixel(x: 40, y: bottomY)
        let bottomRight = ringing.pixel(x: ringing.width - 40, y: bottomY)
        #expect(bottomLeft.maxDifference(canvas.pixel(x: 40, y: bottomY)) <= 2)
        #expect(bottomRight.maxDifference(canvas.pixel(x: ringing.width - 40, y: bottomY)) <= 2)
        #expect(bottomLeft.green - bottomLeft.red < 15)
        #expect(bottomRight.blue - bottomRight.red < 15)
    }
    
    @Test("Disabling showsStageGlow renders a uniform canvas in increased contrast")
    func showsStageGlowFalseInIncreasedContrastRendersUniformCanvas() throws {
        let style = ElementCallStyle(theme: GlowOptOutTheme(),
                                     icons: ElementCallTokenIcons(),
                                     avatars: ElementCallTokenAvatars())
        let ringing = try render(ringingVoiceCall(style: style), contrast: .high)
        let canvas = try render(bareCanvas(style: style), contrast: .high)
        
        let seamY = ringing.height - Int(ElementCallStage.glowHeight * Self.renderScale)
        let sampleX = 40
        
        for y in (seamY - 6)...(seamY + 6) {
            #expect(ringing.pixel(x: sampleX, y: y).maxDifference(canvas.pixel(x: sampleX, y: y)) <= 1)
        }
        
        let bottomY = ringing.height - 60
        let topPixel = canvas.pixel(x: sampleX, y: 200)
        #expect(ringing.pixel(x: 40, y: bottomY).maxDifference(topPixel) <= 1)
        #expect(ringing.pixel(x: ringing.width - 40, y: bottomY).maxDifference(topPixel) <= 1)
    }
    
    @Test("The stock theme preserves its teal-to-blue stage glow under controls")
    func stockThemePreservesTealToBlueStageGlow() throws {
        #expect(ElementCallStyle.stock.theme.showsStageGlow)
        let ringing = try render(ringingVoiceCall(style: .stock), contrast: .normal)
        let bottomY = ringing.height - 60
        let bottomLeft = ringing.pixel(x: 40, y: bottomY)
        let bottomRight = ringing.pixel(x: ringing.width - 40, y: bottomY)
        
        #expect(bottomLeft.green > bottomLeft.red + 40)
        #expect(bottomRight.blue > bottomRight.red + 40)
    }
    
    @Test("A host theme overriding stageGlow keeps its custom style through the protocol")
    func customStageGlowStyleStillTakesEffectThroughProtocol() throws {
        let theme: any ElementCallThemeProtocol = CustomStageGlowTheme()
        #expect(theme.showsStageGlow)
        let style = ElementCallStyle(theme: theme,
                                     icons: ElementCallTokenIcons(),
                                     avatars: ElementCallTokenAvatars())
        let ringing = try render(ringingVoiceCall(style: style), contrast: .normal)
        let bottomY = ringing.height - 60
        let bottomLeft = ringing.pixel(x: 40, y: bottomY)
        let bottomRight = ringing.pixel(x: ringing.width - 40, y: bottomY)
        
        // Magenta custom glow keeps both red and blue well above green, unlike stock teal/blue.
        #expect(bottomLeft.red > bottomLeft.green + 40)
        #expect(bottomLeft.blue > bottomLeft.green + 40)
        #expect(bottomRight.red > bottomRight.green + 40)
        #expect(bottomRight.blue > bottomRight.green + 40)
    }
    
    // MARK: - Helpers
    
    private func ringingVoiceCall(style: ElementCallStyle) -> some View {
        ElementCallView(context: .preview(state: ElementCallPreviewFixtures.ringing(isAudioCall: true)),
                        pictureInPictureSourceView: UIView(),
                        callProvider: ElementCallPreviewFixtures.noCall)
            .environment(\.elementCallStyle, style)
            .environment(\.elementCallGlassEnabled, false)
            .environment(\.colorScheme, .dark)
    }
    
    private func bareCanvas(style: ElementCallStyle) -> some View {
        ElementCallCanvas()
            .ignoresSafeArea()
            .environment(\.elementCallStyle, style)
            .environment(\.colorScheme, .dark)
    }
    
    private func render<Content: View>(_ view: Content, contrast: UIAccessibilityContrast) throws -> PixelBuffer {
        let bounds = CGRect(origin: .zero, size: Self.renderSize)
        let observedContrast = ContrastObservation()
        let probedView = view.background {
            ContrastProbe(observation: observedContrast)
        }
        let controller = UIHostingController(rootView: probedView)
        controller.traitOverrides.userInterfaceStyle = .dark
        controller.traitOverrides.accessibilityContrast = contrast
        
        let window = UIWindow(frame: bounds)
        window.traitOverrides.userInterfaceStyle = .dark
        window.traitOverrides.accessibilityContrast = contrast
        window.rootViewController = controller
        window.isHidden = false
        controller.view.frame = bounds
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        
        let format = UIGraphicsImageRendererFormat()
        format.scale = Self.renderScale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: Self.renderSize, format: format).image { context in
            if !window.drawHierarchy(in: bounds, afterScreenUpdates: true) {
                window.layer.render(in: context.cgContext)
            }
        }
        window.isHidden = true
        
        let expectedContrast: ColorSchemeContrast = contrast == .high ? .increased : .standard
        #expect(observedContrast.value == expectedContrast)
        
        let cgImage = try #require(image.cgImage)
        return try PixelBuffer(cgImage: cgImage)
    }
}

@MainActor
private final class ContrastObservation {
    var value: ColorSchemeContrast?
}

private struct ContrastProbe: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let observation: ContrastObservation
    
    var body: some View {
        observation.value = contrast
        return Color.clear
    }
}

private struct RGBPixel {
    let red: Int
    let green: Int
    let blue: Int
    
    func maxDifference(_ other: RGBPixel) -> Int {
        max(abs(red - other.red), max(abs(green - other.green), abs(blue - other.blue)))
    }
}

private struct PixelBuffer {
    let width: Int
    let height: Int
    private let bytes: [UInt8]
    
    init(cgImage: CGImage) throws {
        width = cgImage.width
        height = cgImage.height
        let width = width
        let height = height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let didDraw = buffer.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(data: baseAddress,
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return false
            }
            // Row 0 of `buffer` corresponds to the top row of `cgImage` (`y = 0`).
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        try #require(didDraw)
        bytes = buffer
    }
    
    func pixel(x: Int, y: Int) -> RGBPixel {
        let clampedX = min(max(0, x), width - 1)
        let clampedY = min(max(0, y), height - 1)
        let offset = (clampedY * width + clampedX) * 4
        return RGBPixel(red: Int(bytes[offset]),
                        green: Int(bytes[offset + 1]),
                        blue: Int(bytes[offset + 2]))
    }
}

private nonisolated struct GlowOptOutTheme: ElementCallThemeProtocol {
    private let base = ElementCallTokenTheme()
    
    @MainActor var bgCanvasDefault: Color {
        base.bgCanvasDefault
    }
    
    @MainActor var callBackgroundGradient: Gradient? {
        let red = Color(red: 0xCB / 255, green: 0x20 / 255, blue: 0)
        return Gradient(colors: [0.33, 0.22, 0.11, 0.07, 0.04, 0].map { red.opacity($0) })
    }
    
    @MainActor var showsStageGlow: Bool {
        false
    }
    
    @MainActor var bgCanvasDefaultLevel: Color {
        base.bgCanvasDefaultLevel
    }
    
    @MainActor var bgSubtleSecondary: Color {
        base.bgSubtleSecondary
    }
    
    @MainActor var bgAccentRest: Color {
        base.bgAccentRest
    }
    
    @MainActor var bgActionPrimaryRest: Color {
        base.bgActionPrimaryRest
    }
    
    @MainActor var bgCriticalPrimary: Color {
        base.bgCriticalPrimary
    }
    
    @MainActor var iconPrimary: Color {
        base.iconPrimary
    }
    
    @MainActor var iconQuaternary: Color {
        base.iconQuaternary
    }
    
    @MainActor var iconAccentPrimary: Color {
        base.iconAccentPrimary
    }
    
    @MainActor var iconCriticalPrimary: Color {
        base.iconCriticalPrimary
    }
    
    @MainActor var iconOnSolidPrimary: Color {
        base.iconOnSolidPrimary
    }
    
    @MainActor var textPrimary: Color {
        base.textPrimary
    }
    
    @MainActor var textSecondary: Color {
        base.textSecondary
    }
    
    @MainActor var textCriticalPrimary: Color {
        base.textCriticalPrimary
    }
    
    @MainActor var borderSuccessSubtle: Color {
        base.borderSuccessSubtle
    }
    
    @MainActor var borderInteractiveSecondary: Color {
        base.borderInteractiveSecondary
    }
    
    @MainActor var bodySM: Font {
        base.bodySM
    }
    
    @MainActor var bodySMSemibold: Font {
        base.bodySMSemibold
    }
    
    @MainActor var bodyLGSemibold: Font {
        base.bodyLGSemibold
    }
}

/// Overrides only `stageGlow` (not `showsStageGlow`) to prove existing custom themes keep working
/// through `any ElementCallThemeProtocol`.
private nonisolated struct CustomStageGlowTheme: ElementCallThemeProtocol {
    private let base = ElementCallTokenTheme()
    
    @MainActor var bgCanvasDefault: Color {
        base.bgCanvasDefault
    }
    
    @MainActor var stageGlow: AnyShapeStyle {
        AnyShapeStyle(Color(red: 0.85, green: 0.10, blue: 0.85))
    }
    
    @MainActor var bgCanvasDefaultLevel: Color {
        base.bgCanvasDefaultLevel
    }
    
    @MainActor var bgSubtleSecondary: Color {
        base.bgSubtleSecondary
    }
    
    @MainActor var bgAccentRest: Color {
        base.bgAccentRest
    }
    
    @MainActor var bgActionPrimaryRest: Color {
        base.bgActionPrimaryRest
    }
    
    @MainActor var bgCriticalPrimary: Color {
        base.bgCriticalPrimary
    }
    
    @MainActor var iconPrimary: Color {
        base.iconPrimary
    }
    
    @MainActor var iconQuaternary: Color {
        base.iconQuaternary
    }
    
    @MainActor var iconAccentPrimary: Color {
        base.iconAccentPrimary
    }
    
    @MainActor var iconCriticalPrimary: Color {
        base.iconCriticalPrimary
    }
    
    @MainActor var iconOnSolidPrimary: Color {
        base.iconOnSolidPrimary
    }
    
    @MainActor var textPrimary: Color {
        base.textPrimary
    }
    
    @MainActor var textSecondary: Color {
        base.textSecondary
    }
    
    @MainActor var textCriticalPrimary: Color {
        base.textCriticalPrimary
    }
    
    @MainActor var borderSuccessSubtle: Color {
        base.borderSuccessSubtle
    }
    
    @MainActor var borderInteractiveSecondary: Color {
        base.borderInteractiveSecondary
    }
    
    @MainActor var bodySM: Font {
        base.bodySM
    }
    
    @MainActor var bodySMSemibold: Font {
        base.bodySMSemibold
    }
    
    @MainActor var bodyLGSemibold: Font {
        base.bodyLGSemibold
    }
}
