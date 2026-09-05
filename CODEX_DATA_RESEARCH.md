# Codex local data research

Updated: 2026-09-05. Earlier v6 measurements remain in the engineering log; they are not current performance guarantees.

## Verified inputs

The application reads active and archived JSONL rollouts and the local name index. It does not query the private SQLite database or any network service. Only usage, identity, model, lifecycle and quota metadata are persisted.

The frozen validation set contains 712 files and 7,862,039,990 bytes. Discovery was fixed before calculation; complete newline boundaries and SHA-256 digests are recorded. Ongoing writes to the real directory are outside this snapshot.

The first `session_meta.id` identifies the physical rollout's owning task. This matters for forks: 339 frozen files declare `forked_from_id`; all 339 parent sources are present. Copied history can contain another `session_meta` and has rewritten outer timestamps. Subsequent embedded metadata must not replace the child's identity, parent, project or lifecycle.

The reader obtains the referenced parent's `task_started` IDs, including inherited turns. Matching turns in a fork are copied history. The first new turn ID begins owned activity. Copied cumulative usage supplies the baseline for subsequent differences, but is excluded from the child's total, quota history and compaction count. No UUID timestamp heuristic is used. An unavailable parent leaves an explicit unresolved source state.

This is consistent with the official [rollout recorder](https://github.com/openai/codex/blob/main/codex-rs/rollout/src/recorder.rs), which records fork metadata and inherited history, and [token usage replay](https://github.com/openai/codex/blob/main/codex-rs/app-server/src/request_processors/token_usage_replay.rs), which distinguishes lifecycle replay from new model events.

## Counter semantics

`input_tokens` includes cached input. `reasoning_output_tokens` is part of output. The primary identity is `total_tokens = input_tokens + output_tokens`; cache and reasoning are not extra consumption.

Identical cumulative records add zero. Monotonic totals use component differences. A negative component is recorded separately as a correction and is not passed to ordinary request pricing. An unconfirmed total regression preserves the last trusted state and records the necessary numeric anomaly metadata.

In the inspected live cases, complete counter resets occurred at the first usage of a new turn and the new cumulative values equaled `last_token_usage`. The accumulator only accepts a reset with that lifecycle evidence; a numeric decrease alone is insufficient.

Missing numeric fields remain marked as unreported. Optional token fields are decoded independently, so their failure does not discard a valid quota envelope. Missing event timestamps are not assigned to today's trend.

The numeric invariant is: owned ordinary point deltas plus unallocated adjustments equal owned session totals. Inherited baselines are separate. The independent reconciliation program evaluates this identity for every session and each token component.

## Attribution and cache ratio

Model, reasoning effort, tier and request context belong to the event's effective settings. An unknown historical model is never replaced by the session's current model. An initial aggregate that cannot be split into requests is retained as an unallocated snapshot. Costs and date/model distributions therefore have separate coverage limitations.

Cache hit rate is `sum(cached input) / sum(input)` over one scope. Writes are excluded from the numerator. Zero input, missing cache values and invalid counters produce an unavailable rate. Current-request and cumulative figures are separate; parent-child summaries use owned totals.

## Quota and time

Only a 10,080-minute window with `limit_id=codex` is global weekly quota. Missing IDs are accepted for legacy logs; named model-specific limits are excluded. Invalid percentages are rejected. The recorded capture time, reset time and source usage time are separate from the local refresh check.

Expired cycles display a waiting state and cannot generate an active usage plan or low-quota notification. Minute clock updates and calendar changes do not cause full source scans. Directory events and the five-minute fallback discover new or moved logs.

## Index and UI architecture

Schema 7 is stored independently of schema 6. It records normalized directory identity, file identity, complete-line offsets, source verification hashes, raw reported counts, owned points, adjustments and attribution state. Path aliases are normalized before validating an imported store.

Files are read in bounded streaming chunks with a 1 MiB line cap. Large message bodies are discarded. Existing summaries remain available while a replacement session is built. Full rebuild uses a separate candidate state and atomic file replacement; conflicts, missing sources, cancellation and write failures do not activate an incomplete rebuild.

File replacement and archive moves are verified against stored content blocks. Ordinary append checks inspect the first and trailing indexed blocks; they rely on the normal append-only rollout contract. A rewrite to an interior block combined with append may require explicit full verification; this is a remaining source-integrity limitation, not cryptographic proof that an entire growing file is immutable.

The indexing actor keeps the full timeline. UI projections group by local day, model, effort, tier, context and attribution. Completed backfills explicitly invalidate older projections. Report construction runs off the main thread; metadata-only changes reuse existing numeric reports. Name history favors the latest valid update timestamp and otherwise append order, so repeated refreshes are no-ops. POSIX canonical paths are used consistently for discovery and persistence; Foundation path aliases otherwise caused unnecessary work after restart.

Benchmark bundles reject monitoring when their explicit temporary data/store environment is missing. This protects against native tools relaunching a test copy outside its harness. The native UI connector did trigger such a relaunch during validation; the owned process was stopped and its generated default v7 index was preserved under a separate isolation name. See the implementation report for the incident and recovery evidence.

## Reference pricing

The price snapshot was verified on 2026-09-05. USD per million tokens:

| Model | Input | Cache read | Cache write | Output |
|---|---:|---:|---:|---:|
| Astra | 10 | 1 | 12.5 | 50 |
| Sol | 4 | 0.4 | 5 | 20 |
| Terra | 2 | 0.2 | 2.5 | 12 |
| Luna | 0.2 | 0.02 | 0.25 | 1.2 |

Sources: [Astra](https://developers.openai.com/api/docs/models/gpt-6-astra), [Sol](https://developers.openai.com/api/docs/models/gpt-5.6-sol), [Terra](https://developers.openai.com/api/docs/models/gpt-5.6-terra), [Luna](https://developers.openai.com/api/docs/models/gpt-5.6-luna), [prompt caching](https://developers.openai.com/api/docs/guides/prompt-caching), [Fast mode](https://developers.openai.com/api/docs/guides/fast-mode).

For Astra, request input above 272,000 multiplies input/cache rates by 2 and output by 1.5. Fast and its supported legacy `priority` alias multiply applicable rates by 2; batch/flex multiply Standard by 0.5. Unknown tiers remain unpriced. Missing tier, context or cache-write information is explicitly approximate. The Sol price is promotional reference pricing; historical subscription charges are not reconstructed.
