# Agent history archive

From a logged-in macOS account, run `python3 Scripts/agent-history/install.py` from the repository root. It copies the archive script into `~/.local/share/agent-history` and registers a user LaunchAgent for 03:15 local time daily. Reinstalling updates the script and preserves the archive database. The installer sets up the archive only. For native retention, set Claude Code's `cleanupPeriodDays` to 190, set `history.persistence = "save-all"` without a size cap in both Codex configurations, and set Gemini CLI's `general.sessionRetention.enabled` to false.

To capture immediately, run `launchctl kickstart "gui/$(id -u)/local.tyhal.agent-history"`. Check `daily.log` for a completion line and `errors.log` for failures in the archive directory.

## What the archive saves

| Agent | Local data captured |
| --- | --- |
| Claude Code | Project transcript JSONL files and the prompt history JSONL if present |
| Codex | Prompt history, active and archived session JSONL files, and the session index from both profiles |
| Gemini CLI | Chat JSON files under the local project cache |
| Antigravity | Conversation and conversation-summary SQLite databases from standalone CLI and T3 provider stores |
| T3 Code | The main state database for each local T3 profile, including thread history and other state stored in that database |
| Cursor | Project transcripts and selected chat records from its global database |
| OpenCode | The local OpenCode SQLite database |
| Copilot | CLI session event logs and local editor chat session files in matching workspace storage |

Depending on the app, conversation data can contain prompts, replies, tool calls and output, code excerpts, timestamps, and project paths. The script copies whole databases where listed, except for Cursor's filtered export. Remote-only chats, separate attachments and caches, and Grok are outside the capture scope. A daily snapshot can miss conversations removed before it runs.

The archive stores compressed, deduplicated file blocks and records each version's original relative path and capture time. Versions expire 190 days after their last capture. SQLite reuses freed pages, so the archive file can retain its peak size.

## Recovery

This repository stores the script and installer. The history itself lives in `~/.local/share/agent-history/archive.sqlite`. To recover after disk loss, keep a separate private backup of that database. Use SQLite's online backup command for a consistent copy, including while the LaunchAgent is active.

```sh
cd ~/.local/share/agent-history
sqlite3 archive.sqlite ".backup '/path/to/private-backup/agent-history.sqlite'"
sqlite3 -readonly archive.sqlite "SELECT path, datetime(stamp,'unixepoch','localtime') FROM versions ORDER BY stamp DESC"
```

On a replacement Mac, place the recovered database at the archive path before the first capture and run the installer. To extract a single archived file, run the command below with a new output path. Append an optional Unix timestamp to select the latest version at or before that time.

```sh
/usr/bin/python3 ~/.local/share/agent-history/history.py .codex/history.jsonl ~/recovered-history.jsonl
```

Run extraction between captures. Restored files are available for inspection or app-specific recovery. Keep the database out of Git because it contains private conversation data.
