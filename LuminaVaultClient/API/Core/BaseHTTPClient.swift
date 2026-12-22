// LuminaVaultClient/LuminaVaultClient/API/Core/BaseHTTPClient.swift
import Foundation
import LuminaVaultShared
import OSLog
import PostHog

nonisolated private let log = Logger(subsystem: "com.luminavault", category: "http")

// (Per-endpoint encoders live on `Endpoint.encoder`. We intentionally do
// NOT use a shared `Encodable.encoded()` helper here so each call site
// can pick snake_case + ISO-8601 vs camelCase as it needs.)

final class BaseHTTPClient: Sendable {
    typealias TokenProvider = @Sendable () async -> String?
    typealias RefreshHandler = @Sendable () async throws -> String
    typealias AuthFailureHandler = @Sendable () async -> Void
    typealias VaultProvider = @Sendable () async -> UUID?
    /// HER-211 — fired on every 402 response, regardless of whether the
    /// call site catches `APIError.paymentRequired`. The throw still
    /// happens (so HER-188 `EntitlementGate` reactive handling keeps
    /// working). `AppState` wires this to a root-level paywall sheet so
    /// the user sees the paywall even when no in-tree gate wraps the
    /// failing call site.
    typealias PaymentRequiredHandler = @Sendable (
        _ paywallID: String?,
        _ requiredTier: UserTier?
    ) async -> Void
    /// Fired once per failed request — a non-2xx status or a 2xx whose body
    /// did not decode — after the failure is logged and before it is
    /// thrown. `AppState` wires this to a Sentry breadcrumb; the throw is
    /// unchanged so call sites keep their existing handling.
    typealias RequestFailureHandler = @Sendable (APIRequestFailure) async -> Void

    private let session: URLSession
    private var baseURL: URL { Config.apiBaseURL }
    private let tokenProvider: TokenProvider
    private let refreshHandler: RefreshHandler?
    private let onAuthFailure: AuthFailureHandler?
    private let onPaymentRequired: PaymentRequiredHandler?
    private let onRequestFailure: RequestFailureHandler?
    private let refreshCoordinator: TokenRefreshCoordinator?
    private let vaultProvider: VaultProvider

    init(
        // Audit I3 — default to the cert-pinned session so every app-side client pins
        // the managed host. Tests inject `.shared` explicitly (no pinning), unchanged.
        session: URLSession = .lvPinned,
        tokenProvider: @escaping TokenProvider = { nil },
        vaultProvider: @escaping VaultProvider = { nil },
        refreshHandler: RefreshHandler? = nil,
        onAuthFailure: AuthFailureHandler? = nil,
        onPaymentRequired: PaymentRequiredHandler? = nil,
        onRequestFailure: RequestFailureHandler? = nil,
        refreshCoordinator: TokenRefreshCoordinator? = nil
    ) {
        self.session = session
        self.tokenProvider = tokenProvider
        self.vaultProvider = vaultProvider
        self.refreshHandler = refreshHandler
        self.onAuthFailure = onAuthFailure
        self.onPaymentRequired = onPaymentRequired
        self.onRequestFailure = onRequestFailure
        // HER-237: a refresh handler without a coordinator would stampede
        // the auth server on concurrent 401s. Always provide one when
        // refresh is wired; share it across clients to keep single-flight
        // semantics process-wide.
        self.refreshCoordinator = refreshHandler != nil
            ? (refreshCoordinator ?? TokenRefreshCoordinator())
            : nil
    }

    /// The one place a failed request is recorded. `.error` so it survives
    /// in the unified log (the request/response lines above are `.debug`
    /// and are not persisted), then the app-level hook.
    private func report(_ failure: APIRequestFailure) async {
        log.error(
            "✗ \(failure.method, privacy: .public) \(failure.path, privacy: .public) status=\(failure.statusCode ?? 0) kind=\(failure.kind.rawValue, privacy: .public) \(failure.detail, privacy: .public)"
        )
        await onRequestFailure?(failure)
    }

    func execute<E: Endpoint>(_ endpoint: E) async throws -> E.Response {
        do {
            return try await executeOnce(endpoint)
        } catch APIError.unauthorized where shouldRetryAfterRefresh(endpoint: endpoint) {
            try await performRefreshOrSignOut()
            return try await executeOnce(endpoint)
        }
    }

    private func executeOnce<E: Endpoint>(_ endpoint: E) async throws -> E.Response {
        guard let url = URL(string: endpoint.path, relativeTo: baseURL) else {
            throw APIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = endpoint.method.rawValue
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        if endpoint.requiresAuth, let token = await tokenProvider() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if endpoint.requiresAuth, let vaultID = await vaultProvider() {
            req.setValue(vaultID.uuidString, forHTTPHeaderField: "X-Vault-ID")
        }
        // HER-39: when the endpoint carries an idempotency key, send it
        // so the server replays a cached response on retry instead of
        // re-executing the handler.
        if let key = endpoint.idempotencyKey {
            req.setValue(key.uuidString, forHTTPHeaderField: "Idempotency-Key")
        }
        // HER-330: extra caller headers (e.g. X-Admin-Token). Applied last so
        // they can't overwrite Authorization (which was set above).
        for (name, value) in endpoint.additionalHeaders {
            req.setValue(value, forHTTPHeaderField: name)
        }
        if let body = endpoint.body {
            do { req.httpBody = try endpoint.encoder.encode(AnyEncodable(body)) }
            catch { throw APIError.encodingFailed(error) }
        }

        log.debug("→ \(endpoint.method.rawValue) \(endpoint.path)")
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: req) }
        catch {
            if APIError.isBenignCancellation(error) { throw CancellationError() }
            throw APIError.transport(error)
        }

        if let http = response as? HTTPURLResponse {
            log.debug("← \(http.statusCode) \(endpoint.path)")
            if http.statusCode == 401 { throw APIError.unauthorized }
            if http.statusCode == 402 {
                // HER-188 — best-effort parse of `{ "paywall_id": "...",
                // "required_tier": "pro" }`. Bare 402 still produces a
                // typed error so EntitlementGate can present a paywall.
                let hints = try? JSONDecoder.hvDefault.decode(PaymentRequiredBody.self, from: data)
                // HER-211 — fire the universal interceptor BEFORE throwing.
                // AppState wires this to a root-level sheet; the throw
                // keeps HER-188's reactive EntitlementGate handlers working.
                // Skipped for passive loads, which surface the 402 in their
                // own error state rather than sliding a paywall over the
                // screen the user was already looking at.
                if endpoint.presentsPaywallOn402 {
                    await onPaymentRequired?(hints?.paywallID, hints?.requiredTier)
                }
                throw APIError.paymentRequired(paywallID: hints?.paywallID, requiredTier: hints?.requiredTier)
            }
            if http.statusCode == 429 {
                // HER-194 — daily-cap / rate-limit surface. Parse the
                // seconds form of `Retry-After`; ignore HTTP-date form
                // (no current server endpoint emits it).
                //
                // A structured body wins. `FreeLaneExhaustedError` answers a
                // free user's exhausted daily allowance with
                // `{"error":{"code":"free_lane_exhausted","cta":["upgrade","add_key"]}}`
                // and copy naming both ways out — and this branch used to
                // discard the body unread, so the UI rendered the generic
                // "You've hit today's limit. Try again later." and offered
                // neither. A plain rate limit carries no envelope and still
                // takes the old path.
                if StructuredAPIError.parse(from: data) != nil {
                    throw APIError.httpError(statusCode: 429, data: data)
                }
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                throw APIError.rateLimited(retryAfter: retryAfter)
            }
            guard (200..<300).contains(http.statusCode) else {
                await report(.httpStatus(
                    method: endpoint.method.rawValue,
                    path: endpoint.path,
                    statusCode: http.statusCode,
                    data: data
                ))
                throw APIError.httpError(statusCode: http.statusCode, data: data)
            }
        }
        // HER-214 — 204 No Content (and any 2xx with an empty body) is
        // valid for endpoints typed as `EmptyResponse`-style structs.
        // Substitute `{}` so the decoder round-trips an empty value
        // instead of throwing "Unexpected end of file".
        let payload = data.isEmpty ? Data("{}".utf8) : data
        do { return try endpoint.decoder.decode(E.Response.self, from: payload) }
        catch {
            await report(.decoding(
                method: endpoint.method.rawValue,
                path: endpoint.path,
                statusCode: (response as? HTTPURLResponse)?.statusCode,
                error: error
            ))
            throw APIError.decodingFailed(error)
        }
    }

    /// HER-34 — raw-body upload (HEIC/JPEG capture). Bypasses the
    /// Endpoint encoder pipeline because the request body is binary.
    /// Returns the raw response `Data` so the caller can decode the
    /// JSON envelope that the server emits.
    /// - Parameter presentsPaywallOn402: mirrors `Endpoint.presentsPaywallOn402`.
    ///   These byte paths take a raw path rather than an `Endpoint`, so the flag
    ///   has to be passed explicitly — they were firing the app-root paywall
    ///   unconditionally, which made the opt-out on the typed endpoints a
    ///   half-truth for anything uploading or downloading bytes.
    func uploadBytes(
        path: String,
        method: HTTPMethod = .post,
        body: Data,
        contentType: String,
        requiresAuth: Bool = true,
        idempotencyKey: UUID? = nil,
        extraHeaders: [String: String] = [:],
        presentsPaywallOn402: Bool = true
    ) async throws -> Data {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw APIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method.rawValue
        req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        if requiresAuth, let token = await tokenProvider() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if requiresAuth, let vaultID = await vaultProvider() {
            req.setValue(vaultID.uuidString, forHTTPHeaderField: "X-Vault-ID")
        }
        if let idempotencyKey {
            req.setValue(idempotencyKey.uuidString, forHTTPHeaderField: "Idempotency-Key")
        }
        for (k, v) in extraHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.httpBody = body

        log.debug("→ \(method.rawValue) \(path) [\(body.count)b upload]")
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: req) }
        catch {
            if APIError.isBenignCancellation(error) { throw CancellationError() }
            throw APIError.transport(error)
        }

        if let http = response as? HTTPURLResponse {
            log.debug("← \(http.statusCode) \(path) [upload]")
            if http.statusCode == 401 { throw APIError.unauthorized }
            if http.statusCode == 402 {
                // HER-188 — best-effort parse of `{ "paywall_id": "...",
                // "required_tier": "pro" }`. Bare 402 still produces a
                // typed error so EntitlementGate can present a paywall.
                let hints = try? JSONDecoder.hvDefault.decode(PaymentRequiredBody.self, from: data)
                // HER-211 — fire the universal interceptor BEFORE throwing.
                // AppState wires this to a root-level sheet; the throw
                // keeps HER-188's reactive EntitlementGate handlers working.
                if presentsPaywallOn402 {
                    await onPaymentRequired?(hints?.paywallID, hints?.requiredTier)
                }
                throw APIError.paymentRequired(paywallID: hints?.paywallID, requiredTier: hints?.requiredTier)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw APIError.httpError(statusCode: http.statusCode, data: data)
            }
        }
        return data
    }

    /// E7.4 — raw-body upload streamed from a file on disk, for a body too
    /// big to hold in memory (a Notion export, up to 200 MB). Same headers and
    /// status handling as `uploadBytes`.
    ///
    /// A 401 is thrown as `.unauthorized` and never retried: a refresh-and-
    /// resend would put the whole file on the wire twice.
    /// - Parameters:
    ///   - timeout: the request's idle timeout. A route that works for minutes
    ///     before its first response byte outlives the default 60 s.
    ///   - onProgress: the fraction of the body sent so far, 0...1, called off
    ///     the main actor. It reaches 1 when the upload is done and the wait
    ///     for the server's answer begins.
    func uploadFile(
        path: String,
        method: HTTPMethod = .post,
        fileURL: URL,
        contentType: String,
        timeout: TimeInterval? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Data {
        let req = try await uploadFileRequest(path: path, method: method, contentType: contentType, timeout: timeout)

        log.debug("→ \(method.rawValue) \(path) [file upload]")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.upload(
                for: req,
                fromFile: fileURL,
                delegate: onProgress.map(UploadProgressDelegate.init),
            )
        } catch {
            if APIError.isBenignCancellation(error) { throw CancellationError() }
            throw APIError.transport(error)
        }

        if let http = response as? HTTPURLResponse {
            log.debug("← \(http.statusCode) \(path) [file upload]")
            if http.statusCode == 401 { throw APIError.unauthorized }
            if http.statusCode == 402 {
                let hints = try? JSONDecoder.hvDefault.decode(PaymentRequiredBody.self, from: data)
                await onPaymentRequired?(hints?.paywallID, hints?.requiredTier)
                throw APIError.paymentRequired(paywallID: hints?.paywallID, requiredTier: hints?.requiredTier)
            }
            guard (200 ..< 300).contains(http.statusCode) else {
                throw APIError.httpError(statusCode: http.statusCode, data: data)
            }
        }
        return data
    }

    /// The request `uploadFile` sends, without its body. Separate so a test
    /// can read the timeout, which URLSession does not hand to a protocol stub
    /// reliably.
    func uploadFileRequest(
        path: String,
        method: HTTPMethod = .post,
        contentType: String,
        timeout: TimeInterval? = nil
    ) async throws -> URLRequest {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw APIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method.rawValue
        if let timeout { req.timeoutInterval = timeout }
        req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        if let token = await tokenProvider() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let vaultID = await vaultProvider() {
            req.setValue(vaultID.uuidString, forHTTPHeaderField: "X-Vault-ID")
        }
        return req
    }

    /// HER-105 — fetch raw bytes (vault file read). Bypasses the Endpoint
    /// decoder pipeline because the response body is binary, not JSON.
    /// Returns the raw `Data` plus the response's `Content-Type` so the
    /// Markdown reader can short-circuit MIME sniffing.
    func fetchBytes(
        path: String,
        method: HTTPMethod = .get,
        requiresAuth: Bool = true,
        presentsPaywallOn402: Bool = true,
        expectsNotFound: Bool = false
    ) async throws -> (Data, String) {
        do {
            return try await fetchBytesOnce(
                path: path, method: method, requiresAuth: requiresAuth,
                presentsPaywallOn402: presentsPaywallOn402, expectsNotFound: expectsNotFound
            )
        } catch APIError.unauthorized where requiresAuth && refreshHandler != nil {
            try await performRefreshOrSignOut()
            return try await fetchBytesOnce(
                path: path, method: method, requiresAuth: requiresAuth,
                presentsPaywallOn402: presentsPaywallOn402, expectsNotFound: expectsNotFound
            )
        }
    }

    private func fetchBytesOnce(
        path: String,
        method: HTTPMethod,
        requiresAuth: Bool,
        presentsPaywallOn402: Bool,
        expectsNotFound: Bool
    ) async throws -> (Data, String) {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw APIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method.rawValue
        if requiresAuth, let token = await tokenProvider() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if requiresAuth, let vaultID = await vaultProvider() {
            req.setValue(vaultID.uuidString, forHTTPHeaderField: "X-Vault-ID")
        }

        log.debug("→ \(method.rawValue) \(path) [bytes]")
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: req) }
        catch {
            if APIError.isBenignCancellation(error) { throw CancellationError() }
            throw APIError.transport(error)
        }

        var contentType = "application/octet-stream"
        if let http = response as? HTTPURLResponse {
            log.debug("← \(http.statusCode) \(path) [bytes]")
            if http.statusCode == 401 { throw APIError.unauthorized }
            if http.statusCode == 402 {
                // HER-188 — best-effort parse of `{ "paywall_id": "...",
                // "required_tier": "pro" }`. Bare 402 still produces a
                // typed error so EntitlementGate can present a paywall.
                let hints = try? JSONDecoder.hvDefault.decode(PaymentRequiredBody.self, from: data)
                // HER-211 — fire the universal interceptor BEFORE throwing.
                // AppState wires this to a root-level sheet; the throw
                // keeps HER-188's reactive EntitlementGate handlers working.
                if presentsPaywallOn402 {
                    await onPaymentRequired?(hints?.paywallID, hints?.requiredTier)
                }
                throw APIError.paymentRequired(paywallID: hints?.paywallID, requiredTier: hints?.requiredTier)
            }
            // A rate limit says how long to wait, and a caller loading many
            // files (a note's images) waits and tries again. The server's plain
            // limit is `{"error":{"message":"rate limit exceeded"}}` with a
            // `Retry-After` header; only a body with a code of its own (an
            // exhausted allowance, say) keeps its shape for the caller to read.
            if http.statusCode == 429 {
                let structured = StructuredAPIError.parse(from: data)
                if structured?.code.isEmpty ?? true {
                    let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                        ?? structured?.retryAfterSeconds.map(TimeInterval.init)
                    throw APIError.rateLimited(retryAfter: retryAfter)
                }
            }
            guard (200..<300).contains(http.statusCode) else {
                // A caller looking for a file in more than one place (a
                // note's image) expects a 404. It is not a failure, and the
                // report would write a vault path into the crash breadcrumbs
                // for every miss.
                if http.statusCode == 404, expectsNotFound {
                    throw APIError.httpError(statusCode: 404, data: data)
                }
                await report(.httpStatus(method: method.rawValue, path: path, statusCode: http.statusCode, data: data))
                throw APIError.httpError(statusCode: http.statusCode, data: data)
            }
            if let ct = http.value(forHTTPHeaderField: "Content-Type") {
                contentType = ct
            }
        }
        return (data, contentType)
    }

    /// HER-269 — Server-Sent Events transport. Returns an
    /// `AsyncThrowingStream` of `Event` values, one per SSE `data:` frame.
    /// The underlying URLSession task is cancelled when the consumer
    /// stops iterating (via `continuation.onTermination`), which lets
    /// SwiftUI `.task { }` modifiers tear down mid-stream when the view
    /// disappears.
    ///
    /// 401 handling: the response status is checked before the byte loop
    /// starts. On 401 the stream throws `APIError.unauthorized`; use
    /// `executeStreamWithRefresh` for the variant that retries once after
    /// a single-flight token refresh. Mid-stream 401s cannot be
    /// transparently retried (bytes already delivered) and propagate to
    /// the consumer unchanged.
    func executeStream<E: StreamingEndpoint>(_ endpoint: E) -> AsyncThrowingStream<E.Event, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task { [self, session, baseURL, tokenProvider, vaultProvider] in
                do {
                    let request = try await Self.buildStreamRequest(
                        endpoint: endpoint,
                        baseURL: baseURL,
                        tokenProvider: tokenProvider,
                        vaultProvider: vaultProvider,
                    )
                    log.debug("→ \(endpoint.method.rawValue) \(endpoint.path) [stream]")
                    let (bytes, response) = try await session.bytes(for: request)
                    if let http = response as? HTTPURLResponse {
                        log.debug("← \(http.statusCode) \(endpoint.path) [stream]")
                        if http.statusCode == 401 { throw APIError.unauthorized }
                        // Mirror the buffered path. This used to map only
                        // 401, so a paywall or a daily cap on the
                        // memory-grounded chat stream surfaced as
                        // "Server error (402)." / "Server error (429)."
                        // while the identical status on a normal request
                        // read correctly.
                        if http.statusCode == 402 {
                            var trailing = Data()
                            for try await byte in bytes { trailing.append(byte) }
                            let hints = try? JSONDecoder.hvDefault.decode(PaymentRequiredBody.self, from: trailing)
                            if endpoint.presentsPaywallOn402 {
                                await onPaymentRequired?(hints?.paywallID, hints?.requiredTier)
                            }
                            throw APIError.paymentRequired(
                                paywallID: hints?.paywallID,
                                requiredTier: hints?.requiredTier
                            )
                        }
                        if http.statusCode == 429 {
                            // Same as the buffered path: drain first, because
                            // the free-lane envelope and its CTAs are in the
                            // body. Chat streams, so without this the one
                            // surface that most needs "Upgrade / add a key"
                            // was the one guaranteed never to see it.
                            var trailing = Data()
                            for try await byte in bytes { trailing.append(byte) }
                            if StructuredAPIError.parse(from: trailing) != nil {
                                throw APIError.httpError(statusCode: 429, data: trailing)
                            }
                            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                            throw APIError.rateLimited(retryAfter: retryAfter)
                        }
                        guard (200..<300).contains(http.statusCode) else {
                            var trailing = Data()
                            for try await byte in bytes { trailing.append(byte) }
                            await report(.httpStatus(
                                method: endpoint.method.rawValue,
                                path: endpoint.path,
                                statusCode: http.statusCode,
                                data: trailing
                            ))
                            throw APIError.httpError(statusCode: http.statusCode, data: trailing)
                        }
                    }

                    var parser = SSEFrameParser()

                    // Decode one frame and forward it. Wraps the decoder
                    // error so consumers see a typed `APIError`.
                    func emit(_ data: Data) async throws {
                        let event: E.Event
                        do { event = try endpoint.decoder.decode(E.Event.self, from: data) }
                        catch {
                            await report(.decoding(
                                method: endpoint.method.rawValue,
                                path: endpoint.path,
                                statusCode: (response as? HTTPURLResponse)?.statusCode,
                                error: error
                            ))
                            throw APIError.decodingFailed(error)
                        }
                        continuation.yield(event)
                    }

                    // Frame the SSE stream at the byte level. We deliberately
                    // do NOT use `bytes.lines`: `AsyncLineSequence` drops the
                    // blank lines that delimit SSE frames, which made the
                    // parser concatenate the whole stream into one buffer and
                    // fail to decode ("Unexpected character '{' after
                    // top-level value").
                    for try await byte in bytes {
                        if Task.isCancelled { break }
                        for outcome in parser.feed(bytes: CollectionOfOne(byte)) {
                            switch outcome {
                            case .pending: continue
                            case .event(let data): try await emit(data)
                            case .done: continuation.finish(); return
                            }
                        }
                    }
                    // Drain trailing partial line + buffered frame.
                    for outcome in parser.finishBytes() {
                        switch outcome {
                        case .pending: continue
                        case .event(let data): try await emit(data)
                        case .done: continuation.finish(); return
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    // A TLS pin rejection reaches here as a bare
                    // `URLError.cancelled`. Promote it so the consumer gets a
                    // real message instead of silently treating it as teardown.
                    if APIError.isTLSPinningFailure(error) {
                        continuation.finish(throwing: APIError.transport(error))
                        return
                    }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Same as `executeStream` but transparently retries once after a
    /// single-flight token refresh if the first connect attempt returns
    /// 401. Mid-stream 401s still propagate unchanged.
    func executeStreamWithRefresh<E: StreamingEndpoint>(_ endpoint: E) -> AsyncThrowingStream<E.Event, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                guard let self else { continuation.finish(); return }
                var didRefresh = false
                while !Task.isCancelled {
                    do {
                        for try await event in self.executeStream(endpoint) {
                            continuation.yield(event)
                        }
                        continuation.finish()
                        return
                    } catch APIError.unauthorized where !didRefresh && self.shouldRetryAfterRefresh(streamEndpoint: endpoint) {
                        didRefresh = true
                        do { try await self.performRefreshOrSignOut() }
                        catch { continuation.finish(throwing: error); return }
                        continue
                    } catch {
                        continuation.finish(throwing: error)
                        return
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func buildStreamRequest<E: StreamingEndpoint>(
        endpoint: E,
        baseURL: URL,
        tokenProvider: TokenProvider,
        vaultProvider: VaultProvider,
    ) async throws -> URLRequest {
        guard let url = URL(string: endpoint.path, relativeTo: baseURL) else {
            throw APIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = endpoint.method.rawValue
        // SSE streams (LLM token streams) can be slow to emit their first
        // byte; raise the per-request timeout above the URLSession default
        // so a cold managed brain doesn't trip `URLError.timedOut`.
        req.timeoutInterval = endpoint.streamTimeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if endpoint.requiresAuth, let token = await tokenProvider() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if endpoint.requiresAuth, let vaultID = await vaultProvider() {
            req.setValue(vaultID.uuidString, forHTTPHeaderField: "X-Vault-ID")
        }
        // HER-330: extra caller headers (e.g. X-Admin-Token) for streams.
        for (name, value) in endpoint.additionalHeaders {
            req.setValue(value, forHTTPHeaderField: name)
        }
        if let body = endpoint.body {
            do { req.httpBody = try endpoint.encoder.encode(AnyEncodable(body)) }
            catch { throw APIError.encodingFailed(error) }
        }
        return req
    }

    private func shouldRetryAfterRefresh<E: Endpoint>(endpoint: E) -> Bool {
        guard refreshHandler != nil, !endpoint.skipsAuthRefresh else { return false }
        return true
    }

    private func shouldRetryAfterRefresh<E: StreamingEndpoint>(streamEndpoint: E) -> Bool {
        guard refreshHandler != nil, streamEndpoint.requiresAuth else { return false }
        return true
    }

    private func performRefreshOrSignOut() async throws {
        guard let coordinator = refreshCoordinator, let refreshHandler else {
            throw APIError.unauthorized
        }
        do {
            _ = try await coordinator.refresh(using: refreshHandler)
            PostHogSDK.shared.capture("auth_token_refresh_success")
        } catch {
            PostHogSDK.shared.capture("auth_token_refresh_failure")
            await onAuthFailure?()
            throw APIError.unauthorized
        }
    }
}

/// Per-task delegate that reports how much of an upload body has been sent.
/// It implements nothing else, so TLS challenges still go to the session's
/// own (pinning) delegate.
nonisolated private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate {
    private let onProgress: @Sendable (Double) -> Void

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        didSendBodyData _: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        onProgress(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }
}
