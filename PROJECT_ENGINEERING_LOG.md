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

## 2026-08-16 — Project analytics and cost revision

- Replaced the recent-only dashboard with native Project/Conversation navigation. Projects aggregate all root and spawned sessions; disclosure rows expose task hierarchy and live activity.
- Added date/project chart dimensions, total/input/cache-read/cache-write/output/reasoning metrics, 7/14/30-day ranges, and exact pointer-hover values in both the dashboard and menu popover.
- Added settings for popover chart dimension, metric, range, automated-task visibility, API-equivalent cost visibility, and menu-bar project cost.
- Added model, service-tier, long-context, task-lifecycle, parent-session, and cache-write parsing. Spawned tasks may inherit an explicitly marked parent model when their own fast snapshot omits it.
- Added a versioned pricing catalog and component-wise cost estimator. Results are explicitly presented as API equivalents, not ChatGPT/Codex subscription charges; unknown inputs remain partial or unavailable.
- Standardized project identity on full cwd paths while keeping human-readable folder names in the UI.
- Added a custom deep-navy app icon and matching three-segment Token ring throughout the menu bar and headers.
- Updated percentage presentation to one decimal place.
- Expanded coverage to fifteen unit tests, including hierarchy, lifecycle, cache-write, long-context, unknown-model and project-aggregation cases.

## 2026-08-16 — Conversation-scoped project analytics

- Rebuilt navigation as Project → Conversation → linked subtask. Conversation labels come from the local session index, while project identity remains the standardized cwd.

## Performance and live-session stability

- Made monitor startup idempotent so reopening the menu or dashboard does not launch another refresh.
- Changed the discovery fallback from one minute to five minutes, while keeping file-system events as the primary update path and coalescing bursts for 900 ms.
- Added no-op refresh detection: unchanged sources no longer publish a SwiftUI snapshot or rewrite the persistent index.
- Coalesced dirty index persistence to at most once every five minutes during sustained activity; the old offset safely replays any not-yet-persisted append after a forced quit.
- Cached project/conversation aggregation and replaced repeated hierarchy walks with a single indexed traversal.
- Current-session selection now excludes subagents and automated reviews, remains sticky while running, and supports a user-pinned conversation from the menu.
- Context is labeled as a latest-request estimate. Schema v4 performs an exact structural compaction scan during one-time bootstrap so historical events outside the prefix are counted.
- Project selection now scopes every metric and chart to that project; conversation selection scopes analysis to the root conversation plus its linked subtasks; task selection isolates one rollout.
- Added Trend, Model, Reasoning Effort, and Conversation/Task analysis modes. Model and effort deltas are bound to each Token snapshot rather than inferred from aggregate totals.
- Added observed Low, Medium, High, XHigh, Max, and Ultra effort support.
- Kept automated sessions without a parent ID in project totals and model analysis, but explicitly excluded them from the conversation count instead of guessing a parent.
- Moved chart hover cards out of Swift Charts layout so pointer inspection no longer shrinks or reflows bars.
- Added conversation-title, effort, breakdown, and unlinked-automation coverage; seventeen tests now pass alongside the real-data smoke test.

## 2026-08-16 — Weekly usage planning

- Added schema-v5 timestamped weekly quota history. Historical bootstrap samples rollout prefixes and latest snapshots, while live appends retain each real quota change.
- Added a cycle-aware planner using the authoritative 10,080-minute reset window: 14.3%/day nominal reference, elapsed cumulative target, remaining-time dynamic daily suggestion, and a six-hour-delayed cycle-end projection.
- Separated metric semantics in the UI: cumulative weekly usage is authoritative; daily deltas and plan lines are derived; the cycle-end forecast is explicitly estimated.
- Added a global “规划” dashboard with stable-hover daily and cumulative charts, status/KPI cards, source freshness, and cycle caveats. Added a compact planning strip to the menu popover and an optional menu-bar pace label.
- Added once-per-cycle caution/critical notifications. Projection-only overruns remain cautionary; critical status requires the real cumulative pace to exceed plan materially.
- Benchmarked the v5 migration against 5.2GB of local rollouts: sparse historical sampling reduced first migration from about 64 seconds to about 21 seconds, with subsequent incremental startup around one second.
- Completed native visual QA against the real local index and expanded automated coverage to 24 tests.

## 2026-08-16 — Quota identity isolation

- Diagnosed an intermittent 0% display as two 10,080-minute limits racing for the same `weekly` key: global `limit_id = codex` reported 20%, while `codex_bengalfox` (GPT-5.3-Codex-Spark) reported 0% 625 ms later.
- Added `limitID` and `limitName` to quota windows and history samples. The global monitor now accepts explicit `codex` events plus a legacy missing-ID fallback, while named model-specific limits are excluded.
- Added a defensive indexer guard and planner identity matching so a future parser regression cannot silently contaminate the global quota path.
- Upgraded the local index to schema v6, forcing one clean rebuild of previously mixed quota history.
- Added parser and interleaved-indexer regression coverage. Twenty-six tests pass, and a fresh scan of 5.2GB of real rollouts completed in 18.9 seconds with a 20% global quota and only `codex` IDs in history.

## 2026-09-05 — Remediation plan and review evidence

- Added [REMEDIATION_PLAN_2026-09-05.md](REMEDIATION_PLAN_2026-09-05.md) with executable tasks R0–R8, dependencies, metric definitions, validation gates, candidate packaging, and rollback requirements. Implementation has not started.
- Archived the existing review evidence under [review_evidence/2026-09-05](review_evidence/2026-09-05/README.md), including the actual isolated probe, its results, the existing test run, selected runtime stack frames, and file checksums. This evidence predates remediation and is not a claim that the identified issues are fixed.
- Confirmed missing Astra pricing and reproduced archive loss on full rebuild, false changes from rename history, model misattribution after the bootstrap prefix, and whole-cumulative recounting after a component correction. The component-correction case was synthetic; the 30-file live sample did not show that case, and two observed whole-counter drops still need semantic validation.
- The existing suite reported 26 passing entries; 25 regular tests executed, while the optional real-data test returned without running because its enabling variables were absent. No full live-data rebuild was performed.
- Runtime observations were short samples, not a sustained baseline. The plan requires comparable measurements before reporting CPU or memory improvements.
- This turn changed only planning and evidence files. Application source, the current index, the running App, and Git staging/commit state were not changed by the remediation work.

## 2026-09-05 — Authorized remediation implementation and candidate delivery

- Implemented the authorized R0–R8 scope in the worktree and packaged 1.5.0-rc2 (build 10) independently. The previous App remains available; no staging, commit, merge or push was performed.
- Added weighted cache hit rate throughout the relevant scopes, Astra and refreshed Sol reference pricing, active/archive identity reconciliation, v7 migration, signed counter corrections, lifecycle-confirmed resets, event model attribution, background historical ingestion and compact UI projections.
- Full frozen review exposed copied parent history in 339 forks. Parent turn membership now identifies inherited usage; child identity and owned totals are retained. All 712 frozen sources reconcile independently across six counters: total 7,599,069,955; zero differences or invariant failures. The final core scan took 49.181 seconds; all source hashes remained unchanged.
- Final regular run executed 55 tests successfully and explicitly skipped one optional real-data test. That optional test was separately configured with the frozen copy and a temporary store and passed in 40.469 seconds. Earlier failed and superseded runs remain in the evidence directory.
- Two valid paired 30-minute measurements used identical initial and final synthetic bytes. Warm-run replay CPU fell from 48.72 to 26.81 seconds (44.97%); median RSS fell from 181.61 to 153.23 MiB (15.62%, below the 20% target). Publication P95 was 1.046 seconds and does not prove onscreen latency. RSS and serialization figures retain their measurement limits.
- Follow-up testing found Foundation alias differences between persisted paths and discovery, causing a redundant restart write. POSIX normalization fixed it; a 100-file restart regression and a separate 10-minute idle run validate the change. The full 30-minute comparison predates this final fix; build hashes are recorded separately.
- Repeated native view rendering produced readable synthetic cards/charts in light and dark appearances. Native connector timeouts blocked interactive click/hover/resize/wake verification; system sidebar/tab rendering also remains unverified. These gates are not marked complete.
- The native connector relaunched an already-ended benchmark without its environment. Owned orphan PID 70682 was stopped. Its generated default v7 index was renamed to index-v7.ui-test-isolated-20260905.json with identical before/after hash; original v6 retained. A benchmark-only startup guard now rejects missing isolation parameters and a dedicated probe confirmed no default v7 was created.
- Added validation scripts, baseline instrumentation patch, per-run numeric traces, hashes, build/test logs, release and rollback instructions. See IMPLEMENTATION_RESULT_2026-09-05.md and implementation_evidence/2026-09-05/README.md. Full raw logs and indexes remain outside project evidence.
- Remaining acceptance items: 20% memory reduction, real native interactions and wake behavior, and end-to-end onscreen refresh latency. No formal activation was performed.

## 2026-09-05 — User-authorized GitHub publication preparation

- Confirmed origin is the public s8222twdfr-prog/codex-usage-monitor repository and the current tracking branch is agent/quota-identity-fix. Fetched the remote and verified no divergence before preparing the commit.
- Verified application source, tests, resources and validation scripts against the final delivery manifest; their hashes are unchanged, so the completed tests remain applicable.
- Prepared public aggregate evidence and sanitized test logs in validation_results/2026-09-05. Added Git exclusions for machine-local review and implementation evidence containing real session identifiers or filesystem paths. Original local evidence and packaged Apps are retained.
- This entry records publication preparation. Push completion and the resulting commit are verified against GitHub separately; the known acceptance gaps and lack of formal app activation are unchanged.
