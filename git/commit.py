from __future__ import annotations

import subprocess
from pathlib import Path
from typing import Callable


class CommitAnnouncer:
    def __init__(self, workspace: str, announce: Callable[[dict], None]) -> None:
        self.workspace = workspace
        self._announce = announce
        self._path: Path | None = None
        self._last_entry: bytes | None = None

    def _git(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            ["git", "-C", self.workspace, *args],
            capture_output=True, text=True, timeout=2, check=False,
        )

    def _read_reflog(self) -> bytes | None:
        if self._path is None:
            result = self._git("rev-parse", "--path-format=absolute", "--git-path", "logs/HEAD")
            if result.returncode != 0:
                if "not a git repository" in result.stderr:
                    return None
                raise RuntimeError(result.stderr.strip())
            self._path = Path(result.stdout.strip())
        try:
            return self._path.read_bytes()
        except FileNotFoundError:
            if self._last_entry:
                raise RuntimeError("HEAD reflog disappeared; reload Hub to resume commit tracking")
            result = self._git("rev-parse", "--verify", "--quiet", "HEAD")
            if result.returncode == 1:
                return None
            if result.returncode != 0:
                raise RuntimeError(result.stderr.strip())
            raise RuntimeError("HEAD reflog unavailable")

    def adopt_baseline(self) -> None:
        self._last_entry = _last_entry(self._read_reflog() or b"")

    def observe(self) -> None:
        if self._last_entry is None:
            raise RuntimeError("Commit tracking not initialized; reload Hub to resume")
        data = self._read_reflog()
        if data is None:
            return
        start = data.rfind(self._last_entry) + len(self._last_entry) if self._last_entry else 0
        if start < len(self._last_entry):
            self._last_entry = _last_entry(data)
            raise RuntimeError("HEAD reflog lost the last announced entry; announcing from its end")
        *lines, _incomplete = data[start:].split(b"\n")
        for line in lines:
            record, _separator, message = line.partition(b"\t")
            commit_hash = record.split(b" ", 2)[1].decode("ascii")
            self._announce({"hash": commit_hash, "short": commit_hash[:7], "message": message.decode("utf-8")})
            self._last_entry = line + b"\n"


def _last_entry(data: bytes) -> bytes:
    complete = data[:data.rfind(b"\n") + 1]
    return complete[complete.rfind(b"\n", 0, -1) + 1:]
