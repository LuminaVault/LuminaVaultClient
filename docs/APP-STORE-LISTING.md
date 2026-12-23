# App Store listing — LuminaVault 1.0 (saved to App Store Connect 2026-12-23)

These texts are in the unsubmitted 1.0 draft of app 6771746375 (`com.lumina.fernando`).
Change them here and in App Store Connect together.
Every claim comes from `marketing/features.md` (status `verified`) and must stay
true in production. Do **not** add anything from its "Do not market" table:
no chat gateways, no "semantic" or "meaning-based" recall, no encryption of
the vault, no "Powered by Claude", no multi-model answers, no prices or tiers
(billing enforcement is off, infra #637).

Character limits are App Store Connect's. Counts are in brackets.

## App Information

| Field | Value |
|---|---|
| Name | LuminaVault [11/30] |
| Subtitle | Ask your notes, see sources [27/30] |
| Primary category | Productivity |
| Secondary category | Utilities |
| Privacy Policy URL | https://luminavault.fyi/privacy |
| Support URL | https://luminavault.fyi/support |
| Marketing URL | https://luminavault.fyi |
| Copyright | 2026 FC2S |
| Age rating | Answer the questionnaire honestly: user-generated content (Community board) and unrestricted AI text. Expect **17+**. |

## Version 1.0

**Promotional text** [138/170]

> Save notes, links, photos and voice notes in one vault. Ask a question and get an answer from your own notes, with the notes it came from.

**Keywords** [99/100, comma-separated, no spaces after commas; no competitor names and no word from the subtitle]

> second brain,vault,AI,knowledge,markdown,capture,voice,journal,graph,MCP,research,memory,memo,ideas

**Description** [1409/4000]

> LuminaVault is one vault for everything you mean to come back to: notes, links, photos, files and voice notes. Ask a question and your agent answers from your vault, showing you which notes it used so you can check.
>
> SAVE IT ONCE
> • Type a thought, paste a link, or attach a photo or file from Home.
> • Share text, links and images from other apps with the share sheet.
> • Record a voice note. It is transcribed and saved as text.
> • Bring your existing markdown notes by importing a folder.
>
> ASK YOUR VAULT
> • Ask in plain words and get an answer drawn from your own notes.
> • Answers list the notes they used, so you can open them and check.
> • Answers come from AI models and can be wrong. Check anything that matters.
>
> SEE HOW IT CONNECTS
> • Brain draws your notes and the links between them as a graph you can explore.
> • Spaces keep work, reading, trips and the rest apart.
>
> AN AGENT YOU SHAPE
> • Its personality is a plain-text file, SOUL.md, that you write and can edit at any time.
>
> USE IT FROM YOUR CODING AGENT
> • Connect Claude Code, Codex or another MCP client to search and read your vault. A new key can only search and read until you allow more.
>
> YOUR DATA
> • Export your whole vault as plain markdown at any time.
> • Delete your account from inside the app.
> • Before anything is sent to an AI provider, the app tells you which ones and asks first.
>
> LuminaVault also runs on the web at app.luminavault.fyi.

**What's New** (1.0)

> First release. (App Store Connect takes no release notes for a first version.)

## Age rating answers (confirmed by the owner, saved 2026-12-23)

Yes: user-generated content (Community board), health or wellness topics (Apple
Health sync and summaries). Everything else no or none: advertising, gambling,
contests, loot boxes, dating, social media feed of people, private messaging
between users, unrestricted web access (links open in Safari), location shared
with other users, parental controls, age assurance. The violence, sexual, horror,
profanity, drug and medical treatment questions are "none" as well: the app
publishes no such content, and the AI answers only from the user's own notes.

Content rights: the app shows third-party content (news ticker headlines from
public feeds, and links a user saves), so the honest answer is "uses third-party
content", with the rights to show it.

## App Review notes (saved by `marketing/app-store/create_review_account.py`)

The text lives in that script. It makes a dedicated review account on production,
seeds it with synthetic notes, keeps the password in the owner's keychain and
saves the sign-in, the contact and these notes in the draft. The owner runs it.
Do **not** reuse the marketing account `adademo`.

## Before submitting — open items

- [x] Legal name FC2S on /privacy and /terms (2026-12-23).
- [x] Placeholder testimonials are skipped, multi-model controls are hidden, and no "73%" statistic is left.
- [x] Nothing leads to a paywall while billing enforcement is off (`BillingService.sellsPlans`).
- [x] Screenshots: iPhone 6.9" and iPad 13", real UI, synthetic data (Home, a note, Brain, Spaces). Sources and `compose.py` are in `marketing/app-store/`.
- [ ] A first screenshot of a chat answer with its sources. It must be a real production answer, so it waits for the review account.
- [x] Review account on production, seeded, with its sign-in entered under App Review Information (2026-12-23).
- [x] Age rating, content rights, price (free) and countries (all), 2026-12-23.
- [x] App Privacy answers published on the App Store Connect website (`APP-STORE-SUBMISSION.md` §2), 2026-12-23.
- [ ] Name phone numbers, location tags and voice recordings in the privacy policy (web app).
- [x] Phone sign-in, email codes, password reset and team invitations are hidden (`Config.sendsTexts`, `Config.sendsEmail`): production has no SMS or email provider, so none of them arrives.
- [x] `CONFIG_RELEASE_XCCONFIG` repository secret and production signing (2026-12-23). The `App Store Release` workflow uploads the build.
- [ ] Turn billing enforcement on only together with approved products: it brings the purchase screens back.
