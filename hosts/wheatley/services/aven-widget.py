"""Read-only JSON of evf's aven tasks for the phone's Home screen widgets.

Mounted under the widget API's /tasks/ prefix, which the gateway strips:

  /active   tasks under way (epics left out: they are projects)
  /manual   kind=manual tasks in todo: steps only the user can do
  /inbox    untriaged tasks
  /summary  all three in one response, for widgets that show several

Each list is {"count": N, "tasks": [{ref, title, project, priority}]}: no
descriptions or notes leave the host. Queried per request rather than cached,
since `aven list` is fast and widgets poll at most every few minutes.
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


def task_list(tasks):
    return {
        "count": len(tasks),
        "tasks": [
            {
                "ref": task["ref"],
                "title": task["title"],
                "project": task["project"],
                "priority": task["priority"],
            }
            for task in tasks
        ],
    }


def active():
    return task_list([t for t in aven_list("--status", "active") if not t["is_epic"]])


def manual():
    return task_list(aven_list("--status", "todo", "--metadata", "kind=manual"))


def inbox():
    return task_list(aven_list("--status", "inbox"))


def summary():
    return {"active": active(), "manual": manual(), "inbox": inbox()}


ROUTES = {"/active": active, "/manual": manual, "/inbox": inbox, "/summary": summary}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        route = ROUTES.get(self.path.split("?", 1)[0].rstrip("/"))
        if route is None:
            self.respond(404, {"error": "no such endpoint", "endpoints": sorted(ROUTES)})
            return
        try:
            self.respond(200, route())
        except (subprocess.SubprocessError, json.JSONDecodeError, KeyError) as error:
            print(f"aven query failed: {error}", file=sys.stderr)
            self.respond(502, {"error": "aven query failed"})

    def respond(self, status, payload):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        pass


ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
