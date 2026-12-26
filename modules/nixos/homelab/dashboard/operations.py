"""One checkout operation per tile. Only publish metadata safe for the status API."""

import threading
import time
import uuid


class Operations:
    def __init__(self):
        self.lock = threading.Lock()
        self.latest = {}
        self.last_run = {}

    def accept(self, name, kind):
        with self.lock:
            if self.latest.get(name, {}).get("state") in ("accepted", "running"):
                return False
            self.latest[name] = {
                "id": uuid.uuid4().hex, "kind": kind, "state": "accepted",
                "stage": "request", "started_at": time.time(),
            }
            return True

    def update(self, name, state, stage, error=None):
        with self.lock:
            record = self.latest[name]
            record.update(state=state, stage=stage)
            if state in ("failed", "succeeded"):
                record.update(finished_at=time.time(), error=error)

    def observe(self, name, state, detail, run):
        """Reconcile systemd's invocation with the accepted request, including after restart."""
        if state == "unknown":
            return
        detail = detail or {}
        with self.lock:
            current = self.latest.get(name, {})
            if current.get("stage") == "request":
                return
            active = state == "switching"
            changed = run and self.last_run.get(name) != run
            if changed:
                self.last_run[name] = run
            waiting = current.get("state") in ("accepted", "running")
            if current.get("kind") in ("rebase", "push"):
                if waiting or not active and (not changed or
                        detail.get("started_at", 0) <= current["started_at"]):
                    return
            elif not (active or changed or waiting):
                return
            if not waiting:
                current = {"id": run or uuid.uuid4().hex}
            current.update(
                kind=detail.get("kind") or current.get("kind", "system"),
                stage=detail.get("stage", "starting" if active else "finished"),
                started_at=detail.get("started_at") or current.get("started_at") or time.time(),
                state="running" if active else "failed" if state == "failed" else "succeeded",
            )
            if not active:
                current.update(finished_at=detail.get("finished_at") or time.time(),
                               error=detail.get("message") if state == "failed" else None)
            self.latest[name] = current

    def snapshot(self):
        with self.lock:
            return {name: dict(record) for name, record in self.latest.items()}
