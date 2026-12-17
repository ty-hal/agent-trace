# Runway Session Context & Efficiency Diagnostics Investigation

Date: 2026-12-17  
Repository: `~/Documents/code/runway` (branch `cursor/session-awareness-b095`, existing uncommitted work preserved)

## 1. Existing Runway Architecture & Overlap

| Area | Current Runway Implementation | Overlap / Incremental Value |
| --- | --- | --- |
| Quota tracking | `UsageStore` + `CodexProvider`, `AntigravityProvider`, `ClaudeProvider`, `OpenCodeProvider` | Primary UX; keep unchanged. Never infer quota from token counts or USD list prices. |
| Active session list | `SessionStore` + `T3CodeSessionSource` (read-only SQLite `statev2.sqlite` + `stat()` on DB & `-wal`) + `SessionListView` | Already polls T3 Code cleanly with zero subprocesses. High-value seam for compact context occupancy (`used / max`). |
| Session audit log | `SessionAuditLogger` (uncommitted on branch) | Append-only JSONL recording quota deltas & RTK pipeline on transitions; zero extra polling. |
| ContextRing / Loadout patterns | Upstream MIT references (not added as dependencies) | ContextRing's `~/.gemini/antigravity` path does **not** exist on this Mac; Antigravity runs under T3 ACP (`~/.t3/userdata/providers/antigravity/<hash>/antigravity-acp/`). |

## 2. Local Provider Storage & Token Accounting (Verified on This Mac)

| Provider / Host | Verified Local Root | Current Prompt Context | Cache Accounting | Window Limit (`maxTokens`) | Compaction / Freshness |
| --- | --- | --- | --- | --- | --- |
| **T3 Code** (unified) | `~/.t3/userdata/statev2.sqlite` (`orchestration_v2_projection_provider_threads.payload_json -> $.contextUsage`) | `usedTokens` (measured) | Normalized by T3 (`usedTokens`) | `maxTokens` reported directly (`1048576` AG: 76/76 rows; `475000` Codex: 54/98 rows) | `updated_at` + SQLite WAL `stat()` stamp |
| **Antigravity ACP** | `~/.t3/userdata/providers/antigravity/<hash>/antigravity-acp/brain/<id>/.system_generated/logs/transcript.jsonl` (74 transcripts) | `input_tokens + cache_read_tokens` | **Proven EXCLUSIVE** (`cache_read_tokens` regularly exceeds `input_tokens`, e.g. `2691` input vs `16072` cache_read) | Not in transcript line; reported in T3 `contextUsage.maxTokens` (`1048576`) | No explicit compaction event observed in sample; `transcript.jsonl` mtime |
| **Codex CLI / Desktop** | `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` (38 sessions) | `last_token_usage.input_tokens` | **Proven INCLUSIVE** (`input_tokens (21638) + output_tokens (66) == total_tokens (21704)` while `cached_input_tokens == 12928`) | `info.model_context_window` (`475000` observed) | `total_token_usage` tracks cumulative separately from `last_token_usage` |
| **Native `~/.gemini/antigravity`** | **Absent** on this machine | N/A | N/A | N/A | N/A |

## 3. Read-Only Skill & MCP Configuration Audit (Redacted Aggregates)

| Source | Configured Count | Symlinked | Notes |
| --- | --- | --- | --- |
| `~/.codex/skills` | 15 `SKILL.md` | 15 | Symlinked to `~/Documents/code/agent-skills` |
| `~/.t3/userdata/providers/antigravity/*/config/skills` | 14 `SKILL.md` | 14 | Symlinked to `~/Documents/code/agent-skills` |
| `~/.t3/userdata/providers/antigravity/*/antigravity-acp/builtin/skills` | 20 `SKILL.md` | 0 | Built-in Antigravity skills |
| `~/.cursor/skills` | 0 | 0 | None |
| **Unique canonical skills** | **35** | — | 15 shared across >1 root (deduplicated by `realpath`) |
| `~/.codex/config.toml` MCP servers | 1 (`node_repl`) | — | Configured only; actual tool-schema token cost requires controlled lab test |
| `~/.t3/userdata/providers/antigravity/*/antigravity-acp/mcp` | 1 (`t3-code`) | — | T3 orchestration bridge |
| `~/.cursor/mcp.json` | Missing | — | — |
| `~/.t3/userdata/settings.json` MCP | 0 | — | — |

**Conclusion for Runway vs Companion Repos:**
- Keep skill/MCP catalog audits and controlled tool-schema token benchmarks in `../ai-efficiency-lab` and `../agent-skills` (coordinated via a versioned JSON schema if needed later). Do **not** add a heavy skill/MCP scanner to Runway's menu-bar loop.

## 4. Implemented First Slice (Proven, Zero Extra Polling)

- **`Sources/Runway/Core/SessionModels.swift`**: Added `SessionContextUsage` (`usedTokens`, optional `maxTokens`, `provenance: .measured`, and `compactLabel` formatting e.g. `57k / 1M`, `131k / 475k`, or `48k` when `maxTokens` is unknown; non-positive values return `nil`). Added `var contextUsage: SessionContextUsage? = nil` to `AgentSession`.
- **`Sources/Runway/Core/T3CodeSessionSource.swift`**: Extended the existing read-only `statev2.sqlite` query with a `LEFT JOIN orchestration_v2_projection_provider_threads pt ON pt.provider_thread_id = t.active_provider_thread_id` and `json_valid()`-guarded extraction of `$.contextUsage.usedTokens` and `$.contextUsage.maxTokens`. Zero extra DB opens, zero extra timers, zero file scans.
- **`Sources/Runway/Views/SessionListView.swift`**: Appended `session.contextUsage?.compactLabel` to the session row metadata line (e.g. `runway · 2m · 57k / 1M`).
- **`Tests/RunwayTests/SessionContextTests.swift`**: Added Swift Testing coverage for known/unknown limit formatting, WAL-mode SQLite reads, malformed JSON resilience, WAL cache invalidation, and missing-DB handling.

## 5. Staged Plan for Future Slices (Not Yet Implemented)

1. **Direct Codex / Antigravity transcript fallback (optional)**: Only if non-T3 Codex CLI sessions need context occupancy in Runway. Must use bounded tailing + inode/size tracking and preserve the proven inclusive (Codex) vs exclusive (Antigravity) accounting split.
2. **Compaction markers**: Add only once explicit compaction events are captured in a controlled fixture; avoid heuristic-only false positives in the menu bar.
3. **Lab benchmark prompt (`../ai-efficiency-lab`)**: Run a controlled A/B session with 0 vs N enabled MCP servers and 0 vs N skills to measure actual provider-side tool-schema prompt token delta rather than estimating via `chars / 4`.
