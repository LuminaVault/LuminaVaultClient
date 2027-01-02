# LuminaVaultClient — Agent Instructions

These rules apply to every agent (Claude, Codex, etc.) working in this repo. They are non-negotiable unless the user explicitly overrides them in-session.

## 1. Swift 6 Concurrency

- Target Swift 6 language mode with strict concurrency checking on the iOS target.
- SwiftUI views: prefer `@Observable` + `@State` over `@StateObject` for new code. Mark view models `@Observable` and `final` where possible.
- Networking and view-model glue runs in structured `async`/`await`. Avoid spawning `Task { ... }` from view bodies; spawn from `.task { ... }` modifiers or explicit lifecycle hooks so cancellation is wired correctly.
- Use `actor` for shared mutable state. Anything crossing isolation boundaries must be `Sendable`.
- Never silence concurrency warnings with `@unchecked Sendable` or `nonisolated(unsafe)` without a code comment explaining why.

## 2. Bruno Collection — Backend Is The Source

- The API contract lives in `LuminaVaultServer/Sources/AppAPI/openapi.yaml`. The client does **not** author the API.
- Bruno collections in the sibling repo `LuminaVaultCollection/LuminaVaultServer/` are **generated** from that spec via `make bruno-regen` on the server.
- If the client needs an endpoint shape change, file it against the server and update `openapi.yaml` there. Do not work around contract mismatches in the client.

## 3. LuminaVaultShared — Single Source for DTOs

- All wire-format DTOs shared with the server live in the sibling repo `LuminaVaultShared/Sources/LuminaVaultShared/APIDTOs.swift`.
- The client **must not** define its own copy of any DTO that already exists in `LuminaVaultShared`. Import the shared package instead.
- UI-only / view-state types are fine in the client, but name and locate them clearly (`...ViewState`, `...UIModel`) so the boundary is obvious.
- When adding a new DTO that crosses the wire: add it to `LuminaVaultShared` first, then consume from `LuminaVaultClient`.
- If you find duplicate DTOs, treat it as a bug: consolidate into `LuminaVaultShared` and delete the duplicate.

## 4. Guided onboarding — read the contract, and never set a latch

- The cross-platform contract is `LuminaVaultShared/docs/guided-start.md` (the
  sibling repo). Web and a future Android client read the same document, so
  step ids, copy, targets and the visibility rule are not this repo's to
  change alone.
- `firstCaptureCompleted`, `firstKBCompileCompleted` and `firstQueryCompleted`
  are latched by the server. The client polls them and never writes them. A
  local "saved" is not a server "saved" — capture is offline-queued, so the
  latch is the only trustworthy completion signal.
- Spotlight targets are places in the UI, steps are tasks. They are one-to-one
  only by coincidence today.
- The spotlight is built on anchor preferences only. `.coordinateSpace(.named:)`
  does not cross the tab or sheet hosting boundary and `frame(in: .named(…))`
  silently returns window coordinates there — about ninety points of error with
  no warning. Anchors from a sheet never reach the tab-level overlay at all.

<!-- ui-rules:shared -->

## UI/UX rules

These rules override default template patterns and win over this repo's `DESIGN.md`, except where a rule allows the repo's own choice. Prefer calm, restrained, utility-first interfaces over decorative chrome.

- **Tokens only:** Use semantic design tokens for color, spacing and type. NEVER hardcode hex values, arbitrary paddings or unapproved font weights in components.
- **No starter-kit look:** Do NOT default to purple-pink/blue gradients, Inter/Roboto/Manrope/DM Sans unless configured by this repo, or one corner radius on every element. Define distinct surface, border and interactive radii.
- **Stop boxing everything:** NEVER nest bordered boxes inside bordered cards. Use whitespace, typography and hairline dividers first. Keep thick single-sided colored borders for real alerts and callouts.
- **Cut badge and icon noise:** No decorative tinted pills, static "LIVE" dots, or "NEW"/"BETA"/"AI" chips on headings. No icons in translucent tinted squares on every row or card. No emojis in headings, nav labels or buttons.
- **Typography discipline:** Use sentence case for headings, buttons and tabs. NEVER add tiny all-caps eyebrow labels above headings, monospace fonts on non-developer labels, or bold sans headlines with one italic serif accent word.
- **Tight, specific copy:** Use concrete verbs on buttons ("Save invoice", "Delete account"), never "Submit" or "Continue". No subtitles under obvious nav items, no paragraphs explaining self-evident charts or tables, no strings of `·` separators.
- **No gratuitous gamification:** No confetti, streak shaming, points or celebratory banners unless explicitly requested.
- **Contrast:** At least 4.5:1 for normal text and 3:1 for large text, icons and control borders, in every theme the app has.

Before finishing UI work:

- Confirm no new hardcoded colors, arbitrary spacing or mixed-era APIs.
- Confirm empty, loading, error, offline (mobile) and long-text states exist.
- Confirm icon-only controls have accessibility labels and targets meet the platform minimum.
- Report which states and breakpoints you could not verify visually.

<!-- /ui-rules:shared -->

<!-- ui-rules:ios -->

## iOS UI rules

- **Native navigation:** Use a tab bar (3–5 destinations) and `NavigationStack`. NEVER put a web-style top-left logo on every screen, hide primary routes in a hamburger menu, or show tutorial tooltips on first tap.
- **Platform fidelity:** Use bottom sheets for mid-flow choices, not top-anchored web modals. Never swallow or block the swipe-back gesture.
- **Safe areas and gestures:** Respect the status bar, notch and home indicator insets on every scroll container and sticky bar. Inset horizontal carousels and sliders, or yield at the edges, so they do not hijack swipe-back.
- **Ergonomics and targets:** Minimum hit region **44×44 pt**; the drawn icon may be smaller. Keep primary actions in the lower thumb zone. Never put a destructive action where the thumb rests, or a primary action in an unreachable top corner.
- **Dynamic Type:** Use Dynamic Type styles, never fixed heights that clip text at 200% size. Use lazy containers for long lists, not `ForEach` in a plain stack over unbounded arrays. Verify the keyboard never covers the focused input or the submit button.
- **Glass restraint:** Liquid Glass ONLY on the topmost navigation and control layers (tab bars, toolbars, sheets), never on content cards and never glass over glass. Wrap grouped custom glass controls in `GlassEffectContainer`.
- **True dark mode:** Do NOT invert the light palette. Use stepped dark gray surfaces, not pure `#000` everywhere, and lower accent saturation.
- **Offline states:** Never answer a dropped connection with a generic "Something went wrong". Show an offline indicator, keep cached content, and offer an explicit retry.
- **Single framework era:** Match the repo's API generation. NEVER mix `NavigationView` with `NavigationStack`, or `ObservableObject` with `@Observable`.

<!-- /ui-rules:ios -->

## How To Apply

- Before opening a PR that touches API calls: confirm the DTO comes from `LuminaVaultShared` and the endpoint exists in server `openapi.yaml`.
- Before merging concurrency-sensitive code: build with strict concurrency and ensure no new warnings.
