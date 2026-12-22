// Turns an image in a note into something to draw: the picture, or the words
// that stand in its place. This is where it is decided what may load, whatever
// the markdown said.

import ImageIO
import LuminaVaultShared
import SwiftUI
import UIKit

/// What the reader shows where a note has an image.
nonisolated enum NoteImageResult {
    case image(UIImage)
    /// No picture: a missing file, a type this device cannot show, an image on
    /// another site that was not asked for. The text names it in place.
    case problem(String)
}

final class NoteImageStore {
    typealias Decode = @MainActor (Data, Int) async -> UIImage?

    let note: NotePlace
    let gate: RemoteImageGate
    private let fetcher: NoteImageFetcher
    private let decode: Decode
    private let cache = NSCache<NSString, UIImage>()

    init(
        note: NotePlace,
        gate: RemoteImageGate,
        fetcher: NoteImageFetcher,
        decode: @escaping Decode = { await NoteImageDecoder.downsampled($0, maxPixel: $1) },
    ) {
        self.note = note
        self.gate = gate
        self.fetcher = fetcher
        self.decode = decode
        // Decoded pixels; the pictures on screen are held by their views.
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    convenience init(note: NotePlace, vaultClient: any VaultClientProtocol) {
        self.init(
            note: note,
            gate: RemoteImageGate(),
            fetcher: NoteImageFetcher(
                read: { path in
                    guard let file = try await vaultClient.readFileIfPresent(relativePath: path) else {
                        throw APIError.httpError(statusCode: 404, data: Data())
                    }
                    return file.0
                },
                list: {
                    try await vaultClient.listFiles(spaceSlug: nil, q: $0, before: nil, after: nil, limit: 100).files
                },
            ),
        )
    }

    /// The picture for `link`, no larger than `maxPixel` on its long side, or
    /// what to say instead. Throws only when cancelled: a cancelled load is
    /// not a failure and leaves nothing behind.
    func result(for link: NoteImageLink, maxPixel: Int = NoteImageDecoder.blockPixels) async throws -> NoteImageResult {
        let name = link.name
        switch link.source {
        case .unreadable:
            return .problem(link.alt.isEmpty ? "Image" : link.alt)
        case let .remote(address):
            guard gate.allows(address) else { return .problem(link.heldMessage) }
        case let .vault(reference):
            // Asked for by no request: SVG and the rest are not stored as images.
            guard NoteImagePaths.isImagePath(reference.target) else { return .problem("Unsupported image: \(name)") }
        case .embedded:
            break
        }

        let key = "\(maxPixel)|\(link.source)" as NSString
        if let cached = cache.object(forKey: key) {
            return .image(cached)
        }

        let data: Data
        do {
            switch link.source {
            case let .vault(reference):
                guard let found = try await fetcher.vaultImage(reference, note: note) else {
                    return .problem("Image not found: \(name)")
                }
                data = found
            case let .remote(address):
                data = try await fetcher.remoteImage(address, gate: gate)
            case let .embedded(address):
                guard let inline = Self.data(fromDataURL: address) else {
                    return .problem(Self.cannotShow(link))
                }
                data = inline
            case .unreadable:
                return .problem(link.alt)
            }
        } catch NoteImageError.held {
            return .problem(link.heldMessage)
        } catch {
            if error is CancellationError || Task.isCancelled || APIError.isBenignCancellation(error) {
                throw CancellationError()
            }
            if case .remote = link.source {
                return .problem("Could not load the image from \(link.host)")
            }
            return .problem("Could not load \(name)")
        }

        try Task.checkCancellation()
        guard let image = await decode(data, maxPixel) else { return .problem(Self.cannotShow(link)) }
        try Task.checkCancellation()
        cache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4))
        return .image(image)
    }

    /// An image in a line of text. It cannot be resized after the fact, so it
    /// is made small here, and a problem becomes a picture of its own words:
    /// the text renderer drops an image it was given nothing for.
    func inlineImage(url: URL, label: String) async throws -> Image {
        let link = NoteImageLink(providerURL: url, label: label)
        let width = CGFloat(min(link.width ?? Self.inlineWidth, Self.inlineWidth))
        switch try await result(for: link, maxPixel: Int(width * 3)) {
        case let .image(image):
            guard let pixels = image.cgImage else { return Image(uiImage: image) }
            let scale = max(1, CGFloat(pixels.width) / width)
            return Image(uiImage: UIImage(cgImage: pixels, scale: scale, orientation: .up))
        case let .problem(message):
            return Self.picture(of: message)
        }
    }

    private static let inlineWidth = 240

    private static func cannotShow(_ link: NoteImageLink) -> String {
        switch link.source {
        case .vault: "This device cannot show \(link.name)"
        case .remote: "Could not load the image from \(link.host)"
        case .embedded, .unreadable: "This device cannot show \(link.alt.isEmpty ? "this image" : link.alt)"
        }
    }

    private static func picture(of message: String) -> Image {
        let text = Text(message)
            .font(.caption)
            .padding(.horizontal, 4)
        let renderer = ImageRenderer(content: text)
        renderer.scale = UITraitCollection.current.displayScale
        guard let image = renderer.uiImage else { return Image(systemName: "photo") }
        // A template: the renderer knows nothing of the theme, and the words
        // take the colour of the text they sit in.
        return Image(uiImage: image).renderingMode(.template)
    }

    /// The bytes of a base64 `data:` address.
    private static func data(fromDataURL address: String) -> Data? {
        guard let comma = address.firstIndex(of: ","),
              address[..<comma].lowercased().hasSuffix(";base64")
        else { return nil }
        return Data(base64Encoded: String(address[address.index(after: comma)...]), options: .ignoreUnknownCharacters)
    }
}

/// Decodes with ImageIO at the size the picture is shown, never at full size:
/// a phone photo decoded whole is tens of megabytes.
nonisolated enum NoteImageDecoder {
    /// The long side of an image that stands by itself, in pixels.
    static let blockPixels = 1600

    static func downsample(_ data: Data, maxPixel: Int) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixel, 1),
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: image, scale: 1, orientation: .up)
    }

    /// `downsample`, off the main actor.
    static func downsampled(_ data: Data, maxPixel: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            downsample(data, maxPixel: maxPixel)
        }.value
    }
}
