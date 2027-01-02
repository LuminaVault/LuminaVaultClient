import SwiftUI

extension LVDesign {
    struct Button: View {
        enum Variant { case primary, secondary, ghost, destructive, icon }

        var title: String
        var systemImage: String?
        var variant: Variant = .primary
        var isDisabled = false
        var action: () -> Void = {}

        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            SwiftUI.Button(action: { if !isDisabled { action() } }) {
                label
            }
            .buttonStyle(Chrome(variant: variant, isDisabled: isDisabled, reduceMotion: reduceMotion))
            .allowsHitTesting(!isDisabled)
            .accessibilityAddTraits(.isButton)
            .accessibilityRespondsToUserInteraction(!isDisabled)
            .accessibilityLabel(title)
        }

        @ViewBuilder
        private var label: some View {
            if variant == .icon, let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .medium))
            } else if let systemImage {
                HStack(spacing: 6) {
                    Image(systemName: systemImage)
                    Text(title)
                }
            } else {
                Text(title)
            }
        }

        private struct Chrome: ButtonStyle {
            var variant: Variant
            var isDisabled: Bool
            var reduceMotion: Bool

            func makeBody(configuration: Configuration) -> some View {
                let pressed = configuration.isPressed && !isDisabled
                configuration.label
                    .font(LVDesign.buttonLabel)
                    .foregroundStyle(foreground(pressed: pressed))
                    .frame(width: variant == .icon ? 30 : nil, height: variant == .icon ? 30 : 32)
                    .padding(.horizontal, variant == .icon ? 0 : 12)
                    .background(fill(pressed: pressed), in: RoundedRectangle(cornerRadius: LVDesign.radiusSM))
                    .overlay {
                        RoundedRectangle(cornerRadius: LVDesign.radiusSM)
                            .strokeBorder(border(pressed: pressed), lineWidth: 1)
                    }
                    .animation(LVDesign.animation(reduceMotion), value: pressed)
            }

            private func fill(pressed: Bool) -> Color {
                if isDisabled { return LVDesign.bgSubtle }
                switch variant {
                case .primary:
                    return pressed ? LVDesign.accentHover : LVDesign.accent
                case .secondary:
                    return pressed ? LVDesign.bgHover : LVDesign.bgSubtle
                case .ghost, .icon:
                    return pressed ? LVDesign.bgHover : .clear
                case .destructive:
                    return LVDesign.dangerSubtle
                }
            }

            private func foreground(pressed: Bool) -> Color {
                if isDisabled { return LVDesign.textDisabled }
                switch variant {
                case .primary:
                    return LVDesign.accentInk
                case .secondary:
                    return LVDesign.textPrimary
                case .ghost, .icon:
                    return pressed ? LVDesign.textPrimary : LVDesign.textSecondary
                case .destructive:
                    return LVDesign.danger
                }
            }

            private func border(pressed: Bool) -> Color {
                if isDisabled { return LVDesign.borderHairline }
                switch variant {
                case .secondary:
                    return pressed ? LVDesign.borderStrong : LVDesign.borderHairline
                case .destructive:
                    return pressed ? LVDesign.danger : .clear
                default:
                    return .clear
                }
            }
        }
    }

    struct Input: View {
        var label: String?
        var placeholder: String
        @Binding var text: String
        @FocusState private var focused: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                if let label {
                    Text(label)
                        .font(LVDesign.sectionLabel)
                        .foregroundStyle(LVDesign.textMuted)
                }
                TextField(placeholder, text: $text)
                    .font(LVDesign.snippet)
                    .foregroundStyle(LVDesign.textPrimary)
                    .focused($focused)
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(LVDesign.bgSubtle, in: RoundedRectangle(cornerRadius: LVDesign.radiusSM))
                    .overlay {
                        RoundedRectangle(cornerRadius: LVDesign.radiusSM)
                            .strokeBorder(focused ? LVDesign.accent : LVDesign.borderHairline, lineWidth: focused ? 2 : 1)
                    }
            }
        }
    }

    struct SearchInput: View {
        var placeholder: String = "Search"
        @Binding var text: String
        @FocusState private var focused: Bool

        var body: some View {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(LVDesign.textMuted)
                TextField(placeholder, text: $text)
                    .font(LVDesign.snippet)
                    .foregroundStyle(LVDesign.textPrimary)
                    .focused($focused)
                if !text.isEmpty {
                    SwiftUI.Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(LVDesign.textSecondary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .frame(height: 34)
            .background(LVDesign.bgSubtle, in: RoundedRectangle(cornerRadius: LVDesign.radiusSM))
            .overlay {
                RoundedRectangle(cornerRadius: LVDesign.radiusSM)
                    .strokeBorder(focused ? LVDesign.accent : LVDesign.borderHairline, lineWidth: focused ? 2 : 1)
            }
            .accessibilityElement(children: .contain)
        }
    }

    struct Tag: View {
        enum Tone { case muted, accent, warning, danger, success }

        var text: String
        var tone: Tone = .muted

        var body: some View {
            Text(text)
                .font(LVDesign.sectionLabel)
                .foregroundStyle(foreground)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(background, in: RoundedRectangle(cornerRadius: LVDesign.radiusXS))
        }

        private var foreground: Color {
            switch tone {
            case .muted: LVDesign.textSecondary
            case .accent: LVDesign.accent
            case .warning: LVDesign.warning
            case .danger: LVDesign.danger
            case .success: LVDesign.success
            }
        }

        private var background: Color {
            switch tone {
            case .muted: LVDesign.bgSubtle
            case .accent: LVDesign.accentSubtle
            case .warning: LVDesign.warningSubtle
            case .danger: LVDesign.dangerSubtle
            case .success: LVDesign.successSubtle
            }
        }
    }

    struct LoadingState: View {
        enum Kind { case placeholder, inline }

        var kind: Kind = .placeholder
        var label = "Loading"

        var body: some View {
            switch kind {
            case .placeholder:
                VStack(alignment: .leading, spacing: LVDesign.space8) {
                    bar(width: 140)
                    bar(width: nil)
                    bar(width: 220)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
            case .inline:
                HStack(spacing: LVDesign.space8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(LVDesign.textMuted)
                    Text(label)
                        .font(LVDesign.snippet)
                        .foregroundStyle(LVDesign.textMuted)
                }
                .accessibilityElement(children: .combine)
            }
        }

        private func bar(width: CGFloat?) -> some View {
            RoundedRectangle(cornerRadius: LVDesign.radiusXS)
                .fill(LVDesign.bgSubtle)
                .overlay {
                    RoundedRectangle(cornerRadius: LVDesign.radiusXS)
                        .strokeBorder(LVDesign.borderHairline, lineWidth: 1)
                }
                .frame(width: width, height: 12)
                .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        }
    }
}
