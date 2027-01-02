import SwiftUI

#if DEBUG
/// Dev gallery for the Graphite / Warm Paper primitives.
/// Open this preview. It is not registered in the tab bar.
struct DesignGalleryView: View {
    @State private var title = ""
    @State private var query = "pricing"
    @State private var dialog = false
    @State private var sheet = false
    @State private var popover = false
    @State private var menuNote = "No item chosen"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LVDesign.space32) {
                VStack(alignment: .leading, spacing: LVDesign.space8) {
                    Text("Dev only · preview, not a tab")
                        .dsMeta()
                    Text("Design gallery")
                        .dsPageTitle()
                }

                swatches
                typeSamples
                buttons
                fields
                tags
                rows
                notices
                note
                overlays
            }
            .padding(.horizontal, LVDesign.space24)
            .padding(.top, LVDesign.space32)
            .padding(.bottom, LVDesign.space24)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(LVDesign.bgCanvas)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            brainBar
        }
        .overlay {
            if dialog {
                LVDesign.Dialog(isPresented: $dialog, title: "Move note") {
                    Text("Move “Pricing architecture” to Reading.")
                        .dsSnippet()
                    HStack {
                        Spacer()
                        LVDesign.Button(title: "Cancel", variant: .ghost) { dialog = false }
                        LVDesign.Button(title: "Move") { dialog = false }
                    }
                }
            }
        }
    }

    private var swatches: some View {
        VStack(alignment: .leading, spacing: 0) {
            LVDesign.SectionHeader(title: "Color")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
                chip("bgCanvas", LVDesign.bgCanvas)
                chip("bgSurface", LVDesign.bgSurface)
                chip("bgSubtle", LVDesign.bgSubtle)
                chip("bgHover", LVDesign.bgHover)
                chip("accent", LVDesign.accent)
                chip("accentInk", LVDesign.accentInk)
                chip("textPrimary", LVDesign.textPrimary)
                chip("danger", LVDesign.danger)
                chip("warning", LVDesign.warning)
                chip("success", LVDesign.success)
            }
            HStack(spacing: LVDesign.space8) {
                Text("Primary label on accent")
                    .dsSnippet()
                Text("Accent ink")
                    .font(LVDesign.buttonLabel)
                    .foregroundStyle(LVDesign.accentInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(LVDesign.accent, in: RoundedRectangle(cornerRadius: LVDesign.radiusXS))
            }
            .padding(.top, LVDesign.space12)
        }
    }

    private func chip(_ name: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            color.frame(height: 48)
            Text(name)
                .dsMono()
                .foregroundStyle(LVDesign.textPrimary)
                .padding(8)
        }
        .background(LVDesign.bgSurface)
        .clipShape(RoundedRectangle(cornerRadius: LVDesign.radiusMD))
        .overlay {
            RoundedRectangle(cornerRadius: LVDesign.radiusMD)
                .strokeBorder(LVDesign.borderHairline, lineWidth: 1)
        }
    }

    private var typeSamples: some View {
        VStack(alignment: .leading, spacing: LVDesign.space8) {
            LVDesign.SectionHeader(title: "Type")
            Text("Page title · 22").dsPageTitle()
            Text("Editor heading").dsEditorH1()
            Text("Editor body at 15.5px. A calm Markdown note with a 68-character measure.")
                .dsEditorBody()
                .lineSpacing(4)
            Text("Body chrome at 14px.").dsBody()
            Text("Snippet at 13px, secondary color.").dsSnippet()
            Text("Meta · 12 Jan 2027 · 1280").dsMeta()
            Text("const shortcut = true")
                .dsMono()
                .foregroundStyle(LVDesign.textMuted)
        }
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 0) {
            LVDesign.SectionHeader(title: "Buttons") {
                LVDesign.Button(title: "Open dialog", variant: .ghost) { dialog = true }
            }
            Flow(spacing: LVDesign.space8) {
                LVDesign.Button(title: "Primary") {}
                LVDesign.Button(title: "Secondary", variant: .secondary) {}
                LVDesign.Button(title: "Ghost", variant: .ghost) {}
                LVDesign.Button(title: "Delete note", variant: .destructive) {}
                LVDesign.Button(title: "More", systemImage: "ellipsis", variant: .icon) {}
                LVDesign.Button(title: "Primary off", isDisabled: true) {}
                LVDesign.Button(title: "Secondary off", variant: .secondary, isDisabled: true) {}
                LVDesign.Button(title: "Voice unavailable", systemImage: "mic", variant: .icon, isDisabled: true) {}
            }
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: LVDesign.space12) {
            LVDesign.SectionHeader(title: "Fields")
            LVDesign.Input(label: "Title", placeholder: "Untitled note", text: $title)
            LVDesign.SearchInput(text: $query)
        }
    }

    private var tags: some View {
        VStack(alignment: .leading, spacing: 0) {
            LVDesign.SectionHeader(title: "Tags")
            Flow(spacing: LVDesign.space8) {
                LVDesign.Tag(text: "Reading")
                LVDesign.Tag(text: "Linked", tone: .accent)
                LVDesign.Tag(text: "Conflict", tone: .warning)
                LVDesign.Tag(text: "Failed", tone: .danger)
                LVDesign.Tag(text: "Saved", tone: .success)
            }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            LVDesign.SectionHeader(title: "Recent notes")
            LVDesign.ListRow(
                title: "Pricing architecture",
                snippet: "Keep a single 7-day trial. No feature gating during the trial.",
                meta: "Jan 2"
            )
            LVDesign.ListRow(
                title: "Onboarding flow",
                snippet: "Day 1 import, then the first note the person actually writes.",
                meta: "Dec 28"
            )
            LVDesign.ListRow(
                title: "Export ownership",
                snippet: "Markdown and ZIP, one click, on the paywall.",
                meta: "Dec 12"
            )
        }
    }

    private var notices: some View {
        VStack(alignment: .leading, spacing: LVDesign.space12) {
            LVDesign.SectionHeader(title: "Notices")
            LVDesign.InlineNotice(
                text: "Sync conflict. This note changed on another device. Keep this copy or review the other one."
            )
            LVDesign.InlineNotice(tone: .danger, text: "Could not save. The server rejected the write.")
            LVDesign.InlineNotice(tone: .info, text: "Indexed. Backlinks for this note are ready.")
            LVDesign.EmptyState(message: "No notes in this space yet.", actionLabel: "New note") {}
            LVDesign.LoadingState()
            LVDesign.LoadingState(kind: .inline, label: "Saving")
        }
    }

    private var note: some View {
        VStack(alignment: .leading, spacing: 0) {
            LVDesign.SectionHeader(title: "Reading width")
            Text("Pricing architecture")
                .dsEditorH1()
            Text("Keep a single 7-day trial converting to a flat monthly subscription, with no complex feature gating during the trial period.")
                .dsEditorBody()
                .lineSpacing(6)
                .padding(.bottom, 14)
            Text("Highlight one-click full Markdown and ZIP export on the paywall so people never worry about lock-in.")
                .dsEditorBody()
                .lineSpacing(6)
        }
        .frame(maxWidth: 560, alignment: .leading)
    }

    private var overlays: some View {
        VStack(alignment: .leading, spacing: LVDesign.space8) {
            LVDesign.SectionHeader(title: "Overlays")
            Flow(spacing: LVDesign.space8) {
                LVDesign.Button(title: "Sheet", variant: .secondary) { sheet = true }
                LVDesign.Popover(isPresented: $popover) {
                    LVDesign.Button(title: "Popover", variant: .secondary) { popover = true }
                } content: {
                    Text("Updated Jan 2. One space, no nested card.")
                        .dsSnippet()
                }
                LVDesign.Menu(title: "Menu") {
                    SwiftUI.Button("Duplicate") { menuNote = "Duplicated" }
                    SwiftUI.Button("Move to Reading") { menuNote = "Moved" }
                    SwiftUI.Button("Delete", role: .destructive) { menuNote = "Deleted" }
                }
            }
            Text(menuNote).dsMeta()
            LVDesign.Sheet(isPresented: $sheet, title: "Inspector") {
                Text("Properties sit on the surface. No second card inside.")
                    .dsSnippet()
            }
        }
    }

    /// Bottom bar inset. Step 1 reuses `safeAreaInset` so the bar clears the home indicator.
    private var brainBar: some View {
        HStack(spacing: LVDesign.space8) {
            Text("Ask the vault")
                .dsSnippet()
                .frame(maxWidth: .infinity, alignment: .leading)
            LVDesign.Button(title: "Voice unavailable", systemImage: "mic", variant: .icon, isDisabled: true) {}
            LVDesign.Button(title: "Send", isDisabled: true) {}
        }
        .padding(.horizontal, LVDesign.space16)
        .padding(.vertical, LVDesign.space12)
        .background(LVDesign.bgSurface)
        .overlay(alignment: .top) {
            Rectangle().fill(LVDesign.borderHairline).frame(height: 1)
        }
    }
}

/// Simple wrapping row for the gallery. Not a product layout primitive.
private struct Flow<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        LVDesignFlowLayout(spacing: spacing) {
            content()
        }
    }
}

private struct LVDesignFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += row + spacing
                row = 0
            }
            row = max(row, size.height)
            x += size.width + spacing
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += row + spacing
                row = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            row = max(row, size.height)
            x += size.width + spacing
        }
    }
}

#Preview("Graphite Dark") {
    DesignGalleryView()
        .preferredColorScheme(.dark)
}

#Preview("Warm Paper Light") {
    DesignGalleryView()
        .preferredColorScheme(.light)
}
#endif
