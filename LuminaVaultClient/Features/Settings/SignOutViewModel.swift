// LuminaVaultClient/LuminaVaultClient/Features/Settings/SignOutViewModel.swift
//
// Settings → Sign out: asks once, says what would be lost, then clears what this
// device holds for the account and ends the session.

import Foundation
import Observation

@Observable
@MainActor
final class SignOutViewModel {
    var isAsking = false
    private(set) var waitingCaptures = 0

    private let queue: CaptureQueueProtocol?
    private let account: CaptureAccount
    private let signOut: () async -> Void

    init(queue: CaptureQueueProtocol?, account: CaptureAccount, signOut: @escaping () async -> Void) {
        self.queue = queue
        self.account = account
        self.signOut = signOut
    }

    var message: String {
        switch waitingCaptures {
        case 0: "Your vault stays on the server. Sign in again to see it."
        case 1: "1 capture has not been uploaded yet and will be deleted from this device."
        default: "\(waitingCaptures) captures have not been uploaded yet and will be deleted from this device."
        }
    }

    func ask() async {
        waitingCaptures = await (try? queue?.count()) ?? 0
        isAsking = true
    }

    func confirm() async {
        await LocalAccountData.clear(queue: queue, account: account)
        await signOut()
    }
}

/// What this device keeps for an account that `AppState.signOut()` leaves alone.
/// That one also runs when a session expires, where the same person signs back
/// in and expects their waiting captures. Leaving on purpose is different.
@MainActor
enum LocalAccountData {
    static func clear(
        queue: CaptureQueueProtocol?, account: CaptureAccount, defaults: UserDefaults = .standard
    ) async {
        try? await queue?.deleteAll()
        for share in SharedShareQueue.loadAll() where share.accountID == nil || share.accountID == account.owner {
            try? SharedShareQueue.remove(id: share.id)
        }
        account.remember(nil)
        // Consent to AI providers is personal, but stored per device.
        defaults.removeObject(forKey: AIDataConsent.storageKey)
    }
}
