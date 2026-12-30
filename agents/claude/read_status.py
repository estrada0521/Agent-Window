from __future__ import annotations

import json
from pathlib import Path


def read_claude_status(path: str, _key: str) -> tuple[bool, object] | None:
    text = Path(path).read_text(encoding="utf-8")
    if not text:
        return None
    status = json.loads(text).get("status")
    if status is None:
        return None
    return status in ("idle", "shell"), status
