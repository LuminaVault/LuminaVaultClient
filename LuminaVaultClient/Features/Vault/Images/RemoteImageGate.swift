// Whether a note's images on other sites may load.
//
// Loading one tells that site the note was opened, and an address written by
// an AI can carry vault text out in its query. So none loads until the reader
// asks: for the addresses on screen ("Show images"), or for good ("Always
// show"). The rule is the web reader's (`NoteContent.svelte`).

import Foundation
import Observation

/// "Always show", for the whole app: every open reader follows the same
/// one, so turning it off in a note opened on top also holds the images of
/// the note underneath.
@Observable
final class RemoteImagePreference {
    static let alwaysKey = "lv.noteRemoteImages.always"
    static let shared = RemoteImagePreference()

    private(set) var always: Bool
    /// Goes up with every change, for views that cannot observe this.
    private(set) var revision = 0

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        always = defaults.bool(forKey: Self.alwaysKey)
    }

    func setAlways(_ on: Bool) {
        always = on
        if on {
            defaults.set(true, forKey: Self.alwaysKey)
        } else {
            defaults.removeObject(forKey: Self.alwaysKey)
        }
        revision += 1
    }
}

@Observable
final class RemoteImageGate {
    static let alwaysKey = RemoteImagePreference.alwaysKey

    /// The addresses "Show images" was pressed for. An address the note gains
    /// later, from an AI or another device, is not among them and is asked
    /// about again.
    private(set) var shown: Set<String> = []
    private var changes = 0

    @ObservationIgnored private let preference: RemoteImagePreference

    init(preference: RemoteImagePreference = .shared) {
        self.preference = preference
    }

    /// One with a setting of its own, read from `defaults`.
    convenience init(defaults: UserDefaults) {
        self.init(preference: RemoteImagePreference(defaults: defaults))
    }

    /// The reader asked to always load images from other sites, on this device.
    var always: Bool {
        preference.always
    }

    /// Goes up with every change, here or to "Always show" in any reader, for
    /// views that cannot observe the gate.
    var revision: Int {
        changes + preference.revision
    }

    func allows(_ address: String) -> Bool {
        always || shown.contains(address)
    }

    /// The addresses among `addresses` that are still waiting.
    func held(among addresses: [String]) -> [String] {
        addresses.filter { !allows($0) }
    }

    /// "Show images": these addresses, for as long as this reader is open.
    func show(_ addresses: [String]) {
        shown.formUnion(addresses)
        changes += 1
    }

    /// "Always show", or "Hide images", which also takes back "Show images".
    func setAlways(_ on: Bool) {
        if !on {
            shown = []
        }
        preference.setAlways(on)
    }
}
