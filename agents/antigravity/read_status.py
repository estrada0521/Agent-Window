from __future__ import annotations

import sqlite3
from contextlib import closing


def read_antigravity_status(path: str, conversation_id: str) -> tuple[bool, object]:
    database = path.removesuffix("-wal")
    with closing(sqlite3.connect(f"file:{database}?mode=ro", uri=True)) as connection:
        row = connection.execute(
            "SELECT not_fully_idle, last_modified_time FROM conversation_summaries WHERE conversation_id = ?",
            (conversation_id,),
        ).fetchone()
    return row is None or not row[0], row
