// LuminaVaultClient/LuminaVaultClient/Features/Settings/Providers/ProviderID+Offered.swift
//
// Which providers a user can bring a key for. The server can talk to every
// `ProviderID`; these are the ones we support.

import LuminaVaultShared

extension ProviderID {
    static let offered: [ProviderID] = [.anthropic, .openai, .gemini]

    /// The choices for a picker or list: the offered ones, plus any the user
    /// already saved. Leaving a saved one out would give a `Picker` a
    /// selection with no tag, and hide a stored key from the person it belongs to.
    static func choices(keeping saved: Set<ProviderID> = []) -> [ProviderID] {
        offered + allCases.filter { saved.contains($0) && !offered.contains($0) }
    }
}
