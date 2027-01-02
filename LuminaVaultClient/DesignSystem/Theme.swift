import SwiftUI
import UIKit

/// Graphite (dark) and Warm Paper (light) tokens.
/// Hex values live only in this file. Primitives read `LVDesign` symbols.
/// See `docs/design/DESIGN.md`.
enum LVDesign {
    static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    static let bgCanvas = dynamic(light: rgb(0xFAF9F7), dark: rgb(0x0F0F11))
    static let bgSurface = dynamic(light: rgb(0xFFFFFF), dark: rgb(0x161619))
    static let bgSubtle = dynamic(light: rgb(0xF2F1EE), dark: rgb(0x1D1D21))
    static let bgHover = dynamic(light: rgb(0xEAE8E3), dark: rgb(0x242429))
    static let borderHairline = dynamic(
        light: rgb(0x141413, 0.08),
        dark: UIColor(white: 1, alpha: 0.07)
    )
    static let borderStrong = dynamic(
        light: rgb(0x141413, 0.16),
        dark: UIColor(white: 1, alpha: 0.14)
    )
    static let textPrimary = dynamic(light: rgb(0x18181A), dark: rgb(0xEDEDEF))
    static let textSecondary = dynamic(light: rgb(0x5A5A63), dark: rgb(0xA1A1AA))
    static let textMuted = dynamic(light: rgb(0x70707A), dark: rgb(0x84848E))
    static let textDisabled = dynamic(light: rgb(0x9C9CA6), dark: rgb(0x6B6B75))
    static let accent = dynamic(light: rgb(0x1F766E), dark: rgb(0x4AA39A))
    static let accentHover = dynamic(light: rgb(0x19615A), dark: rgb(0x5BB3AA))
    static let accentSubtle = dynamic(light: rgb(0x1F766E, 0.09), dark: rgb(0x4AA39A, 0.12))
    /// Dark ink `#0A1413` on `#4AA39A`. White on `#1F766E` in light mode.
    static let accentInk = dynamic(light: rgb(0xFFFFFF), dark: rgb(0x0A1413))
    static let danger = dynamic(light: rgb(0xB84040), dark: rgb(0xD96B6B))
    static let dangerSubtle = dynamic(light: rgb(0xB84040, 0.09), dark: rgb(0xD96B6B, 0.12))
    static let warning = dynamic(light: rgb(0x9E6C1F), dark: rgb(0xD1A054))
    static let warningSubtle = dynamic(light: rgb(0x9E6C1F, 0.09), dark: rgb(0xD1A054, 0.12))
    static let success = dynamic(light: rgb(0x2F7A52), dark: rgb(0x5DA87E))
    static let successSubtle = dynamic(light: rgb(0x2F7A52, 0.09), dark: rgb(0x5DA87E, 0.12))
    static let backdrop = dynamic(
        light: rgb(0x141413, 0.34),
        dark: UIColor(white: 0, alpha: 0.56)
    )

    static let space4: CGFloat = 4
    static let space8: CGFloat = 8
    static let space12: CGFloat = 12
    static let space16: CGFloat = 16
    static let space24: CGFloat = 24
    static let space32: CGFloat = 32
    static let space48: CGFloat = 48

    static let radiusXS: CGFloat = 4
    static let radiusSM: CGFloat = 6
    static let radiusMD: CGFloat = 10
    static let radiusLG: CGFloat = 14

    static let pageTitle = Font.system(size: 22, weight: .semibold)
    static let editorH1 = Font.system(size: 28, weight: .semibold)
    static let editorBody = Font.system(size: 15.5, weight: .regular)
    static let body = Font.system(size: 14, weight: .regular)
    static let snippet = Font.system(size: 13, weight: .regular)
    static let meta = Font.system(size: 12, weight: .regular)
    static let buttonLabel = Font.system(size: 13, weight: .medium)
    static let sectionLabel = Font.system(size: 12, weight: .medium)
    /// SF Mono. Use only for code and shortcut badges.
    static let mono = Font.system(size: 13, weight: .regular, design: .monospaced)
    static let monoBadge = Font.system(size: 11, weight: .medium, design: .monospaced)

    static let motion = Animation.timingCurve(0.2, 0, 0, 1, duration: 0.15)

    static func animation(_ reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : motion
    }
}

extension View {
    func dsPageTitle() -> some View {
        font(LVDesign.pageTitle)
            .tracking(-0.44)
            .foregroundStyle(LVDesign.textPrimary)
    }

    func dsEditorH1() -> some View {
        font(LVDesign.editorH1)
            .tracking(-0.7)
            .foregroundStyle(LVDesign.textPrimary)
    }

    func dsEditorBody() -> some View {
        font(LVDesign.editorBody)
            .foregroundStyle(LVDesign.textPrimary)
    }

    func dsBody() -> some View {
        font(LVDesign.body)
            .foregroundStyle(LVDesign.textPrimary)
    }

    func dsSnippet() -> some View {
        font(LVDesign.snippet)
            .foregroundStyle(LVDesign.textSecondary)
    }

    func dsMeta() -> some View {
        font(LVDesign.meta)
            .foregroundStyle(LVDesign.textMuted)
            .monospacedDigit()
    }

    func dsMono() -> some View {
        font(LVDesign.mono)
    }

    func dsTabular() -> some View {
        monospacedDigit()
    }
}
