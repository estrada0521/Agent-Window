from __future__ import annotations

import gzip
import json
from pathlib import Path
from urllib.parse import parse_qs

from server.appearance.typography import MOBILE_TEXT_SIZE
from fs.log.jsonl import log_slice, date_message_offset, message_window, search_messages, iter_log_entries_reversed
from git import repo as workspace_git
from server.timeline.file_view import render_file_view, validate_file_preview
from server.timeline.syntax import add_syntax_highlighting
from server.timeline.state import ENTRY_WINDOW_LIMIT
from server.timeline.slash_commands import public_slash_command_dicts


def _send_bytes(
    handler,
    status: int,
    body: bytes,
    *,
    content_type: str,
    cache_control: str = "no-store",
    extra_headers: dict[str, str] | None = None,
) -> None:
    compressible = len(body) >= 1024 and content_type.startswith(("text/html", "application/json"))
    use_gzip = False
    if compressible:
        for encoding in handler.headers.get("Accept-Encoding", "").split(","):
            name, _, parameters = encoding.strip().partition(";")
            if name.lower() != "gzip":
                continue
            quality = 1.0
            for parameter in parameters.split(";"):
                key, _, value = parameter.strip().partition("=")
                if key.lower() == "q":
                    try:
                        quality = float(value)
                    except ValueError:
                        quality = 0
            use_gzip = quality > 0
        if use_gzip:
            body = gzip.compress(body, compresslevel=1)
    handler.send_response(status)
    handler.send_header("Content-Type", content_type)
    if compressible:
        handler.send_header("Vary", "Accept-Encoding")
    if use_gzip:
        handler.send_header("Content-Encoding", "gzip")
    if cache_control:
        handler.send_header("Cache-Control", cache_control)
    if extra_headers:
        for key, value in extra_headers.items():
            handler.send_header(key, value)
    handler.send_header("Content-Length", str(len(body)))
    handler.end_headers()
    handler.wfile.write(body)


def _get_messages(handler, parsed, ctx) -> None:
    qs = parse_qs(parsed.query)
    if "at" in qs or "cursor" in qs:
        try:
            cursor = date_message_offset(ctx["state"].log_path, qs["at"][0]) if "at" in qs else int(qs["cursor"][0])
            if cursor < 0 or cursor > ctx["state"].log_path.stat().st_size:
                raise ValueError("Invalid cursor")
            data = message_window(
                ctx["state"].log_path, cursor=cursor,
                limit=max(1, min(ENTRY_WINDOW_LIMIT, int(qs.get("limit", ["50"])[0]))),
                before=qs.get("direction", [""])[0] == "before",
            )
            data["server_instance"] = ctx["state"].server_instance
        except (ValueError, KeyError, OverflowError):
            _send_bytes(handler, 400, b'{"error":"Invalid date"}', content_type="application/json")
            return
        except LookupError:
            _send_bytes(handler, 404, b'{"error":"No earlier messages"}', content_type="application/json")
            return
        _send_bytes(handler, 200, json.dumps(data, ensure_ascii=True).encode(), content_type="application/json")
        return
    body = ctx["state"].payload(
        limit=min(ENTRY_WINDOW_LIMIT, int(qs.get("limit", [ENTRY_WINDOW_LIMIT])[0])),
    )
    _send_bytes(handler, 200, body, content_type="application/json; charset=utf-8")


def _get_messages_search(handler, parsed, ctx) -> None:
    qs = parse_qs(parsed.query)
    query = qs.get("q", [""])[0].strip()
    if not query:
        _send_bytes(handler, 400, b'{"error":"Invalid search"}', content_type="application/json")
        return
    data = {"cursors": search_messages(ctx["state"].log_path, query)}
    _send_bytes(handler, 200, json.dumps(data, ensure_ascii=True).encode(), content_type="application/json")


def _get_native_log_entry(handler, parsed, ctx) -> None:
    context_hash = parse_qs(parsed.query).get("message", [""])[0]
    if not context_hash:
        _send_bytes(handler, 400, b'{"error":"No message"}', content_type="application/json")
        return
    entry = next((entry for entry in iter_log_entries_reversed(ctx["state"].log_path)
                  if entry.get("context_hash") == context_hash), None)
    if not entry or not entry.get("native_log_path") or entry.get("native_log_offset") is None:
        _send_bytes(handler, 404, b'{"error":"Native log unavailable"}', content_type="application/json")
        return
    try:
        with Path(entry["native_log_path"]).open("rb") as handle:
            handle.seek(entry["native_log_offset"])
            raw = handle.readline().decode("utf-8")
        json.loads(raw)
    except (OSError, ValueError):
        _send_bytes(handler, 404, b'{"error":"Native log unavailable"}', content_type="application/json")
        return
    _send_bytes(handler, 200, raw.encode("utf-8"), content_type="text/plain; charset=utf-8")


DEFAULT_TRACE_TAIL_LINES = 160


def _get_trace(handler, parsed, ctx) -> None:
    qs = parse_qs(parsed.query)
    agent = qs.get("agent", [""])[0].lower()
    tail_raw = qs.get("lines", [""])[0].strip()
    tail_lines = DEFAULT_TRACE_TAIL_LINES
    if tail_raw:
        try:
            tail_lines = max(1, min(int(tail_raw), 10_000))
        except ValueError:
            _send_bytes(handler, 400, b'{"error":"Invalid lines"}', content_type="application/json")
            return
    try:
        content_str = ctx["state"].trace_content(agent, tail_lines=tail_lines)
    except Exception as exc:
        body = json.dumps({"error": str(exc)}, ensure_ascii=True).encode("utf-8")
        _send_bytes(handler, 500, body, content_type="application/json; charset=utf-8")
        return
    body = json.dumps({"content": content_str}, ensure_ascii=True).encode("utf-8")
    _send_bytes(handler, 200, body, content_type="application/json; charset=utf-8")


def _get_file_raw(handler, parsed, ctx) -> None:
    qs = parse_qs(parsed.query)
    rel = qs.get("path", [""])[0]
    try:
        metadata = ctx["files"].raw_response_metadata(rel, handler.headers.get("Range", ""))
    except PermissionError:
        handler.send_error(403)
        return
    except FileNotFoundError:
        handler.send_error(404)
        return
    if metadata["status"] == 416:
        handler.send_response(416)
        handler.send_header("Accept-Ranges", "bytes")
        handler.send_header("Content-Range", f"bytes */{metadata['size']}")
        handler.end_headers()
        return
    handler.send_response(metadata["status"])
    handler.send_header("Content-Type", metadata["content_type"])
    handler.send_header("Cache-Control", "no-store")
    handler.send_header("Accept-Ranges", "bytes")
    if metadata["content_range"]:
        handler.send_header("Content-Range", metadata["content_range"])
    handler.send_header("Content-Length", str(metadata["length"]))
    handler.end_headers()
    ctx["files"].stream_raw_response(metadata, handler.wfile.write)


def _get_file_view(handler, parsed, ctx) -> None:
    qs = parse_qs(parsed.query)
    rel = qs.get("path", [""])[0]
    embed = qs.get("embed", [""])[0] == "1"
    force_progressive_text = qs.get("progressive", [""])[0] == "1"
    try:
        if qs.get("check", [""])[0] == "1":
            validate_file_preview(ctx["files"], rel)
            _send_bytes(handler, 200, b'{}', content_type="application/json")
            return
        preview_text_size = MOBILE_TEXT_SIZE
        requested_text_size = qs.get("agent_text_size", [""])[0].strip()
        if requested_text_size:
            preview_text_size = int(requested_text_size)
        page = render_file_view(
            ctx["files"],
            rel,
            embed=embed,
            base_path=handler.timeline_base_path,
            preview_base_theme=qs.get("base_theme", [""])[0].strip(),
            agent_text_size=preview_text_size,
            force_progressive_text=force_progressive_text,
        )
    except ValueError as exc:
        _send_bytes(handler, 415, json.dumps({"error": str(exc)}).encode("utf-8"), content_type="application/json")
        return
    except PermissionError:
        handler.send_error(403)
        return
    except FileNotFoundError:
        handler.send_error(404)
        return
    page = add_syntax_highlighting(page, filename=rel, theme=str(qs.get("base_theme", ["dark"])[0]))
    body = page.encode("utf-8")
    _send_bytes(handler, 200, body, content_type="text/html; charset=utf-8")


def _get_files_dir(handler, parsed, ctx) -> None:
    qs = parse_qs(parsed.query)
    rel = qs.get("path", [""])[0].strip()
    try:
        entries = ctx["files"].list_dir(rel)
    except PermissionError:
        _send_bytes(handler, 403, b'{"error":"Permission denied"}', content_type="application/json; charset=utf-8")
        return
    except FileNotFoundError:
        _send_bytes(handler, 404, b'{"error":"Workspace not found"}', content_type="application/json; charset=utf-8")
        return
    except NotADirectoryError:
        _send_bytes(handler, 404, b'{"error":"Directory not found"}', content_type="application/json; charset=utf-8")
        return
    except Exception as exc:
        body = json.dumps({"error": str(exc)}, ensure_ascii=True).encode("utf-8")
        _send_bytes(handler, 500, body, content_type="application/json; charset=utf-8")
        return
    body = json.dumps({"path": rel, "entries": entries}, ensure_ascii=True).encode("utf-8")
    _send_bytes(handler, 200, body, content_type="application/json; charset=utf-8")


def _get_files_search(handler, parsed, ctx) -> None:
    qs = parse_qs(parsed.query)
    query = qs.get("q", [""])[0].strip()
    limit = int(qs["limit"][0])
    try:
        files = ctx["files"].search_files(query, limit=limit)
        body = json.dumps(files, ensure_ascii=True).encode("utf-8")
    except Exception as exc:
        body = json.dumps({"error": str(exc)}, ensure_ascii=True).encode("utf-8")
        _send_bytes(handler, 500, body, content_type="application/json; charset=utf-8")
        return
    _send_bytes(handler, 200, body, content_type="application/json; charset=utf-8")


def _get_workspace_state(handler, _parsed, ctx) -> None:
    workspace = ctx["state"].workspace
    if not workspace or not Path(workspace).is_dir():
        _send_bytes(handler, 200, b'{"workspace":false,"git":false}', content_type="application/json")
        return
    try:
        tree = parse_qs(_parsed.query).get("tree", [""])[0]
        workspace_git.git_worktrees(ctx["state"].git_tree_root(tree))
        is_git = True
    except workspace_git.NotGitRepository:
        is_git = False
    except Exception as exc:
        body = json.dumps({"error": str(exc)}, ensure_ascii=True).encode()
        _send_bytes(handler, 500, body, content_type="application/json")
        return
    body = json.dumps({"workspace": True, "git": is_git}).encode()
    _send_bytes(handler, 200, body, content_type="application/json")


def _get_timeline_state(handler, _parsed, ctx) -> None:
    try:
        body = json.dumps(ctx["state"].timeline_state_payload(), ensure_ascii=True).encode("utf-8")
    except Exception as exc:
        body = json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=True).encode("utf-8")
        _send_bytes(handler, 500, body, content_type="application/json; charset=utf-8")
        return
    _send_bytes(handler, 200, body, content_type="application/json; charset=utf-8")


def _get_events(handler, _parsed, ctx) -> None:
    state = ctx["state"]
    try:
        handler.send_response(200)
        handler.send_header("Content-Type", "text/event-stream; charset=utf-8")
        handler.send_header("Cache-Control", "no-store")
        handler.send_header("Connection", "keep-alive")
        handler.end_headers()
        seen = state.event_counts()
        while not state.closed:
            events = state.wait_for_events(seen, timeout=15.0)
            if state.closed:
                break
            body = "".join(
                f"event: git\ndata: {json.dumps(kind.removeprefix('git:'))}\n\n" if kind.startswith("git:")
                else f"event: {kind}\ndata: {json.dumps(data)}\n\n"
                for kind, data in events
            ) or "event: keepalive\ndata: \n\n"
            handler.wfile.write(body.encode("utf-8"))
            handler.wfile.flush()
    except (BrokenPipeError, ConnectionResetError):
        return
    finally:
        handler.close_connection = True


def _send_git_json(handler, parsed, ctx, read) -> None:
    qs = parse_qs(parsed.query)
    arg = lambda name: qs.get(name, [""])[0].strip()
    try:
        body = json.dumps(read((ctx["state"].git_repository_root(arg("repo")) if "repo" in qs else ctx["state"].git_tree_root(arg("tree"))), arg), ensure_ascii=True).encode("utf-8")
    except LookupError as exc:
        body = json.dumps({"error": str(exc)}, ensure_ascii=True).encode("utf-8")
        _send_bytes(handler, 404, body, content_type="application/json; charset=utf-8")
        return
    except Exception as exc:
        body = json.dumps({"error": str(exc)}, ensure_ascii=True).encode("utf-8")
        _send_bytes(handler, 500, body, content_type="application/json; charset=utf-8")
        return
    _send_bytes(handler, 200, body, content_type="application/json; charset=utf-8")


def _get_git_overview(handler, parsed, ctx) -> None:
    _send_git_json(handler, parsed, ctx, lambda root, arg: workspace_git.git_overview(
        root,
        offset=int(arg("offset") or "0"),
        limit=int(arg("limit") or "50"),
        include_commits=arg("summary").lower() not in ("1", "true", "yes"),
    ))


def _get_git_repository(handler, parsed, ctx) -> None:
    path = parse_qs(parsed.query).get("path", [""])[0]
    try:
        handler._send_json(200, {"action": ctx["state"].repository_action(path)})
    except Exception as exc:
        handler._send_json(400, {"error": str(exc)})


def _get_git_worktrees(handler, parsed, ctx) -> None:
    state = ctx["state"]
    try:
        repositories = []
        worktrees = []
        for root in [state.workspace, *state.repository_roots()]:
            rel = str(Path(root).relative_to(state.workspace))
            rel = "" if rel == "." else rel
            try:
                trees = workspace_git.git_worktrees(root)
            except workspace_git.NotGitRepository:
                if rel:
                    raise
                continue
            repositories.append({"path": rel, "root": root})
            linked = sorted(trees[1:], key=lambda tree: (Path(tree["path"]) / ".git").stat().st_birthtime, reverse=True)
            worktrees.extend({**tree, "path": "" if tree["path"] == state.workspace else tree["path"], "repo": rel}
                             for tree in [trees[0], *linked])
        follow = state.last_changed_git_tree()
        handler._send_json(200, {"repositories": repositories, "worktrees": worktrees,
                                 "followTree": follow if any(tree["path"] == follow for tree in worktrees) else None})
    except Exception as exc:
        handler._send_json(500, {"error": str(exc)})


def _get_log_slice(handler, parsed, ctx) -> None:
    qs = parse_qs(parsed.query)
    try:
        body = log_slice(
            ctx["state"].log_path,
            start_hash=qs.get("from", [""])[0].strip(),
            end_hash=qs.get("to", [""])[0].strip(),
        )
    except LookupError as exc:
        body = json.dumps({"error": str(exc)}, ensure_ascii=True).encode("utf-8")
        _send_bytes(handler, 404, body, content_type="application/json; charset=utf-8")
        return
    _send_bytes(handler, 200, body, content_type="application/x-ndjson; charset=utf-8")


def _get_git_diff_files(handler, parsed, ctx) -> None:
    _send_git_json(handler, parsed, ctx, lambda root, arg: workspace_git.git_diff_files(
        root, commit_hash=arg("hash"), scope=arg("scope"),
    ))


def _get_git_file_diff(handler, parsed, ctx) -> None:
    _send_git_json(handler, parsed, ctx, lambda root, arg: workspace_git.git_file_diff(
        root,
        path=arg("path"),
        old_path=arg("old_path"),
        commit_hash=arg("hash"),
        untracked=arg("untracked") == "1",
        scope=arg("scope"),
    ))


def _get_git_commit_info(handler, parsed, ctx) -> None:
    _send_git_json(handler, parsed, ctx, lambda root, arg: workspace_git.git_commit_info(root, commit_hash=arg("hash")))


def _get_git_worktree_stat(handler, parsed, ctx) -> None:
    _send_git_json(handler, parsed, ctx, lambda root, _arg: {"stat": workspace_git.git_worktree_stat(root)})


def _get_slash_commands(handler, _parsed, ctx) -> None:
    del ctx
    body = json.dumps({"commands": public_slash_command_dicts()}, ensure_ascii=True).encode("utf-8")
    _send_bytes(handler, 200, body, content_type="application/json; charset=utf-8")


_GET_ROUTES = {
    "/messages": _get_messages,
    "/messages-search": _get_messages_search,
    "/native-log-entry": _get_native_log_entry,
    "/log-slice": _get_log_slice,
    "/trace": _get_trace,
    "/file-raw": _get_file_raw,
    "/file-view": _get_file_view,
    "/files-search": _get_files_search,
    "/files-dir": _get_files_dir,
    "/workspace-state": _get_workspace_state,
    "/timeline-state": _get_timeline_state,
    "/events": _get_events,
    "/git-overview": _get_git_overview,
    "/git-diff-files": _get_git_diff_files,
    "/git-file-diff": _get_git_file_diff,
    "/git-commit-info": _get_git_commit_info,
    "/git-worktree-stat": _get_git_worktree_stat,
    "/git-worktrees": _get_git_worktrees,
    "/git-repository": _get_git_repository,
    "/slash-commands": _get_slash_commands,
}
JSON_GET_PATHS = frozenset(_GET_ROUTES) - {"/file-raw", "/file-view", "/events"}


def dispatch_get_read_route(handler, parsed, ctx) -> bool:
    route = _GET_ROUTES.get(parsed.path)
    if route is None:
        return False
    route(handler, parsed, ctx)
    return True
