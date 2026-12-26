"""Read-only fleet history. Checkout confirmations never enter this cache."""

from graphlib import TopologicalSorter
import logging
import threading
import time


class Reports:
    def __init__(self, read_host):
        self.read_host = read_host
        self.lock = threading.Lock()
        self.cache = {}
        self.pending = set()
        self.attempted = {}

    def refresh(self, name):
        try:
            body = self.read_host(name)
            tree = body.get("tree") or {}
            graph = tree.get("graph", {})
            parents = {}
            for line in graph.get("ancestry", []):
                commit, *older = line.split()
                parents[commit] = older
            # Reject invalid cycles before they could hide another host's graph.
            tuple(TopologicalSorter(parents).static_order())
            report = dict(local=body["local"], remote=body["remote"], parents=parents,
                          subjects=tree.get("subjects", {}), extra=graph.get("extra", []),
                          tags=graph.get("tags", tree.get("tags", {})),
                          running=tree.get("running"), fetched=time.time())
            with self.lock:
                self.cache[name] = report
        except Exception:
            logging.warning("Could not refresh Git history for %s", name)
        finally:
            with self.lock:
                self.pending.remove(name)

    def read(self, names, online, refresh=False):
        # Requests return immediately even if a remote Git fetch takes 45s.
        with self.lock:
            result = {}
            for name in names:
                last = self.attempted.get(name, 0)
                if (name in online and name not in self.pending
                        and time.time() - last >= (2 if refresh else 60)):
                    self.pending.add(name)
                    self.attempted[name] = time.time()
                    threading.Thread(target=self.refresh, args=(name,), daemon=True).start()
                report = self.cache.get(name, {})
                result[name] = dict(report, refreshing=name in self.pending,
                                    cached=name not in online or report.get("fetched", 0) < self.attempted.get(name, 0))
            return result


def combine(reports):
    """Collapse hidden paths only after taking the union of all pinned commits."""
    subjects, parents, tags, hosts = {}, {}, {}, {}
    latest = max(reports.values(), key=lambda r: r.get("fetched", 0), default={})
    remote = latest.get("remote")
    for name, report in reports.items():
        subjects.update(report.get("subjects", {}))
        for sha, older in report.get("parents", {}).items():
            parents.setdefault(sha, older)
        for sha, labels in report.get("tags", {}).items():
            tags.setdefault(sha, set()).update(labels)
        hosts[name] = {key: report.get(key) for key in ("local", "cached", "refreshing", "fetched", "generation")}
        hosts[name]["partial"] = not report.get("parents") or report.get("remote") != remote
        generation = report.get("generation") or {}
        rev = (generation.get("revision") or "").removesuffix("-dirty")
        hosts[name]["running"] = report.get("running") or rev or None
        for sha in (report.get("local"), hosts[name]["running"], *report.get("extra", [])):
            if sha:
                subjects.setdefault(sha, "")
    if remote:
        subjects.setdefault(remote, "")

    # Process parents first. A hidden commit forwards its nearest visible
    # ancestors and their distances, including both sides of a merge.
    for sha in subjects:
        parents.setdefault(sha, [])
    paths, rows = {}, []
    for sha in TopologicalSorter(parents).static_order():
        edges = {}
        for parent in parents.get(sha, []):
            for dest, count in paths[parent].items():
                edges[dest] = min(edges.get(dest, count), count)
        if sha in subjects:
            rows.append(dict(sha=sha, subject=subjects[sha], tags=sorted(tags.get(sha, [])), parents=edges))
            paths[sha] = {sha: 0}
        else:
            paths[sha] = {dest: count + 1 for dest, count in edges.items()}
    return {"hosts": hosts, "remote": remote, "cached": latest.get("cached", True), "commits": rows[::-1]}
