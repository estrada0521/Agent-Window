from __future__ import annotations

import sqlite3
from contextlib import closing


def read_antigravity_status(path: str, conversation_id: str) -> tuple[bool, object]:
    database = path.removesuffix("-wal")
    with closing(sqlite3.connect(f"file:{database}?mode=ro", uri=True)) as connection:
        row = connection.execute(
            "SELECT status, last_modified_time FROM conversation_summaries WHERE conversation_id = ?",
            (conversation_id,),
        ).fetchone()
    return row is None or row[0] == "CASCADE_RUN_STATUS_IDLE", row
