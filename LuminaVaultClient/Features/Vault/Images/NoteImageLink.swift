// One image in a note, worked out from what the note says.
//
// MarkdownUI hands an image provider a URL and nothing else, so everything the
// reader needs (which file, the width, the text to show in its place) travels
// in a URL of our own scheme, the way wikilinks do. The rules for telling a
// vault image from one on another site are the web app's
// (`src/lib/vault/note-markdown.ts`, `markImage`).

import Foundation

nonisolated struct NoteImageLink: Hashable {
    enum Source: Hashable {
        /// A file in the vault. It needs the signed-in client.
        case vault(NoteImageReference)
        /// A picture on another site, as an https address. Loading it tells
        /// that site the note was opened, so it waits for the reader to ask.
        case remote(String)
        /// A `data:` image: already in the note, nothing to fetch.
        case embedded(String)
        /// Nothing this app loads (`file:`, `javascript:`, an empty address).
        case unreadable
    }

    static let scheme = "luminavault-image"

    var source: Source
    var width: Int?
    var alt: String

    // MARK: - Reading a note

    /// What an image written as `![alt](src)` or `<img src>` is.
    static func classify(src rawSrc: String, alt rawAlt: String, width: Int? = nil) -> NoteImageLink {
        let src = rawSrc.trimmingCharacters(in: .whitespacesAndNewlines)
        let (alt, altWidth) = splitSize(rawAlt)
        let width = altWidth ?? width.flatMap { (1 ... 9999).contains($0) ? $0 : nil }

        let source: Source
        if src.range(of: dataImage, options: [.regularExpression, .caseInsensitive]) != nil {
            source = .embedded(src)
        } else if let prefix = src.range(of: "^(?:https?:)?//", options: [.regularExpression, .caseInsensitive]) {
            // https only: App Transport Security refuses an http picture.
            let address = "https://" + src[prefix.upperBound...]
            if let url = URL(string: address), url.host?.isEmpty == false {
                source = .remote(url.absoluteString)
            } else {
                source = .unreadable
            }
        } else if !src.isEmpty,
                  src.range(of: "^[a-z][a-z0-9+.-]*:", options: [.regularExpression, .caseInsensitive]) == nil
        {
            let path = src.prefix { $0 != "?" && $0 != "#" }
            source = .vault(NoteImageReference(target: path.removingPercentEncoding ?? String(path), embed: false))
        } else {
            source = .unreadable
        }
        return NoteImageLink(source: source, width: width, alt: alt)
    }

    /// What Obsidian's `![[photo.png]]` or `![[photo.png|300]]` is. `label` is
    /// the text after the bar: a size, or the text to show.
    static func embed(target: String, label: String) -> NoteImageLink {
        let isSize = label.range(of: sizePattern, options: .regularExpression) != nil
        let written = label.isEmpty || isSize ? NoteImagePaths.name(of: target) + "|" + label : label
        let (alt, width) = splitSize(written)
        return NoteImageLink(
            source: .vault(NoteImageReference(target: target, embed: true)),
            width: width,
            alt: alt,
        )
    }

    /// `photo|300` → the text and the width; Obsidian writes sizes this way.
    static func splitSize(_ alt: String) -> (alt: String, width: Int?) {
        guard let bar = alt.lastIndex(of: "|") else { return (alt, nil) }
        let before = String(alt[..<bar])
        let size = alt[alt.index(after: bar)...].trimmingCharacters(in: .whitespaces)
        if size.isEmpty {
            return (before, nil)
        }
        guard size.range(of: sizePattern, options: .regularExpression) != nil,
              let width = Int(size.prefix { $0 != "x" }), width > 0
        else { return (alt, nil) }
        return (before, width)
    }

    // MARK: - The URL a provider is given

    /// The link as a URL of our scheme, or nil for a kind that has none.
    var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        var items: [URLQueryItem]
        switch source {
        case let .vault(reference):
            components.host = "vault"
            items = [URLQueryItem(name: "src", value: reference.target)]
            if reference.embed {
                items.append(URLQueryItem(name: "embed", value: "1"))
            }
        case let .remote(address):
            components.host = "remote"
            items = [URLQueryItem(name: "src", value: address)]
        case .embedded, .unreadable:
            return nil
        }
        if let width {
            items.append(URLQueryItem(name: "w", value: String(width)))
        }
        items.append(URLQueryItem(name: "alt", value: alt))
        components.queryItems = items
        return components.url
    }

    /// The link a provider was asked for. A URL of our scheme is read back;
    /// any other is an image the note's text was not rewritten for (a
    /// reference-style image, say) and goes through the same rules, so nothing
    /// reaches the network by a side door.
    init(providerURL url: URL?, label: String) {
        guard let url else {
            self.init(source: .unreadable, width: nil, alt: label)
            return
        }
        guard url.scheme?.lowercased() == Self.scheme else {
            self = Self.classify(src: url.relativeString, alt: label)
            return
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }
        let alt = value("alt") ?? label
        let width = value("w").flatMap(Int.init).flatMap { (1 ... 9999).contains($0) ? $0 : nil }
        guard let src = value("src"), !src.isEmpty else {
            self.init(source: .unreadable, width: nil, alt: alt)
            return
        }
        switch url.host {
        case "vault":
            let reference = NoteImageReference(target: src, embed: value("embed") == "1")
            self.init(source: .vault(reference), width: width, alt: alt)
        case "remote":
            // Through the rules again: a note can spell out a URL of our
            // scheme by hand, and its address is no more trusted than any other.
            if case let .remote(address) = Self.classify(src: src, alt: "").source {
                self.init(source: .remote(address), width: width, alt: alt)
            } else {
                self.init(source: .unreadable, width: nil, alt: alt)
            }
        default:
            self.init(source: .unreadable, width: nil, alt: alt)
        }
    }

    init(source: Source, width: Int?, alt: String) {
        self.source = source
        self.width = width
        self.alt = alt
    }

    // MARK: - What to say in its place

    /// The file name, for a vault image.
    var name: String {
        if case let .vault(reference) = source {
            return NoteImagePaths.name(of: reference.target)
        }
        return alt
    }

    /// The other site, for a remote image.
    var host: String {
        if case let .remote(address) = source, let host = URL(string: address)?.host {
            return host
        }
        return "another site"
    }

    /// Shown where a remote image is, until the reader asks for it.
    var heldMessage: String {
        alt.isEmpty ? "Image from \(host)" : alt
    }

    private static let sizePattern = #"^\d{1,4}(?:x\d{1,4})?$"#
    private static let dataImage = #"^data:image/(?:png|jpe?g|gif|webp|avif|svg\+xml)[;,]"#
}
