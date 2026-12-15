"""Read-only JSON summary of evf's aven tasks for the phone's Home screen widget.

GET (any path) returns active tasks, the inbox count and the manual tasks
waiting on the user. Only refs, titles, projects and priorities leave the
host: no descriptions or notes. Run per request rather than cached, since
`aven list` is fast and the widget polls at most every few minutes.
"""

import json
import os
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

AVEN = os.environ["AVEN_BIN"]
PORT = int(os.environ["AVEN_WIDGET_PORT"])


def aven_list(*filters):
    output = subprocess.run(
        [AVEN, "list", "--all-projects", "--json", *filters],
        check=True,
        capture_output=True,
        text=True,
        timeout=15,
    ).stdout
    return json.loads(output)


def summary(task):
    return {
        "ref": task["ref"],
        "title": task["title"],
        "project": task["project"],
        "priority": task["priority"],
    }


def snapshot():
    # Active epics are projects under way, not something to do next.
    active = [t for t in aven_list("--status", "active") if not t["is_epic"]]
    manual = aven_list("--status", "todo", "--metadata", "kind=manual")
    inbox = aven_list("--status", "inbox")
    return {
        "active": [summary(t) for t in active],
        "manual": [summary(t) for t in manual],
        "inbox": len(inbox),
    }


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        try:
            body, status = json.dumps(snapshot()).encode(), 200
        except (subprocess.SubprocessError, json.JSONDecodeError, KeyError) as error:
            print(f"aven query failed: {error}", file=sys.stderr)
            body, status = b'{"error": "aven query failed"}', 502
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        pass


ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
