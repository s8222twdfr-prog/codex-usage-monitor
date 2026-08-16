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

Observed fields were `id`, `thread_name`, and `updated_at`. It is not sufficient for token or quota monitoring and is not used.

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
    "cwd": "/path/to/project",
    "turn_id": "<turn-id>"
  }
}
```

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
  "primary": { "used_percent": 11.0, "window_minutes": 10080, "resets_at": 1700500000 },
  "secondary": null
}
```

The parser classifies by `window_minutes`, not by primary/secondary position:

- 10,080 minutes → weekly window
- other durations → ignored by the current product

The UI calculates `remaining = 100 - used_percent`. It never derives quota from Token counts.

### Compaction

Both `context_compacted` event messages and `compaction` response items were found. The monitor records count and most recent timestamp without retaining compacted content.

## Metric classification

| Metric | Classification | Basis |
|---|---|---|
| Session token totals and components | Exact | Latest cumulative `total_token_usage` |
| New token deltas | Exact | Difference between successive cumulative totals |
| Weekly used and remaining | Exact | Codex 10,080-minute `rate_limits` event plus arithmetic complement |
| Reset time/countdown | Exact/Derived | `resets_at`; countdown is local time arithmetic |
| Model/project/session timestamps | Exact/Derived | Event metadata; project is the cwd basename |
| Context pressure | Derived | Latest request input ÷ `model_context_window` |
| Cache ratio | Derived | Cached input ÷ input |
| Today/history after install | Exact | Timestamped cumulative deltas |
| Pre-install day attribution after fast bootstrap | Derived | Latest cumulative snapshot assigned to latest event day |
| API-equivalent cost | Unavailable | Deliberately not implemented |
| Token-to-Codex-quota conversion | Unavailable | No reliable conversion exists |

## Permissions

The Swift Package build is not App-Sandbox entitled. It reads `~/.codex` using normal user permissions and writes only its own Application Support index. This avoids requesting broader Full Disk Access and does not weaken system-wide protections. A future Mac App Store build would need a user-selected `~/.codex` folder plus a persisted security-scoped bookmark.

## Adopted architecture

- Tolerant `CodexEventParser` with optional fields and unknown-event handling
- Strict `TokenAccumulator` based on cumulative deltas
- Fast bootstrap from session prefix + latest token snapshot
- Persistent per-file byte offsets
- Streaming full rebuild with 1MB per-line cap, which skips huge content lines
- File-system watch of the active rollout/current-day folder plus a 60-second discovery fallback
- Local Codable index containing only numeric usage metadata and project/session identifiers

Official OpenAI model documentation distinguishes input, cached input, and output pricing and separately documents reasoning-token support. That reinforces the decision not to collapse all token classes into an invented quota or cost figure: <https://developers.openai.com/api/docs/models/gpt-5-codex>.
