// An image at an address an AI or a tool wrote: a job's result, a chat
// preview, an artifact. Loading it tells that site it was looked at, and the
// address itself can carry vault text out, so nothing is requested until the
// reader taps it. An image written out in its own address (`data:`) asks no
// one and is shown at once. "Always show" is for the reader's own notes and does not
// count here: chat asks for each image too.

import Observation
import SwiftUI
import UIKit

@Observable
final class TapToLoadImageModel {
    // Spelled `@MainActor` for the tests, as in `NoteImageFetcher`.
    typealias Fetch = @MainActor (URL) async throws -> Data
    typealias Decode = @MainActor (Data) async -> UIImage?

    enum Phase: Equatable {
        /// Not asked for. No request was made.
        case held
        case loading
        case loaded(UIImage)
        case failed
        /// No site this app may ask, and no picture in the address itself.
        case unavailable
    }

    /// The last tap. A new one, on the same image or another, is a new load.
    struct Request: Hashable {
        var url: URL
        var number: Int
    }

    private(set) var request: Request?
    private var phase = Phase.held

    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let decode: Decode

    init(
        fetch: @escaping Fetch = { url in
            guard TapToLoadImageModel.isInline(url) else { return try await RemoteImageFetch.data(from: url) }
            guard let data = NoteImageStore.data(fromDataURL: url.absoluteString) else {
                throw NoteImageError.badResponse
            }
            return data
        },
        decode: @escaping Decode = {
            await NoteImageDecoder.downsampled($0, maxPixel: NoteImageDecoder.blockPixels)
        },
    ) {
        self.fetch = fetch
        self.decode = decode
    }

    static func isInline(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "data"
    }

    /// Whether there is anything to load: other sites are asked over HTTPS only.
    static func canLoad(_ url: URL) -> Bool {
        isInline(url) || url.scheme?.lowercased() == "https"
    }

    /// What to show for `url`. A tap counts for the address it was made on: a
    /// view that is given another one asks again.
    func phase(for url: URL) -> Phase {
        guard Self.canLoad(url) else { return .unavailable }
        let current = request?.url == url ? phase : .held
        return current == .failed && Self.isInline(url) ? .unavailable : current
    }

    /// Asks for an image that needs no site, once.
    func showInline(_ url: URL) {
        guard Self.isInline(url), request?.url != url else { return }
        ask(for: url)
    }

    func ask(for url: URL) {
        request = Request(url: url, number: (request?.number ?? 0) + 1)
        phase = .loading
    }

    /// Loads what was asked for, if it is not there yet. A cancelled load
    /// (scrolled away) stays "loading" and starts again with the view.
    func load() async {
        guard let request, phase == .loading else { return }
        var image: UIImage?
        do {
            let data = try await fetch(request.url)
            image = await decode(data)
        } catch {
            // No picture. Whether that is a failure is decided below.
        }
        guard !Task.isCancelled, self.request == request else { return }
        phase = image.map(Phase.loaded) ?? .failed
    }
}

struct TapToLoadImage: View {
    let url: URL
    /// What the image is, for VoiceOver.
    let title: String
    var contentMode = ContentMode.fit
    var minHeight: CGFloat = 44

    @Environment(\.lvPalette) private var palette
    @State private var model = TapToLoadImageModel()

    private var site: String {
        url.host() ?? "another site"
    }

    var body: some View {
        content
            .onChange(of: url, initial: true) { model.showInline(url) }
            .task(id: model.request) { await model.load() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase(for: url) {
        case .held:
            button("Show image from \(site)")
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: minHeight)
                .accessibilityLabel("Loading image")
        case let .loaded(image):
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: contentMode)
                .frame(minHeight: contentMode == .fill ? minHeight : nil)
                .accessibilityLabel(title)
        case .failed:
            button("Could not load the image from \(site). Try again")
        case .unavailable:
            Text("This image cannot be shown.")
                .font(.caption)
                .foregroundStyle(palette.textSecondary)
                .padding(8)
                .frame(maxWidth: .infinity, minHeight: minHeight)
                .background(palette.surface.opacity(0.4))
                .accessibilityLabel("\(title). This image cannot be shown.")
        }
    }

    private func button(_ text: String) -> some View {
        Button {
            model.ask(for: url)
        } label: {
            Label(text, systemImage: "photo")
                .font(.caption)
                .multilineTextAlignment(.center)
                .padding(8)
                .frame(maxWidth: .infinity, minHeight: minHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.primary)
        .background(palette.surface.opacity(0.4))
        .accessibilityLabel("\(text). \(title)")
    }
}
