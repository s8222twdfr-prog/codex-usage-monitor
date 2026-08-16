# Project engineering log

## Phase 1 — Research

- Inspected current local Codex rollout schemas without retaining prompt or response bodies.
- Confirmed cumulative and last-request token objects, model context window, real 300-minute and 10,080-minute rate-limit windows, and compaction events.
- Found 5.2GB of local rollouts; chose fast snapshot bootstrap plus optional full rebuild.
- Confirmed the product can remain fully local and needs no API key.

## Phase 2 — Parser and token accounting

- Added tolerant Codable event envelopes with optional fields.
- Kept input, cached input, output, reasoning, and total counters separate.
- Added cumulative-delta accounting, duplicate suppression, and reset epochs.
- Added reliability classifications to the data model.

## Phase 3 — Monitor core

- Added persistent JSON index in Application Support.
- Added per-file byte offsets, partial-line handling, truncation recovery, and a 1MB content-line cap.
- Added active-file/current-day DispatchSource watchers with a low-frequency discovery fallback.
- Added exact-from-install daily rollups and an explicit full historical rebuild.

## Phase 4 — Menu bar

- Built a SwiftUI `MenuBarExtra` app with no default Dock presence.
- Added the exact weekly quota ring, session metrics, derived context pressure, Today usage, a 7-day spark chart, diagnostics, and onboarding.
- Visual system: graphite/system materials, system blue, semantic green/amber/red, SF Rounded for primary numbers, SF Mono for data. Signature element: the single weekly remaining-quota ring.

## Phase 5 — Dashboard

- Added 7/14/30-day token charts, recent sessions, per-session breakdowns, context/compaction details, and efficiency guidance.

## Phase 6 — Settings and notifications

- Added Launch at Login, Dock visibility, menu bar display choices, folder selection, quota notifications, rebuild, and monitor-history clearing.
- Clearing history cannot target or modify `~/.codex`.

## Phase 7 — Verification

- Swift 6 debug build succeeds on the current macOS/Xcode toolchain.
- Eleven tests pass: normal/malformed/unknown/missing/variant schemas, cumulative increase/duplicate/reset, cached/reasoning separation, timezone midnight, append/incomplete line, fast bootstrap, quota parsing, and an opt-in real-data smoke test.
- The opt-in real-data smoke test indexed hundreds of local sessions without malformed lines.

## Known limitations

- Fast bootstrap attributes old session totals to the latest token timestamp; choose full rebuild for exact pre-install daily distribution.
- Context pressure is derived from the most recent request's input tokens, because no separate authoritative “current retained context” field was observed.
- Launch at Login requires running from an installed `.app` bundle.
- The local rollout schema is private and may change; optional parsing and unknown-event counts limit failure impact, but a future Codex update may temporarily make some metrics unavailable.

## 2026-08-16 — Chinese weekly-only revision

- Localized all visible menu bar, popover, dashboard, onboarding, settings, notification, diagnostic, error, and file-picker copy to Simplified Chinese.
- Removed the former short-window quota model, parser classification, menu option, ring, notification path, and tests.
- Redesigned the paired quota rings as a single weekly quota instrument with remaining, used, and reset details.

## 2026-08-16 — Menu bar label fix

- Found that the menu bar container resolved the default SwiftUI `Label` style as icon-only.
- Added an explicit `.titleAndIcon` style, fixed horizontal sizing, and a dedicated icon-only branch.
- Added visible `周 --` and `Token --` loading/unavailable states plus a live menu bar preview in Settings.
