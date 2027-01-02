import SwiftUI

extension LVDesign {
    /// Centered surface. Escape dismisses. VoiceOver treats the panel as modal.
    struct Dialog<Content: View>: View {
        @Binding var isPresented: Bool
        var title: String
        @ViewBuilder var content: () -> Content
        @FocusState private var focused: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            ZStack {
                backdrop
                VStack(alignment: .leading, spacing: LVDesign.space12) {
                    Text(title)
                        .font(LVDesign.body.weight(.semibold))
                        .foregroundStyle(LVDesign.textPrimary)
                    content()
                }
                .padding(LVDesign.space16)
                .frame(maxWidth: 440, alignment: .leading)
                .background(LVDesign.bgSurface, in: RoundedRectangle(cornerRadius: LVDesign.radiusLG))
                .overlay {
                    RoundedRectangle(cornerRadius: LVDesign.radiusLG)
                        .strokeBorder(LVDesign.borderStrong, lineWidth: 1)
                }
                .padding(LVDesign.space24)
                .focusable()
                .focused($focused)
                .onKeyPress(.escape) {
                    isPresented = false
                    return .handled
                }
                .accessibilityAddTraits(.isModal)
                .accessibilityElement(children: .contain)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { focused = true }
            .animation(LVDesign.animation(reduceMotion), value: isPresented)
        }

        private var backdrop: some View {
            SwiftUI.Button {
                isPresented = false
            } label: {
                LVDesign.backdrop
                    .ignoresSafeArea()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
    }

    struct Sheet<Content: View>: View {
        @Binding var isPresented: Bool
        var title: String
        @ViewBuilder var content: () -> Content

        var body: some View {
            Color.clear
                .frame(width: 0, height: 0)
                .sheet(isPresented: $isPresented) {
                    VStack(alignment: .leading, spacing: LVDesign.space12) {
                        Text(title)
                            .font(LVDesign.body.weight(.semibold))
                            .foregroundStyle(LVDesign.textPrimary)
                        content()
                        Spacer(minLength: 0)
                    }
                    .padding(LVDesign.space16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(LVDesign.bgSurface)
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(LVDesign.bgSurface)
                }
        }
    }

    struct Popover<Content: View, Label: View>: View {
        @Binding var isPresented: Bool
        @ViewBuilder var label: () -> Label
        @ViewBuilder var content: () -> Content

        var body: some View {
            label()
                .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                    content()
                        .padding(LVDesign.space12)
                        .frame(minWidth: 220, alignment: .leading)
                        .background(LVDesign.bgSurface)
                        .presentationBackground(LVDesign.bgSurface)
                }
        }
    }

    struct Menu<Content: View>: View {
        var title: String
        @ViewBuilder var content: () -> Content

        var body: some View {
            SwiftUI.Menu {
                content()
            } label: {
                Text(title)
                    .font(LVDesign.buttonLabel)
                    .foregroundStyle(LVDesign.textPrimary)
                    .frame(height: 32)
                    .padding(.horizontal, 12)
                    .background(LVDesign.bgSubtle, in: RoundedRectangle(cornerRadius: LVDesign.radiusSM))
                    .overlay {
                        RoundedRectangle(cornerRadius: LVDesign.radiusSM)
                            .strokeBorder(LVDesign.borderHairline, lineWidth: 1)
                    }
            }
        }
    }
}
