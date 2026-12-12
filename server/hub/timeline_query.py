from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from fs.log.meta import (
    read_log_meta_file,
    log_workspace_claims,
)
from fs.log.paths import (
    LOG_FILENAME,
    META_FILENAME,
    agent_window_log_root,
    log_jsonl_path,
    normalize_workspace,
    workspace_timeline_path,
)
from fs.log.jsonl import iter_log_entries_reversed


@dataclass(frozen=True)
class LiveTimelines:
    workspaces: dict[str, str]
    state: str
    detail: str = ""


def _compact_message_preview(entry: dict[str, Any]) -> dict[str, str | bool]:
    sender = entry["sender"]
    if sender == "system" and not entry.get("external"):
        return {"sender": "", "text": "", "revision": ""}
    message = entry["message"].strip()
    if not message:
        return {"sender": "", "text": "", "revision": ""}
    if not entry.get("external"):
        message = re.sub(r"^\[From:\s*[^\]]+\]\s*", "", message, flags=re.IGNORECASE)
    compact = re.sub(r"\s+", " ", message)
    compact = compact.strip()
    compact = compact[:140].rstrip()
    if not compact:
        return {"sender": "", "text": "", "revision": ""}
    context_hash = entry["context_hash"]
    revision = f"{context_hash}:{entry['native_log_offset']}" if "native_log_offset" in entry else context_hash
    return {"sender": sender, "text": compact, "revision": revision, "external": bool(entry.get("external"))}


def latest_message_preview(log_path: Path) -> dict[str, str | bool]:
    for entry in iter_log_entries_reversed(log_path):
        preview = _compact_message_preview(entry)
        if preview["text"]:
            return preview
    return {"sender": "", "text": "", "revision": ""}


def build_timeline_record(*, name: str, workspace: str) -> dict:
    preview = latest_message_preview(log_jsonl_path(name))
    return {
        "name": name,
        "workspace": workspace,
        "timeline_url": workspace_timeline_path(workspace) + "/",
        "latest_message_sender": preview["sender"],
        "latest_message_preview": preview["text"],
        "latest_message_revision": preview["revision"],
        "latest_message_external": preview.get("external", False),
    }


def live_tmux_sessions_query(hub: Any) -> tuple[dict[str, tuple[str, int]], str, str]:
    result = hub.tmux_run(
        ["list-sessions", "-F", "#{session_name}\t#{session_created}\t#{session_path}"]
    )
    if result.timed_out:
        return {}, "unhealthy", "tmux list-sessions timed out"
    if result.returncode != 0:
        stderr = result.stderr.strip()
        if "no server running" in stderr or "No such file or directory" in stderr:
            return {}, "ok", ""
        return {}, "unhealthy", stderr or f"tmux list-sessions failed (exit {result.returncode})"

    workspace_to_tmux: dict[str, tuple[str, int]] = {}
    for raw_line in result.stdout.splitlines():
        fields = raw_line.split("\t", 2)
        if len(fields) != 3:
            return {}, "unhealthy", f"tmux list-sessions returned unreadable output: {raw_line!r}"
        tmux_name, created_raw, workspace = fields
        tmux_name = tmux_name.strip()
        workspace = workspace.strip()
        if not tmux_name or not workspace or not created_raw.isdigit():
            return {}, "unhealthy", f"tmux list-sessions returned unreadable output: {raw_line!r}"
        workspace_to_tmux.setdefault(
            normalize_workspace(workspace),
            (tmux_name, int(created_raw)),
        )
    return workspace_to_tmux, "ok", ""


def live_timelines_query(hub: Any) -> LiveTimelines:
    claims = log_workspace_claims()
    workspace_to_tmux, state, detail = live_tmux_sessions_query(hub)
    if state != "ok":
        return LiveTimelines({}, state, detail)
    live = sorted(
        (
            (workspace_to_tmux[normalized][1], name, workspace)
            for normalized, (name, workspace) in claims.items()
            if normalized in workspace_to_tmux
        ),
        reverse=True,
    )
    return LiveTimelines({name: workspace for _created, name, workspace in live}, "ok")


def active_timeline_records(live: LiveTimelines) -> list[dict]:
    return [build_timeline_record(name=name, workspace=workspace) for name, workspace in live.workspaces.items()]


def archived_timeline_records(live: LiveTimelines) -> list[dict]:
    root = agent_window_log_root()
    if not root.is_dir():
        return []
    timelines: list[tuple[float, dict]] = []
    for entry in root.iterdir():
        if not entry.is_dir() or entry.name in live.workspaces:
            continue
        meta = read_log_meta_file(entry / META_FILENAME)
        record = build_timeline_record(name=entry.name, workspace=meta["workspace"])
        record["has_agents"] = bool(meta["agents"])
        timelines.append(((entry / LOG_FILENAME).stat().st_mtime, record))
    timelines.sort(key=lambda item: item[0], reverse=True)
    return [record for _mtime, record in timelines]
