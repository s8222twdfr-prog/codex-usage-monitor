# Codex local data research

Research date: 2026-08-16
Scope: current macOS Codex rollout schema

## Sources inspected

### `~/.codex/sessions/**/*.jsonl`

This is the authoritative source used by the app. Rollout folders can grow to several gigabytes, so a blocking full scan would be a poor first-launch experience.

Observed outer event types include `session_meta`, `turn_context`, `event_msg`, `response_item`, and `world_state`. The parser reads only the numeric metadata events it needs and discards prompt, response, code, reasoning, and tool-output bodies.

### `~/.codex/state_5.sqlite`

The `threads` table contains session metadata such as ID, rollout path, timestamps, model, cwd, and a single `tokens_used` total. It does not expose the complete input/cached/output/reasoning timeline required by this product, so the monitor does not depend on this private database schema.

### `~/.codex/session_index.jsonl`

Observed fields were `id`, `thread_name`, and `updated_at`. It is not sufficient for token or quota monitoring, but the app now uses the local `id → thread_name` mapping solely to label root conversations. It does not retain prompt or response bodies.

## Verified schemas

Examples below are reduced to non-content fields and representative values.

### Session metadata

```json
{
  "type": "session_meta",
  "timestamp": "2026-08-16T06:06:51.065Z",
  "payload": {
    "id": "<session-id>",
    "cwd": "/path/to/project",
    "model_provider": "openai",
    "cli_version": "<version>",
    "context_window": 258400
  }
}
```

The current model is emitted in a `turn_context` payload:

```json
{
  "type": "turn_context",
  "payload": {
    "model": "gpt-5.6-sol",
    "effort": "high",
    "cwd": "/path/to/project",
    "turn_id": "<turn-id>"
  }
}
```

Spawned task hierarchy is emitted in session metadata. The monitor stores only identifiers and hierarchy labels, never the task prompt:

```json
{
  "payload": {
    "id": "<child-session-id>",
    "source": {
      "subagent": {
        "thread_spawn": {
          "parent_thread_id": "<parent-session-id>",
          "depth": 1,
          "agent_path": "research",
          "agent_nickname": "Research"
        }
      }
    }
  }
}
```

`thread_settings_applied` can repeat the effective model, `reasoning_effort`, and service tier. Observed effort values include `low`, `medium`, `high`, `xhigh`, `max`, and `ultra`. `task_started` and `task_complete` provide lifecycle state used for the “运行中” indicator. A task is shown as running only while its latest lifecycle state is active and its rollout has been updated recently, preventing stale interrupted sessions from appearing permanently active.

### Token usage

```json
{
  "type": "event_msg",
  "payload": {
    "type": "token_count",
    "info": {
      "total_token_usage": {
        "input_tokens": 120000,
        "cached_input_tokens": 96000,
        "cache_write_input_tokens": 0,
        "output_tokens": 3200,
        "reasoning_output_tokens": 1400,
        "total_tokens": 123200
      },
      "last_token_usage": {
        "input_tokens": 32000,
        "cached_input_tokens": 28000,
        "output_tokens": 700,
        "reasoning_output_tokens": 300,
        "total_tokens": 32700
      },
      "model_context_window": 258400
    }
  }
}
```

`total_token_usage` is cumulative within a rollout. `last_token_usage` may repeat even when no new turn usage should be added. The implemented accumulator therefore computes positive deltas from cumulative fields, ignores identical repeats, and starts a new accumulation epoch if all counters reset.

### Rate limits

Historical logs contained several window shapes, but the current product only surfaces the weekly window:

```json
{
  "primary": { "used_percent": 52.0, "window_minutes": 300, "resets_at": 1700000000 },
  "secondary": { "used_percent": 25.0, "window_minutes": 10080, "resets_at": 1700500000 }
}
```

```json
{
  "limit_id": "codex",
  "limit_name": null,
  "primary": { "used_percent": 11.0, "window_minutes": 10080, "resets_at": 1700500000 },
  "secondary": null
}
```

The same window length can belong to a different, model-specific quota:

```json
{
  "limit_id": "codex_bengalfox",
  "limit_name": "GPT-5.3-Codex-Spark",
  "primary": { "used_percent": 0.0, "window_minutes": 10080, "resets_at": 1700600000 },
  "secondary": null
}
```

The parser classifies by `limit_id` and `window_minutes`, not by primary/secondary position:

- `limit_id = codex` plus 10,080 minutes → global weekly window
- missing `limit_id` plus 10,080 minutes → legacy-compatible global weekly fallback
- other named limits, including `codex_bengalfox` → excluded from the global quota and planning history
- other durations → ignored by the current product

The UI calculates `remaining = 100 - used_percent`. It never derives quota from Token counts.

For planning, schema v6 stores timestamped weekly quota samples together with `limit_id` and `limit_name`. During fast historical bootstrap it reads the prefix and latest usable snapshot of each rollout instead of scanning every rate-limit line in multi-gigabyte archives; newly appended events are then recorded incrementally. Observed reset timestamps for the active cycle can differ by about one second, so samples within five seconds of the latest reset are treated as one cycle. The authoritative value remains the latest cumulative `used_percent` from `limit_id = codex`; daily bars are derived from changes between captured samples.

### Compaction

Both `context_compacted` event messages and `compaction` response items were found. The monitor records count and most recent timestamp without retaining compacted content. Fast bootstrap uses a chunked structural scan across the complete file so compactions beyond the first metadata block are not missed.

## Metric classification

| Metric | Classification | Basis |
|---|---|---|
| Session token totals and components | Exact | Latest cumulative `total_token_usage` |
| New token deltas | Exact | Difference between successive cumulative totals |
| Weekly used and remaining | Exact | `limit_id = codex` 10,080-minute `rate_limits` event plus arithmetic complement |
| Reset time/countdown | Exact/Derived | `resets_at`; countdown is local time arithmetic |
| Weekly cumulative plan | Derived | Linear elapsed-time reference across the authoritative 10,080-minute reset window |
| Daily quota use | Derived | Positive change between timestamped cumulative weekly quota samples, aligned to 24-hour cycle segments |
| Dynamic daily suggestion | Derived | Remaining percentage divided by remaining 24-hour equivalents |
| Cycle-end projection | Estimated | Current cumulative percentage divided by elapsed-cycle fraction; hidden during the first six hours |
| Model/project/session timestamps | Exact/Derived | Event metadata; project identity is the standardized full cwd; the UI shows its basename |
| Parent/child task hierarchy | Exact | `thread_spawn.parent_thread_id`, depth, path and optional nickname |
| Conversation title | Exact | Local `session_index.jsonl` ID-to-name mapping |
| Model/reasoning-effort breakdown | Exact/Derived | Effective turn context bound to each cumulative Token delta; fast historical snapshots use the latest observed setting |
| Running task state | Exact/Derived | Lifecycle event plus a recent-activity guard |
| Context pressure | Derived | Latest request input ÷ `model_context_window`; UI labels this as a recent-request estimate rather than authoritative retained context |
| Cache ratio | Derived | Cached input ÷ input |
| Today/history after install | Exact | Timestamped cumulative deltas |
| Pre-install day attribution after fast bootstrap | Derived | Latest cumulative snapshot assigned to latest event day |
| API-equivalent cost | Estimated | Model/tier/context-aware public API rates applied separately to uncached input, cache read/write and output |
| Token-to-Codex-quota conversion | Unavailable | No reliable conversion exists |

API-equivalent cost is intentionally separate from Codex subscription usage. It excludes tool-call fees and any billing metadata not present in the rollout. Unknown or inferred models are surfaced as partial/approximate estimates instead of being silently assigned a price. Pricing snapshot: 2026-08-16, from <https://developers.openai.com/api/docs/pricing>.

## Permissions

The Swift Package build is not App-Sandbox entitled. It reads `~/.codex` using normal user permissions and writes only its own Application Support index. This avoids requesting broader Full Disk Access and does not weaken system-wide protections. A future Mac App Store build would need a user-selected `~/.codex` folder plus a persisted security-scoped bookmark.

## Adopted architecture

- Tolerant `CodexEventParser` with optional fields and unknown-event handling
- Strict `TokenAccumulator` based on cumulative deltas
- Fast bootstrap from session prefix + latest token/lifecycle snapshots, followed by parent-model inheritance for spawned tasks that omit their model
- Project → conversation → linked-subtask aggregation; unlinked automated tasks remain in project totals without being assigned to an invented parent conversation
- Persistent per-file byte offsets
- Streaming full rebuild with 1MB per-line cap, which skips huge content lines
- File-system watch of the active rollout/current-day folder plus a five-minute discovery fallback
- Local Codable schema-v6 index containing only numeric usage metadata, identified global-quota snapshots, and project/session identifiers

The v6 migration on the 5.2GB development archive completed in about 19 seconds using sparse historical quota sampling, versus roughly 64 seconds when every historical rate-limit line was parsed. Its rebuilt history contained only `limit_id = codex`; an interleaved 0% Spark event could no longer overwrite the verified 20% global quota. Subsequent incremental startup returned to about one second on the same machine. This preserves accurate current cumulative quota and a useful planning history without turning ordinary startup into a full archival analytics scan.

Official OpenAI pricing distinguishes input, cached input, cache write and output pricing. The estimator preserves those classes and never converts Token totals into an invented Codex quota percentage: <https://developers.openai.com/api/docs/pricing>.
