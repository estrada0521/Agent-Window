from __future__ import annotations

import os
import select
import threading


class NativeLogWatcher:
    def __init__(self, projector, publish_state) -> None:
        self._projector = projector
        self._publish_state = publish_state
        self._stopped = False
        self._lock = threading.Lock()
        self._kq = select.kqueue()
        self._fds: dict[tuple[str, str], int] = {}
        self._watches: dict[int, tuple[str, str]] = {}
        self._wake_r, self._wake_w = os.pipe()
        os.set_blocking(self._wake_r, False)
        os.set_blocking(self._wake_w, False)
        os.set_inheritable(self._wake_r, False)
        os.set_inheritable(self._wake_w, False)
        self._kq.control(
            [
                select.kevent(
                    self._wake_r,
                    filter=select.KQ_FILTER_READ,
                    flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR,
                )
            ],
            0,
        )

    def wake(self) -> None:
        with self._lock:
            if self._wake_w is None:
                return
            try:
                os.write(self._wake_w, b"\0")
            except BlockingIOError:
                return

    def stop(self) -> None:
        self._stopped = True
        self.wake()

    def _drain_wake(self) -> None:
        while True:
            try:
                chunk = os.read(self._wake_r, 64)
            except BlockingIOError:
                return
            if not chunk:
                return

    def _sync_bindings(self) -> None:
        wanted = self._projector.watches()
        failed_opens: list[tuple[str, OSError]] = []
        with self._lock:
            before = set(self._fds)
            for watch in before - wanted:
                self._close_locked(watch)
            for watch in wanted - before:
                try:
                    self._open_locked(watch)
                except OSError as exc:
                    failed_opens.append((watch[0], exc))
            opened = set(self._fds) - before
            changed = set(self._fds) != before
        if changed:
            self._publish_state()
        for watch in opened:
            self._changed(watch)
        for agent, exc in failed_opens:
            self._projector.failed(agent, f"watch failed: {exc}")

    def _changed(self, watch: tuple[str, str]) -> None:
        try:
            self._projector.changed(*watch)
        except Exception as exc:
            self._projector.failed(watch[0], f"projection failed: {exc}")

    def _close_locked(self, watch: tuple[str, str]) -> None:
        fd = self._fds.pop(watch)
        del self._watches[fd]
        os.close(fd)

    def _open_locked(self, watch: tuple[str, str]) -> None:
        fd = os.open(watch[1], os.O_RDONLY)
        ev = select.kevent(
            fd,
            filter=select.KQ_FILTER_VNODE,
            flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR,
            fflags=select.KQ_NOTE_WRITE | select.KQ_NOTE_EXTEND | select.KQ_NOTE_DELETE | select.KQ_NOTE_RENAME,
        )
        try:
            self._kq.control([ev], 0)
        except Exception:
            os.close(fd)
            raise
        self._fds[watch] = fd
        self._watches[fd] = watch

    def run(self) -> None:
        try:
            self._run()
        except Exception as exc:
            self._projector.report_failure(f"Native log watcher stopped: {exc}")
        finally:
            with self._lock:
                for watch in list(self._fds):
                    self._close_locked(watch)
                self._kq.close()
                os.close(self._wake_r)
                os.close(self._wake_w)
                self._wake_w = None

    def _run(self) -> None:
        self._sync_bindings()
        while not self._stopped:
            events = self._kq.control(None, 16, None)
            if self._stopped:
                return
            woke = False
            pending = []
            for event in events:
                if event.ident == self._wake_r:
                    self._drain_wake()
                    woke = True
                    continue
                pending.append(event)
            if woke:
                self._sync_bindings()
            removed: list[tuple[str, str]] = []
            for event in pending:
                with self._lock:
                    watch = self._watches.get(event.ident)
                    if not watch:
                        continue
                    if event.fflags & (select.KQ_NOTE_DELETE | select.KQ_NOTE_RENAME):
                        self._close_locked(watch)
                        removed.append(watch)
                        continue
                self._changed(watch)
            for watch in removed:
                try:
                    self._projector.removed(*watch)
                except Exception as exc:
                    self._projector.failed(watch[0], f"rebind failed: {exc}")
            if removed:
                self._sync_bindings()
