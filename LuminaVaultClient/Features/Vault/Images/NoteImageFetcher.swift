// Gets the bytes of a note's images: vault files through the signed-in
// client, pictures on other sites through a session that knows nothing about
// the user. The lookup order is the web reader's (`note-images.ts`).

import Foundation
import LuminaVaultShared

nonisolated enum NoteImageError: Error, Equatable {
    /// An image on another site the reader has not asked for. No request was made.
    case held
    /// The other site answered with something that is not a usable image.
    case badResponse
}

final class NoteImageFetcher {
    // Each is spelled `@MainActor`: the tests are built in another language
    // mode, where an async function type with no isolation written is a
    // different type and does not link.

    /// The bytes of the vault file at a path.
    typealias Read = @MainActor (String) async throws -> Data
    /// The vault files whose path contains the text.
    typealias List = @MainActor (String) async throws -> [VaultFileDTO]
    /// The bytes at an address on another site.
    typealias Remote = @MainActor (URL) async throws -> Data
    typealias Sleep = @MainActor (TimeInterval) async throws -> Void

    /// How often a busy server is waited for before giving up.
    static let maxWaits = 3

    private let read: Read
    private let list: List
    private let remote: Remote
    private let sleep: Sleep

    init(
        read: @escaping Read,
        list: @escaping List,
        remote: @escaping Remote = { try await RemoteImageFetch.data(from: $0) },
        sleep: @escaping Sleep = { try await Task.sleep(for: .seconds($0)) },
    ) {
        self.read = read
        self.list = list
        self.remote = remote
        self.sleep = sleep
    }

    /// The bytes of the image a note refers to, or nil when the vault has none.
    func vaultImage(_ reference: NoteImageReference, note: NotePlace) async throws -> Data? {
        let tried = NoteImagePaths.directPaths(reference, note: note)
        for path in tried {
            do {
                return try await patiently { try await read(path) }
            } catch where Self.isNotFound(error) {
                continue
            }
        }
        guard let name = NoteImagePaths.searchName(reference.target) else { return nil }
        // The slash keeps `my-photo.png` from filling the page for `photo.png`.
        let files = try await patiently { try await list("/" + name) }
        // That slash also hides a file at the vault's root, so it is asked for by name.
        let path = NoteImagePaths.closestNamed(files, name: name, note: note)?.path ?? name
        if tried.contains(path) {
            return nil
        }
        do {
            return try await patiently { try await read(path) }
        } catch where Self.isNotFound(error) {
            return nil
        }
    }

    /// The bytes of an image on another site, if the reader asked for it.
    /// Refused before any request otherwise.
    func remoteImage(_ address: String, gate: RemoteImageGate) async throws -> Data {
        guard gate.allows(address), let url = URL(string: address), url.scheme == "https" else {
            throw NoteImageError.held
        }
        return try await remote(url)
    }

    /// `load`, waiting when the server says there were too many requests: a
    /// note can hold more images than it serves in one go. A cancelled wait
    /// throws `CancellationError` and asks for nothing more.
    func patiently<Value>(_ load: @MainActor () async throws -> Value) async throws -> Value {
        var waits = 0
        while true {
            do {
                return try await load()
            } catch {
                guard let limit = Self.rateLimit(error), waits < Self.maxWaits else { throw error }
                waits += 1
                try Task.checkCancellation()
                try await sleep(min(max(limit.retryAfter ?? 20, 1), 60))
                try Task.checkCancellation()
            }
        }
    }

    private static func isNotFound(_ error: any Error) -> Bool {
        if case APIError.httpError(statusCode: 404, data: _) = error {
            return true
        }
        return false
    }

    private struct RateLimit {
        /// The wait the server asked for, in seconds.
        var retryAfter: TimeInterval?
    }

    /// Non-nil for "too many requests" that waiting can cure. The byte routes
    /// used to report a 429 as a plain HTTP error, so that shape counts too,
    /// unless it names a code: that is an allowance used up, which no wait of
    /// a minute brings back.
    private static func rateLimit(_ error: any Error) -> RateLimit? {
        switch error {
        case let APIError.rateLimited(retryAfter):
            return RateLimit(retryAfter: retryAfter)
        case let APIError.httpError(statusCode: 429, data: data):
            let structured = StructuredAPIError.parse(from: data)
            if let structured, !structured.code.isEmpty {
                return nil
            }
            return RateLimit(retryAfter: structured?.retryAfterSeconds.map(TimeInterval.init))
        default:
            return nil
        }
    }
}

/// Loads a picture from another site. Not the app's client: that one sends the
/// user's token and vault. This session keeps no cookies and no cache, and a
/// request carries nothing that says where the picture is shown.
nonisolated enum RemoteImageFetch {
    static let maxBytes = 20 * 1024 * 1024

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        // A site that sends a byte now and then would otherwise hold one of
        // the few loads that run at a time for as long as it liked.
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration)
    }()

    static func data(from url: URL) async throws -> Data {
        try await data(from: url, session: session, maxBytes: maxBytes)
    }

    /// The picture at `url`, given up as soon as it is known not to be one
    /// this app will show: something else by its own word, or larger than
    /// `maxBytes`, by its own word or by count as it arrives. Nothing past
    /// the limit is received.
    ///
    /// `@concurrent`: the bytes are counted one at a time, which is not work
    /// for the main actor its caller runs on.
    @concurrent
    static func data(from url: URL, session: URLSession, maxBytes: Int) async throws -> Data {
        guard url.scheme == "https" else { throw NoteImageError.badResponse }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
              mayBeImage(http.value(forHTTPHeaderField: "Content-Type")),
              http.expectedContentLength <= Int64(maxBytes)
        else {
            bytes.task.cancel()
            throw NoteImageError.badResponse
        }
        var data = Data()
        if http.expectedContentLength > 0 {
            data.reserveCapacity(Int(http.expectedContentLength))
        }
        for try await byte in bytes {
            guard data.count < maxBytes else {
                bytes.task.cancel()
                throw NoteImageError.badResponse
            }
            data.append(byte)
        }
        return data
    }

    /// False when the site says it sent something else, such as an error page.
    /// File stores often name no type, or only "bytes"; the decoder then
    /// decides whether it is a picture.
    static func mayBeImage(_ contentType: String?) -> Bool {
        let type = (contentType ?? "").prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased()
        return type.hasPrefix("image/") || ["", "application/octet-stream", "binary/octet-stream"].contains(type)
    }
}
