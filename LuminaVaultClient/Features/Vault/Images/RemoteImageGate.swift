// Whether a note's images on other sites may load.
//
// Loading one tells that site the note was opened, and an address written by
// an AI can carry vault text out in its query. So none loads until the reader
// asks: for the addresses on screen ("Show images"), or for good ("Always
// show"). The rule is the web reader's (`NoteContent.svelte`).

import Foundation
import Observation

@Observable
final class RemoteImageGate {
    static let alwaysKey = "lv.noteRemoteImages.always"

    /// The reader asked to always load images from other sites, on this device.
    private(set) var always: Bool
    /// The addresses "Show images" was pressed for. An address the note gains
    /// later, from an AI or another device, is not among them and is asked
    /// about again.
    private(set) var shown: Set<String> = []
    /// Goes up with every change, for views that cannot observe the gate.
    private(set) var revision = 0

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        always = defaults.bool(forKey: Self.alwaysKey)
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
        revision += 1
    }

    /// "Always show", or "Hide images", which also takes back "Show images".
    func setAlways(_ on: Bool) {
        always = on
        if on {
            defaults.set(true, forKey: Self.alwaysKey)
        } else {
            shown = []
            defaults.removeObject(forKey: Self.alwaysKey)
        }
        revision += 1
    }
}
