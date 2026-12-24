// LuminaVaultClient/LuminaVaultClient/Features/Community/CommunityModerationGate.swift
//
// The server takes a report or a block only from someone with a community
// profile. Without one, the profile sheet comes first and what the member asked
// for continues once it is saved.

import Foundation
import LuminaVaultShared

nonisolated enum CommunityModerationAction: Identifiable {
    case report(CommunityPostDTO)
    case block(CommunityPostDTO)

    var id: String {
        switch self {
        case let .report(post): "report-\(post.id)"
        case let .block(post): "block-\(post.id)"
        }
    }
}

nonisolated struct CommunityModerationGate {
    private var waiting: CommunityModerationAction?

    /// The action, if it can go ahead now. Nil: show the profile sheet first.
    mutating func request(_ action: CommunityModerationAction, hasProfile: Bool) -> CommunityModerationAction? {
        waiting = hasProfile ? nil : action
        return hasProfile ? action : nil
    }

    /// Call when the profile sheet closes. Nil if it was cancelled.
    mutating func resume(hasProfile: Bool) -> CommunityModerationAction? {
        defer { waiting = nil }
        return hasProfile ? waiting : nil
    }
}
