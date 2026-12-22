// LuminaVaultClient/LuminaVaultClient/Services/CalendarConnectService.swift
//
// HER-340 — drives the Google Calendar connect handoff. The server returns a
// Google consent URL; we open it in ASWebAuthenticationSession. Google
// redirects to the server's HTTPS callback (handled server-side), which then
// 303-redirects to `luminavault://oauth/google-calendar?status=ok|error`.
// ASWebAuthenticationSession intercepts that `luminavault://` scheme and
// returns the URL, which we parse for the outcome.

import AuthenticationServices
import Foundation

enum CalendarConnectError: LocalizedError {
    case cancelled
    case declined(String?)
    case badRedirect
    case session(Error)

    /// The server's reason when another Google account was picked than the one
    /// already in use. Calendar, Gmail and Drive share a single grant.
    static let accountMismatch = "account_mismatch"

    var errorDescription: String? {
        switch self {
        case .cancelled: return nil
        case .declined(Self.accountMismatch):
            // Calendar and Gmail; the Drive backup has its own words for it.
            return "Lumina uses one Google account, and Google Drive backup is using a different one. "
                + "Choose the same account, or disconnect Google Drive in Settings, Privacy & Data first."
        case .declined(let reason):
            return reason.map { "Google declined the connection (\($0))." }
                ?? "Google declined the connection."
        case .badRedirect: return "Google returned an unexpected response. Please try again."
        case .session(let err): return err.localizedDescription
        }
    }
}

@MainActor
final class CalendarConnectService: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let callbackScheme = "luminavault"

    private var anchor: ASPresentationAnchor?

    /// Open `authorizeURL` and await the app-scheme callback. Returns on
    /// `status=ok`; throws `CalendarConnectError` otherwise.
    func run(authorizeURL: URL, presentationAnchor: ASPresentationAnchor) async throws {
        anchor = presentationAnchor
        let callback: URL = try await withCheckedThrowingContinuation { cont in
            let session = ASWebAuthenticationSession(
                url: authorizeURL,
                callbackURLScheme: Self.callbackScheme,
            ) { url, error in
                if let error {
                    let ns = error as NSError
                    if ns.domain == ASWebAuthenticationSessionError.errorDomain,
                       ns.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                        cont.resume(throwing: CalendarConnectError.cancelled)
                    } else {
                        cont.resume(throwing: CalendarConnectError.session(error))
                    }
                    return
                }
                guard let url else {
                    cont.resume(throwing: CalendarConnectError.badRedirect)
                    return
                }
                cont.resume(returning: url)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            session.start()
        }
        try Self.checkCallback(callback)
    }

    /// Returns when the callback says `status=ok`; throws what it says otherwise.
    static func checkCallback(_ callback: URL) throws {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems
        let status = items?.first { $0.name == "status" }?.value
        switch status {
        case "ok":
            return
        case "error":
            let reason = items?.first { $0.name == "reason" }?.value
            throw CalendarConnectError.declined(reason)
        default:
            throw CalendarConnectError.badRedirect
        }
    }

    nonisolated func presentationAnchor(for _: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { anchor ?? ASPresentationAnchor() }
    }
}
