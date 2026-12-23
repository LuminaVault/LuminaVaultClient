// LuminaVaultClient/LuminaVaultClient/Utilities/Extensions/View+LVPulse.swift
import SwiftUI

extension View {
    /// Soft repeating scale + glow opacity pulse, palette-tinted.
    /// Pass `active: false` to freeze it (used to gate the tab-bar Home pulse
    /// behind "there are pending insights"). Respects Reduce Motion.
    func lvPulse(active: Bool = true) -> some View {
        modifier(LVPulseModifier(active: active))
    }

    /// Tap feedback for a `Button` or `NavigationLink`: scale down + brief glow
    /// flash on press, palette-tinted. It replaces `.buttonStyle(.plain)`; the
    /// innermost style wins, so do not set both.
    func lvGlowPress() -> some View {
        buttonStyle(LVGlowPressStyle())
    }
}

private struct LVPulseModifier: ViewModifier {
    @Environment(\.lvPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let active: Bool
    @State private var phase: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .shadow(color: palette.glowPrimary.opacity(glow), radius: 14)
            .animation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true), value: phase)
            .onAppear { if active && !reduceMotion { phase = 1 } }
            .onChange(of: active) { _, on in
                if reduceMotion { phase = 0; return }
                phase = on ? 1 : 0
            }
    }

    private var scale: CGFloat { 1 + (active && !reduceMotion ? phase * 0.06 : 0) }
    private var glow: Double { active && !reduceMotion ? 0.4 + Double(phase) * 0.4 : 0 }
}

/// A button style, not a drag gesture that starts at zero distance: that one
/// won against the scroll view, so a list could not be scrolled by a drag that
/// began on one of its rows.
private struct LVGlowPressStyle: ButtonStyle {
    @Environment(\.lvPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // Under Reduce Motion the press keeps its glow but drops the
            // scale — the feedback survives, the movement doesn't.
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .shadow(color: palette.glowPrimary.opacity(configuration.isPressed ? 0.6 : 0), radius: 16)
            .lvAnimation(LVMotion.snap, value: configuration.isPressed)
    }
}
