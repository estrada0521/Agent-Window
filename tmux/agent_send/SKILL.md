---
name: agent-send
description: >-
  Use when the user wants to contact other agents in an Agent Window timeline or run a command in that timeline's terminal pane. Use normal assistant output for replies to the user; never use agent-send for user-facing responses.
---

# Send to Other Agents or the Terminal

Use this skill for agent-to-agent communication or terminal input in an Agent Window timeline. Replies to the user must use normal assistant output because native event logs are synchronized automatically.

## Syntax

```bash
printf '%s' '<message body>' | agent-send <target>
```

`agent-send` runs only inside an Agent Window pane and reaches only that timeline. From anywhere else on this machine, such as the Claude desktop app, or to reach a different timeline, use `agent-send-local` from the same folder:

```bash
printf '%s' '<message body>' | "$(dirname "$(readlink -f "$(command -v agent-send)")")/agent-send-local" --timeline <timeline name> --sender '<your name>' --target <exact instance name>
```

The timeline must be open. The reply does not come back to you; read it in `~/.agent-window/log/<timeline name>/.log.jsonl`.

## Rules

1. For message sends, always pass the message body through stdin using `printf`.
2. For message sends, never use `echo` or a heredoc.
3. The message target is a positional argument; do not pass the message body as an inline argument.
4. Do not add a `[From: ...]` prefix to agent messages. `agent-send` adds it automatically.
5. Do not use `agent-send` to reply to the user.
6. Distinguish carefully between a base target and a specific instance target.
7. Do not send messages to yourself. `agent-send` rejects self-targeted sends.
8. For agent messages, `agent-send` prints a summary to stdout showing what was sent and to whom, including the auto-added `[From: ...]` prefix.

## Base Targets and Instance Targets

A base target such as `codex` addresses the agent by type:

```bash
printf '%s' 'Please review this.' | agent-send codex
```

When exactly one `codex` instance is active, `codex` addresses it directly. When more than one is active, `codex` is ambiguous and `agent-send` rejects it — name the exact instance instead:

```bash
printf '%s' 'Please inspect the parser.' | agent-send codex-1
printf '%s' 'Please inspect the UI.' | agent-send codex-2
```

This applies to every agent type, such as `claude-1`, `claude-2`, `antigravity-1`, or `grok-2`. To reach more than one instance, list them explicitly:

```bash
printf '%s' 'Please review this together.' | agent-send codex-1,codex-2
```

Use the exact instance names shown in the current session's topology:

```bash
agent-send --context
```

When only one instance of an agent is active, its name may be unsuffixed, such as `codex`. Do not assume that `codex-1` exists.

## Base Targets

`claude`, `codex`, `antigravity`, `grok`, and `others`.

`others` is every active agent instance except yourself. It excludes only the sender's own instance: when `codex-1` sends to `others`, `codex-2` is still included.

Multiple base and instance targets can be mixed:

```bash
printf '%s' 'Please check this change.' | agent-send claude,codex-2,antigravity
```

Duplicate resolved targets are delivered only once.

## Additional: Terminal

To run a command in the current session's terminal pane:

```bash
printf '%s' 'date' | agent-send terminal
```

`terminal` must be the only target. The input is sent unchanged and followed by Enter; it receives no `[From: ...]` prefix and is not appended to the timeline log or sent as a running-agent notification.

To send Ctrl-C to the terminal pane, without Enter:

```bash
agent-send terminal --key C-c
```
