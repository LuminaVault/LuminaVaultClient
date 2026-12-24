// LuminaVaultClient/LuminaVaultClient/Utilities/Config.swift
import Foundation

nonisolated enum Config {
    /// HER-262 — `BackendMode` is the user-facing selection persisted by
    /// the Settings → Server Connection screen. Re-read on every access
    /// so flipping the mode hot-swaps the URL the next HTTP call uses.
    static var apiBaseURL: URL {
        BackendModeStore.current.defaultBaseURL
    }

    static var hostedAPIBaseURL: URL {
        URL(string: infoString("API_BASE_URL") ?? "https://api.luminavault.fyi")!
    }

    /// Provider client IDs are read from Info.plist keys so they can be
    /// injected per-environment via xcconfig / CI without committing real
    /// values to source. All return nil if unset — the corresponding sign-in
    /// service throws a user-visible "not configured" error in that case.
    static var appleServiceID: String? { infoString("APPLE_SERVICE_ID") }
    static var googleClientID: String? { infoString("GIDClientID") }
    static var googleReversedClientID: String? { infoString("GOOGLE_REVERSED_CLIENT_ID") }
    static var xClientID: String? { infoString("X_CLIENT_ID") }
    static var xRedirectURI: String? { infoString("X_REDIRECT_URI") }
    /// Shared keychain access group used by the share extension to read
    /// the host app's bearer access token. Must match both targets'
    /// `keychain-access-groups` entitlement.
    static var keychainAccessGroup: String? { infoString("KEYCHAIN_ACCESS_GROUP") }
    /// HER-216 — WebAuthn relying-party identifier. MUST match the `id`
    /// returned in the server's `rp` block (usually the apex domain — e.g.
    /// `luminavault.app`). Pair with an `associated-domains` entitlement
    /// of `webcredentials:<this-value>` for the OS to honour cross-device
    /// passkey sync via iCloud Keychain.
    static var webAuthnRelyingPartyID: String? { infoString("WEBAUTHN_RP_ID") }
    static var sentryDSN: String? { envString("SENTRY_DSN") ?? infoString("SENTRY_DSN") }
    static var sentryEnvironment: String? { envString("SENTRY_ENVIRONMENT") ?? infoString("SENTRY_ENVIRONMENT") }

    /// HER-185 — RevenueCat public SDK key. Layered: `REVENUECAT_PUBLIC_KEY`
    /// env var (Debug scheme override) → `LV_RC_API_KEY` Info.plist key
    /// (xcconfig-injected for TestFlight/Release). Returns nil when neither
    /// is set OR when the resolved value is empty; `BillingService` treats
    /// that as a soft failure and falls back to server-truth only.
    ///
    /// Empty string is treated as nil because xcconfig templates often
    /// expand to `""` for missing keys, and passing an empty key to
    /// `Purchases.configure` produces a runtime `Purchases.shared`
    /// `fatalError` on the next access.
    ///
    /// `REPLACE_WITH…` is rejected for the same reason. An unfilled sample
    /// placeholder is non-empty, so it passed the check above and configured
    /// the SDK with a junk key — which then failed the offering fetch and
    /// crashed release builds inside RevenueCatUI's `DebugErrorView`. Beta
    /// shipped that way (`Config.Beta.xcconfig`, build 85).
    static var revenueCatPublicKey: String? {
        let raw = envString("REVENUECAT_PUBLIC_KEY") ?? infoString("LV_RC_API_KEY")
        guard let raw, !raw.isEmpty, !raw.hasPrefix("REPLACE_WITH") else { return nil }
        return raw
    }

    /// HER-188 — App Review-required legal links surfaced from the
    /// Settings Subscription pane and (transitively) the paywall.
    /// Defaults point at production luminavault.fyi but can be overridden
    /// per-environment via Info.plist keys `LV_TERMS_URL` / `LV_PRIVACY_URL`.
    static var termsOfServiceURL: URL {
        URL(string: infoString("LV_TERMS_URL") ?? "https://luminavault.fyi/terms")!
    }

    static var privacyPolicyURL: URL {
        URL(string: infoString("LV_PRIVACY_URL") ?? "https://luminavault.fyi/privacy")!
    }

    /// HER-298 — brand + support links surfaced from Settings → About.
    static var websiteURL: URL {
        URL(string: infoString("LV_WEBSITE_URL") ?? "https://luminavault.fyi")!
    }

    static var supportEmail: String {
        infoString("LV_SUPPORT_EMAIL") ?? "fernando@facorreia.com"
    }

    /// Whether the service can send email. Production has no provider
    /// (`EMAIL_KIND` is `logging`), so nothing it "sends" arrives. Turn this on
    /// together with a provider: it brings back the email code, the password
    /// reset and team invitations.
    static let sendsEmail = false

    /// The same for text messages (`SMS_KIND`): brings back phone sign-in.
    static let sendsTexts = false

    /// Opens a message to support for someone who forgot their password.
    static var passwordHelpURL: URL? {
        URL(string: "mailto:\(supportEmail)?subject=Reset%20my%20LuminaVault%20password")
    }

    /// Invite to the LuminaVault channel of the Discord server, surfaced from
    /// Settings → About beside the support email.
    static var discordURL: URL {
        URL(string: infoString("LV_DISCORD_URL") ?? "https://discord.gg/q54PnEE97")!
    }

    /// Numeric App Store ID from the `AppStoreID` Info.plist key. Empty
    /// until the app has a listing, so nil for now.
    static var appStoreID: String? { infoString("AppStoreID") }

    /// "Write a review" deep link on the App Store listing. Nil while no
    /// App Store ID is configured; About then falls back to `requestReview`.
    static var appStoreWriteReviewURL: URL? {
        guard let appStoreID else { return nil }
        return URL(string: "https://apps.apple.com/app/id\(appStoreID)?action=write-review")
    }

    /// HER-298 — derived version string for the About pane. Reads
    /// `CFBundleShortVersionString` + `CFBundleVersion` directly from the
    /// app bundle so a single source updates every surface that shows the
    /// version. Falls back to "v0.0.0 (build 0)" when both keys are
    /// missing (only possible in unit-test bundles that ship without an
    /// Info.plist).
    static var appVersionString: String {
        let short = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
        return "v\(short) (build \(build))"
    }

    private static func infoString(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty,
              !value.hasPrefix("$("),
              !value.hasPrefix("REPLACE_WITH_") else { return nil }
        return value
    }

    private static func envString(_ key: String) -> String? {
        guard let value = ProcessInfo.processInfo.environment[key],
              !value.isEmpty else { return nil }
        return value
    }
}
