// What MarkdownUI draws for an image: in a note, the vault's own pictures and
// the ones on other sites the reader asked for; anywhere else, nothing.

import Algorithms
import MarkdownUI
import SwiftUI
import UIKit

// MARK: - Providers

/// For text an AI wrote (chat, reflections, Today): no image is loaded. A
/// picture there loads from whatever address the model wrote, which can carry
/// vault text out.
struct NoImageProvider: ImageProvider {
    func makeImage(url _: URL?) -> some View {
        EmptyView()
    }
}

nonisolated struct NoInlineImageProvider: InlineImageProvider {
    func image(with _: URL, label _: String) async throws -> Image {
        throw NoteImageError.held
    }
}

/// An image that stands by itself in a note.
struct NoteBlockImageProvider: ImageProvider {
    let store: NoteImageStore

    func makeImage(url: URL?) -> some View {
        NoteImageView(link: NoteImageLink(providerURL: url, label: ""), store: store)
    }
}

/// An image in a line of a note's text. It throws only when cancelled: one
/// throw and MarkdownUI drops every image in the paragraph.
nonisolated struct NoteInlineImageProvider: InlineImageProvider {
    let store: NoteImageStore

    func image(with url: URL, label: String) async throws -> Image {
        try await store.inlineImage(url: url, label: label)
    }
}

// MARK: - One image

/// Loads when it scrolls into view and lets go of its pixels when it leaves.
struct NoteImageView: View {
    let link: NoteImageLink
    let store: NoteImageStore

    @Environment(\.lvPalette) private var palette
    @State private var phase = Phase.waiting
    @State private var isVisible = false

    private enum Phase {
        case waiting
        case loaded(UIImage)
        /// Scrolled away: the space is kept, the pixels are not.
        case released(CGSize)
        case problem(String)
    }

    private struct LoadKey: Hashable {
        var link: NoteImageLink
        var visible: Bool
        var allowed: Bool
    }

    private var isAllowed: Bool {
        if case let .remote(address) = link.source {
            return store.gate.allows(address)
        }
        return true
    }

    var body: some View {
        content
            .onScrollVisibilityChange(threshold: 0.01) { isVisible = $0 }
            .task(id: LoadKey(link: link, visible: isVisible, allowed: isAllowed)) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .waiting:
            placeholder(link.alt.isEmpty ? link.name : link.alt, loading: isAllowed)
        case let .loaded(image):
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: width(for: image.size))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        case let .released(size):
            Color.clear
                .aspectRatio(size, contentMode: .fit)
                .frame(maxWidth: width(for: size))
        case let .problem(message):
            placeholder(message, loading: false)
        }
    }

    /// The width the note asked for (`|300`), or the picture's own.
    private func width(for size: CGSize) -> CGFloat {
        link.width.map { CGFloat($0) } ?? size.width
    }

    private func placeholder(_ text: String, loading: Bool) -> some View {
        HStack(spacing: 6) {
            if loading {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "photo")
            }
            Text(text.isEmpty ? "Image" : text)
        }
        .font(.caption)
        .foregroundStyle(palette.textSecondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 32)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(palette.surfaceStroke, style: StrokeStyle(lineWidth: 1, dash: [4])),
        )
    }

    private func load() async {
        guard isVisible else {
            if case let .loaded(image) = phase {
                phase = .released(image.size)
            }
            return
        }
        // Cancelled, by scrolling away or leaving the note: nothing to show yet.
        guard let result = try? await store.result(for: link) else { return }
        switch result {
        case let .image(image): phase = .loaded(image)
        case let .problem(message): phase = .problem(message)
        }
    }
}

// MARK: - Asking about other sites

struct NoteRemoteImagesBanner: View {
    /// The addresses of the note's images on other sites.
    let addresses: [String]
    let gate: RemoteImageGate

    @Environment(\.lvPalette) private var palette

    var body: some View {
        let held = gate.held(among: addresses)
        VStack(alignment: .leading, spacing: 8) {
            if held.isEmpty {
                Text("\(Self.images(addresses.count)) from other sites.")
                Button("Hide images") { gate.setAlways(false) }
            } else {
                Text(
                    "\(Self.images(held.count)) from other sites not loaded. Loading tells those sites that you opened this note.",
                )
                HStack(spacing: 16) {
                    Button("Show images") { gate.show(Array(addresses.uniqued())) }
                        .fontWeight(.semibold)
                    Button("Always show") { gate.setAlways(true) }
                }
            }
        }
        .font(.caption)
        .foregroundStyle(palette.textSecondary)
        .tint(palette.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.surfaceStroke, lineWidth: 1))
    }

    static func images(_ count: Int) -> String {
        count == 1 ? "1 image" : "\(count) images"
    }
}
