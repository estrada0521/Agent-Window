from __future__ import annotations

import json
import re
import subprocess
from pathlib import Path

from agents.process_tree import _PROBE_TIMEOUT_SEC, process_tree

DEFAULT_CONFIG_DIR = Path.home() / ".claude"


def config_dirs(pids: set[str]) -> dict[str, Path]:
    out = subprocess.run(
        ["ps", "-wwEo", "pid=,command=", "-p", ",".join(sorted(pids))],
        capture_output=True,
        text=True,
        timeout=_PROBE_TIMEOUT_SEC,
    ).stdout
    dirs: dict[str, Path] = {}
    for line in out.splitlines():
        pid, _, command = line.strip().partition(" ")
        match = re.search(r"\sCLAUDE_CONFIG_DIR=(.*?)(?=\s[A-Za-z_][A-Za-z0-9_]*=|$)", command)
        dirs[pid] = Path(match.group(1)) if match else DEFAULT_CONFIG_DIR
    return dirs


def _session_record(pane_id: str, pane_pid: str) -> tuple[Path, dict] | None:
    matches: list[tuple[Path, dict]] = []
    for pid, config_dir in config_dirs(process_tree(pane_pid)).items():
        record_path = config_dir / "sessions" / f"{pid}.json"
        if not record_path.is_file():
            continue
        try:
            record = json.loads(record_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            raise RuntimeError(f"unreadable Claude session record: {record_path}: {exc}") from exc
        if not isinstance(record, dict):
            raise RuntimeError(f"Claude session record is not an object: {record_path}")
        if str(record.get("pid") or "") != pid:
            raise RuntimeError(f"Claude session PID mismatch: {record_path}")
        tmux = str(record.get("tmux") or "").strip()
        if tmux and not tmux.endswith(f".{pane_id}"):
            continue
        matches.append((record_path, record))

    if len(matches) > 1:
        raise RuntimeError(f"multiple Claude sessions match pane {pane_id}")
    return matches[0] if matches else None


def resolve_claude_status(pane_id: str, pane_pid: str, _log_path: str) -> tuple[str, str] | None:
    match = _session_record(pane_id, pane_pid)
    return (str(match[0]), "") if match else None


def resolve_claude_session_jsonl_path(pane_id: str, pane_pid: str) -> str:
    match = _session_record(pane_id, pane_pid)
    if not match:
        return ""
    record_path, record = match
    session_id = str(record.get("sessionId") or "").strip()
    if not session_id:
        raise RuntimeError(f"Claude session record has no sessionId for pane {pane_id}")
    candidates = list((record_path.parents[1] / "projects").glob(f"*/{session_id}.jsonl"))
    if len(candidates) > 1:
        raise RuntimeError(f"multiple Claude logs match session {session_id}")
    return str(candidates[0]) if candidates else ""
