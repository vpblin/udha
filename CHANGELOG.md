# Mac feature set

Everything here is on top of upstream 3c948785875a610a38e18ce2ddf5fb59500ff8eb. Use a separate macOS user for an isolated trial.

## Changes to try

- **Brain and Connections** — Choose a project folder and grant individual clients access to specific sources. Live reads use this Mac’s authorized connections. Saved Slack workspaces default to metadata only. The optional archive view requires a separately configured context tool.
- **Memory and Rules** — Review project notes, recovery drafts, lessons and agent handoffs. Edit rule files (`CLAUDE.md`, `AGENTS.md`, or `HOWTOWORK.md` with a `howtowork/` folder) and review changes before saving. A handoff between Claude and Codex uses the closest permission mode that isn’t looser.
- **Workflow and Token Saver** — Plan tasks, set agent permissions, review progress, recover encrypted snapshots and control how much context agents receive.
- **Planner and Time** — Plan by day or week, connect Todoist and Linear, draft plans with your Ollama server, record time manually and view Toggl entries.
- **Session isolation** — `tmux kill-server` run inside one session no longer ends the others. Stopped Claude and Codex sessions can be resumed from their page.
- **Sessions and Machines** — Run typed shell commands, open project memory from a session and browse or start remote tmux sessions with an existing SSH alias. Direct SSH needs a verified host key and tmux on the remote shell’s PATH.
- **Inbox** — Browse Slack channels and ask questions about selected evidence. Check what you select before sending it to Claude.
- **Meetings** — Use local Gemma transcription through Ollama on fresh installs, retain older Scribe settings, retry chunks that failed before the meeting ended (when audio recordings are kept) and optionally browse Meetily. The local model must be installed separately.
- **Google Meet** — See [Udha Meet setup](Udha%20Meet/README.md) for the optional Chrome extension and Mac recording companion. It imports speaker-labelled captions independently of Ollama.

## Scope and verification

No phone or tablet client or relay change is included. Files shared with `udha-agent` change too: logs, status feeds and attachments move from `/tmp/udha` to `~/.udha/runtime`, and session isolation applies there as well. Sessions already running keep their old status folder until they restart, and Udha keeps reading it.

New installs transcribe meetings with Ollama instead of ElevenLabs. Existing installs keep their settings. Captions still use ElevenLabs and its key.

AI use outside meetings and video captions: Planner can draft with your configured Ollama server, Ask Inbox sends the messages you select to Claude, and the optional archive view runs a separate tool that isn't included. The session-status pipeline doesn't call a model.

Checks, from the project root:

```sh
python3 tests/attention_mcp_test.py
bash tests/project-memory/check.sh
bash tests/rules/check.sh
(cd "Udha Meet" && bash build.sh && bash check.sh)
swift build --package-path udha-agent
```

The memory check needs a checkout inside your home folder. The checks use simulated Meet calls and synthetic audio. Live Chrome capture, signed distribution, remote SSH logins and third-party accounts still need a hands-on test.
