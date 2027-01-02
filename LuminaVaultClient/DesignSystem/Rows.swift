import SwiftUI

extension LVDesign {
    struct ListRow: View {
        var title: String
        var snippet: String?
        var meta: String?
        var action: () -> Void = {}

        var body: some View {
            SwiftUI.Button(action: action) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: LVDesign.space12) {
                        Text(title)
                            .font(LVDesign.body.weight(.medium))
                            .foregroundStyle(LVDesign.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: LVDesign.space12)
                        if let meta {
                            Text(meta)
                                .dsMeta()
                        }
                    }
                    if let snippet {
                        Text(snippet)
                            .font(LVDesign.snippet)
                            .foregroundStyle(LVDesign.textSecondary)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, LVDesign.space8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: LVDesign.radiusSM))
            }
            .buttonStyle(RowPress())
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(LVDesign.borderHairline)
                    .frame(height: 1)
            }
        }

        private struct RowPress: ButtonStyle {
            @Environment(\.accessibilityReduceMotion) private var reduceMotion

            func makeBody(configuration: Configuration) -> some View {
                configuration.label
                    .background(
                        configuration.isPressed ? LVDesign.bgHover : .clear,
                        in: RoundedRectangle(cornerRadius: LVDesign.radiusSM)
                    )
                    .animation(LVDesign.animation(reduceMotion), value: configuration.isPressed)
            }
        }
    }

    struct SectionHeader<Action: View>: View {
        var title: String
        @ViewBuilder var action: () -> Action

        var body: some View {
            HStack(alignment: .center, spacing: LVDesign.space12) {
                Text(title)
                    .font(LVDesign.sectionLabel)
                    .foregroundStyle(LVDesign.textMuted)
                Spacer(minLength: LVDesign.space8)
                action()
            }
            .padding(.bottom, LVDesign.space8)
        }
    }

    struct InlineNotice: View {
        enum Tone { case warning, danger, info, success }

        var tone: Tone = .warning
        var text: String

        var body: some View {
            Text(text)
                .font(LVDesign.snippet)
                .foregroundStyle(LVDesign.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
                .padding(.trailing, LVDesign.space12)
                .padding(.leading, 13)
                .background(LVDesign.bgSurface, in: RoundedRectangle(cornerRadius: LVDesign.radiusMD))
                .overlay {
                    RoundedRectangle(cornerRadius: LVDesign.radiusMD)
                        .strokeBorder(LVDesign.borderHairline, lineWidth: 1)
                }
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(bar)
                        .frame(width: 3)
                        .padding(.vertical, 8)
                        .padding(.leading, 1)
                }
                .accessibilityElement(children: .combine)
        }

        private var bar: Color {
            switch tone {
            case .warning: LVDesign.warning
            case .danger: LVDesign.danger
            case .info: LVDesign.accent
            case .success: LVDesign.success
            }
        }
    }

    struct EmptyState: View {
        var message: String
        var actionLabel: String?
        var action: () -> Void = {}

        var body: some View {
            HStack(alignment: .center, spacing: LVDesign.space12) {
                Text(message)
                    .font(LVDesign.snippet)
                    .foregroundStyle(LVDesign.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let actionLabel {
                    LVDesign.Button(title: actionLabel, variant: .secondary, action: action)
                }
            }
            .padding(.vertical, LVDesign.space12)
        }
    }
}

extension LVDesign.SectionHeader where Action == EmptyView {
    init(title: String) {
        self.title = title
        self.action = { EmptyView() }
    }
}
