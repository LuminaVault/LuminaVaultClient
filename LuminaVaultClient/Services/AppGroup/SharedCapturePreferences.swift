// LuminaVaultClient/LuminaVaultClient/Services/AppGroup/SharedCapturePreferences.swift
//
// Small App Group UserDefaults bridge for values the share extension and
// host app both need. Keep it Foundation-only so it can compile into the
// extension target.

import Foundation

enum SharedCapturePreferences {
    private static let lastShareSpaceIDKey = "lv.share.lastSpaceID"

    static var lastShareSpaceID: UUID? {
        get {
            guard let raw = defaults?.string(forKey: lastShareSpaceIDKey) else { return nil }
            return UUID(uuidString: raw)
        }
        set {
            guard let defaults else { return }
            if let newValue {
                defaults.set(newValue.uuidString, forKey: lastShareSpaceIDKey)
            } else {
                defaults.removeObject(forKey: lastShareSpaceIDKey)
            }
        }
    }

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: SharedAppGroup.identifier)
    }
}

/// Whose a capture is. The app, its Siri intents and the share extension all
/// queue captures, so all three ask here.
nonisolated struct CaptureAccount: Sendable {
    /// The account signed in right now, or nil. Only this one's captures are
    /// sent or shown.
    let current: @Sendable () -> UUID?
    /// The account that last signed in on this device. It outlives an expired
    /// session, and ends when the user signs out.
    let last: @Sendable () -> UUID?
    let remember: @Sendable (UUID?) -> Void

    /// Who a capture made now belongs to. The session cannot be read while the
    /// device is locked, and is gone once it expires.
    var owner: UUID? { current() ?? last() }

    struct SignedOut: LocalizedError {
        var errorDescription: String? { "Open LuminaVault and sign in first." }
    }

    private static let lastKey = "lv.capture.lastAccount"

    static func live(token: @escaping @Sendable () -> String?) -> CaptureAccount {
        let last: @Sendable () -> UUID? = { defaults?.string(forKey: lastKey).flatMap(UUID.init(uuidString:)) }
        return CaptureAccount(
            // A token this cannot read is still someone's session, and they
            // were remembered when it began.
            current: { token().flatMap { accountID(inToken: $0) ?? last() } },
            last: last,
            remember: { defaults?.set($0?.uuidString, forKey: lastKey) },
        )
    }

    private static var defaults: UserDefaults? { UserDefaults(suiteName: SharedAppGroup.identifier) }

    /// The `sub` of an access token. Reading it from the token itself keeps
    /// the account and the credential from ever disagreeing, also offline.
    /// The signature is the server's to check.
    static func accountID(inToken token: String) -> UUID? {
        struct Claims: Decodable { let sub: String }
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONDecoder().decode(Claims.self, from: data)
        else { return nil }
        return UUID(uuidString: claims.sub)
    }
}
