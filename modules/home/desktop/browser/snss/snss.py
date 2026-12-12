"""Read and edit Chromium/Brave SNSS session files (Session_*, Tabs_*).

An SNSS file is an append-only command log: the state is whatever replaying
every record produces. So the file is handled at two levels:

* a lossless layer (read_snss/write_snss) that keeps every record, known or
  not, byte for byte;
* a model (build_session) that replays the known records into
  windows -> tabs -> navigations for inspection.

Edits never regenerate the file from the model: they append new records to
the original log (a "close tab" is a new TabClosed record), so whatever this
tool does not understand survives untouched.

Layout (little-endian): b"SNSS", int32 version (1 plain, 2 encrypted, 3 with
an initial-state marker), then records of uint16 size (counting the id byte),
uint8 id, size-1 payload bytes. Timestamps are int64 microseconds since
1601-01-01. Ids and layouts were checked against Brave 1.100 session files;
those marked "unverified" are not present in them and follow Chromium's
session_service_commands.cc from memory.
"""

import argparse
import datetime
import json
import os
import struct
import sys
import time
from pathlib import Path
from urllib.parse import urlsplit

MAGIC = b"SNSS"
VERSIONS = (1, 3)
MAX_PAYLOAD = 0xFFFF - 1
WEBKIT_EPOCH = datetime.datetime(1601, 1, 1, tzinfo=datetime.timezone.utc)
DEFAULT_DIR = "~/.config/BraveSoftware/Brave-Browser/Default/Sessions"

# Session_* command ids.
TAB_WINDOW = 0
TAB_INDEX = 2
PRUNE_BACK = 5
NAVIGATION = 6
SELECTED_NAVIGATION = 7
SELECTED_TAB = 8
WINDOW_TYPE = 9
PINNED = 12
WINDOW_BOUNDS = 14
TAB_CLOSED = 16
WINDOW_CLOSED = 17
ACTIVE_WINDOW = 20
LAST_ACTIVE = 21
PRUNE_FRONT = 11
TAB_GROUP = 25
STORAGE = 19
EXTRA_TAB = 33
EXTRA_WINDOW = 34
MARKER = 255
# Pickle(id, string) commands: name by id.
STRING_COMMANDS = {13: "extension_app_id", 15: "window_app_name", 23: "window_workspace",
                   28: "tab_guid", 31: "window_user_title"}
WINDOW_TYPES = {0: "normal", 1: "popup", 2: "app", 3: "devtools", 4: "app_popup", 5: "picture_in_picture"}
SHOW_STATES = {0: "default", 1: "normal", 2: "minimized", 3: "maximized", 4: "inactive", 5: "fullscreen"}

TYPED_TRANSITION = 0x30000001  # typed, chain start+end


class SnssError(Exception):
    pass


class Command:
    __slots__ = ("id", "payload")

    def __init__(self, command_id, payload):
        self.id = command_id
        self.payload = bytes(payload)


def read_snss(data):
    """Return (version, commands, trailing_bytes). Trailing bytes are an
    incomplete record at the end, e.g. the browser was mid-write."""
    if len(data) < 8 or data[:4] != MAGIC:
        raise SnssError("not an SNSS file")
    (version,) = struct.unpack_from("<i", data, 4)
    if version == 2:
        raise SnssError("encrypted SNSS file (version 2) is not supported")
    if version not in VERSIONS:
        raise SnssError(f"unsupported SNSS version {version}")
    commands = []
    pos, end = 8, len(data)
    while pos + 2 <= end:
        (size,) = struct.unpack_from("<H", data, pos)
        if size == 0 or pos + 2 + size > end:
            break
        commands.append(Command(data[pos + 2], data[pos + 3:pos + 2 + size]))
        pos += 2 + size
    return version, commands, end - pos


def write_snss(version, commands):
    out = bytearray(MAGIC + struct.pack("<i", version))
    for command in commands:
        if len(command.payload) > MAX_PAYLOAD:
            raise SnssError(f"command {command.id} payload too large ({len(command.payload)} bytes)")
        out += struct.pack("<H", len(command.payload) + 1)
        out.append(command.id)
        out += command.payload
    return bytes(out)


class Reader:
    """Sequential reader for Chromium pickle fields (4-byte aligned)."""

    def __init__(self, data, pos=0):
        self.data = data
        self.pos = pos

    def left(self):
        return len(self.data) - self.pos

    def _take(self, fmt):
        value = struct.unpack_from(fmt, self.data, self.pos)[0]
        self.pos += struct.calcsize(fmt)
        return value

    def i32(self):
        return self._take("<i")

    def i64(self):
        return self._take("<q")

    def string(self):
        length = self.i32()
        if length < 0 or length > self.left():
            raise SnssError("bad string length")
        value = self.data[self.pos:self.pos + length]
        self.pos += (length + 3) // 4 * 4
        return value

    def string16(self):
        length = self.i32()
        if length < 0 or 2 * length > self.left():
            raise SnssError("bad string16 length")
        value = self.data[self.pos:self.pos + 2 * length].decode("utf-16-le", "replace")
        self.pos += (2 * length + 3) // 4 * 4
        return value


def pack_string(value):
    raw = value if isinstance(value, bytes) else value.encode()
    return struct.pack("<i", len(raw)) + raw + b"\0" * (-len(raw) % 4)


def pack_string16(value):
    raw = value.encode("utf-16-le")
    return struct.pack("<i", len(value.encode("utf-16-le")) // 2) + raw + b"\0" * (-len(raw) % 4)


def pickle(body):
    return struct.pack("<I", len(body)) + body


def webkit_to_iso(microseconds):
    if not microseconds:
        return None
    try:
        return (WEBKIT_EPOCH + datetime.timedelta(microseconds=microseconds)).isoformat()
    except OverflowError:
        return None


def now_webkit():
    delta = datetime.datetime.now(datetime.timezone.utc) - WEBKIT_EPOCH
    return delta // datetime.timedelta(microseconds=1)


def decode_navigation(payload):
    """Decode an UpdateTabNavigation payload (also Tabs_* id 1)."""
    try:
        reader = Reader(payload)
        pickle_size = struct.unpack_from("<I", payload)[0]
        reader.pos = 4
        nav = {"tab_id": reader.i32(), "index": reader.i32(),
               "url": reader.string().decode("utf-8", "replace"), "title": reader.string16()}
        nav["page_state_bytes"] = len(reader.string())
        nav["transition"] = reader.i32()
        nav["type_mask"] = reader.i32()
        # Fields below were added over the years: stop quietly where an older
        # file ends instead of rejecting the whole entry.
        for key, read in (("referrer_url", lambda: reader.string().decode("utf-8", "replace")),
                          ("referrer_policy", reader.i32),
                          ("original_request_url", lambda: reader.string().decode("utf-8", "replace")),
                          ("overriding_user_agent", lambda: bool(reader.i32())),
                          ("timestamp_us", reader.i64),
                          ("search_terms", reader.string16),
                          ("http_status", reader.i32)):
            if reader.pos >= min(len(payload), 4 + pickle_size):
                break
            nav[key] = read()
        nav["timestamp"] = webkit_to_iso(nav.get("timestamp_us", 0))
        nav["tail"] = payload[reader.pos:].hex()
        return nav
    except (struct.error, SnssError):
        return None


def encode_navigation(tab_id, index, url, title="", tail=b"\0" * 36):
    """Build an UpdateTabNavigation payload with an empty page state, which
    Chromium rebuilds from the URL when restoring."""
    body = b"".join([
        struct.pack("<ii", tab_id, index), pack_string(url), pack_string16(title), pack_string(b""),
        struct.pack("<ii", TYPED_TRANSITION, 0), pack_string(b""), struct.pack("<i", 0), pack_string(url),
        struct.pack("<iq", 0, now_webkit()), pack_string16(""), struct.pack("<i", 0), tail])
    return pickle(body)


def decode_command(command):
    """Return (name, fields) for a known Session_* command, else ("unknown", {})."""
    cid, payload = command.id, command.payload
    try:
        if cid == TAB_WINDOW:
            window_id, tab_id = struct.unpack("<ii", payload)
            return "tab_window", {"window_id": window_id, "tab_id": tab_id}
        if cid == TAB_INDEX:
            tab_id, index = struct.unpack("<ii", payload)
            return "tab_index", {"tab_id": tab_id, "index": index}
        if cid in (PRUNE_BACK, PRUNE_FRONT):
            tab_id, count = struct.unpack("<ii", payload)
            return ("prune_back" if cid == PRUNE_BACK else "prune_front"), {"tab_id": tab_id, "count": count}
        if cid == NAVIGATION:
            nav = decode_navigation(payload)
            return ("navigation", nav) if nav else ("unknown", {})
        if cid == SELECTED_NAVIGATION:
            tab_id, index = struct.unpack("<ii", payload)
            return "selected_navigation", {"tab_id": tab_id, "index": index}
        if cid == SELECTED_TAB:
            window_id, index = struct.unpack("<ii", payload)
            return "selected_tab", {"window_id": window_id, "index": index}
        if cid == WINDOW_TYPE:
            window_id, kind = struct.unpack("<ii", payload)
            return "window_type", {"window_id": window_id, "type": WINDOW_TYPES.get(kind, kind)}
        if cid == PINNED:
            tab_id, pinned = struct.unpack("<ii", payload)
            return "pinned", {"tab_id": tab_id, "pinned": bool(pinned & 0xFF)}
        if cid == WINDOW_BOUNDS:
            window_id, x, y, width, height, state = struct.unpack("<6i", payload)
            return "window_bounds", {"window_id": window_id, "x": x, "y": y, "width": width,
                                     "height": height, "show_state": SHOW_STATES.get(state, state)}
        if cid in (TAB_CLOSED, WINDOW_CLOSED):  # unverified
            item_id, _, when = struct.unpack("<iiq", payload)
            return ("tab_closed" if cid == TAB_CLOSED else "window_closed"), {"id": item_id, "time_us": when}
        if cid == ACTIVE_WINDOW:
            return "active_window", {"window_id": struct.unpack("<i", payload)[0]}
        if cid == LAST_ACTIVE:
            tab_id, _, when = struct.unpack("<iiq", payload)
            return "last_active", {"tab_id": tab_id, "time_us": when, "time": webkit_to_iso(when)}
        if cid == STORAGE:
            reader = Reader(payload, 4)
            return "storage", {"tab_id": reader.i32(), "guid": reader.string().decode("utf-8", "replace")}
        if cid == 32:
            window_id, flag = struct.unpack("<ii", payload)
            return "window_all_workspaces", {"window_id": window_id, "all_workspaces": bool(flag & 0xFF)}
        if cid == TAB_GROUP:
            (tab_id,) = struct.unpack_from("<i", payload)
            group = payload[4:]
            return "tab_group", {"tab_id": tab_id, "group": group.hex() if any(group) else None}
        if cid in STRING_COMMANDS:
            reader = Reader(payload, 4)
            return STRING_COMMANDS[cid], {"id": reader.i32(), "value": reader.string().decode("utf-8", "replace")}
        if cid in (EXTRA_TAB, EXTRA_WINDOW):
            reader = Reader(payload, 4)
            return ("tab_extra" if cid == EXTRA_TAB else "window_extra"), {
                "id": reader.i32(), "key": reader.string().decode("utf-8", "replace"),
                "value": reader.string().decode("utf-8", "replace")}
        if cid == MARKER:
            return "initial_state_marker", {}
    except (struct.error, SnssError):
        pass
    return "unknown", {}


def build_session(commands):
    """Replay Session_* commands into {"windows": [...], "tabs": {...}}."""
    tabs, windows = {}, {}
    active_window = None

    def tab(tab_id):
        return tabs.setdefault(tab_id, {"id": tab_id, "window_id": None, "index": None, "pinned": False,
                                        "group": None, "selected_navigation": None, "last_active": None,
                                        "navigations": {}, "extra": {}})

    def window(window_id):
        return windows.setdefault(window_id, {"id": window_id, "type": None, "bounds": None, "selected_tab": None,
                                              "title": None, "app_name": None, "workspace": None,
                                              "all_workspaces": None, "extra": {}})

    unknown = {}
    for command in commands:
        name, f = decode_command(command)
        if name == "tab_window":
            tab(f["tab_id"])["window_id"] = f["window_id"]
            window(f["window_id"])
        elif name == "tab_index":
            tab(f["tab_id"])["index"] = f["index"]
        elif name == "navigation":
            nav = {k: v for k, v in f.items() if k not in ("tab_id", "index", "timestamp_us")}
            tab(f["tab_id"])["navigations"][f["index"]] = nav
        elif name == "selected_navigation":
            tab(f["tab_id"])["selected_navigation"] = f["index"]
        elif name == "prune_back":
            nav = tab(f["tab_id"])["navigations"]
            for index in [i for i in nav if i >= f["count"]]:
                del nav[index]
        elif name == "prune_front":
            record = tab(f["tab_id"])
            kept = [nav for index, nav in sorted(record["navigations"].items()) if index >= f["count"]]
            record["navigations"] = {i: nav for i, nav in enumerate(kept)}
            if record["selected_navigation"] is not None:
                record["selected_navigation"] = max(0, record["selected_navigation"] - f["count"])
        elif name == "pinned":
            tab(f["tab_id"])["pinned"] = f["pinned"]
        elif name == "tab_group":
            tab(f["tab_id"])["group"] = f["group"]
        elif name == "last_active":
            tab(f["tab_id"])["last_active"] = f["time"]
        elif name == "storage":
            tab(f["tab_id"])["storage_id"] = f["guid"]
        elif name == "tab_guid":
            tab(f["id"])["guid"] = f["value"]
        elif name == "extension_app_id":
            tab(f["id"])["extension_app_id"] = f["value"]
        elif name == "tab_extra":
            tab(f["id"])["extra"][f["key"]] = f["value"]
        elif name == "tab_closed":
            tabs.pop(f["id"], None)
        elif name == "window_closed":
            windows.pop(f["id"], None)
            for tab_id in [t for t, r in tabs.items() if r["window_id"] == f["id"]]:
                del tabs[tab_id]
        elif name == "window_type":
            window(f["window_id"])["type"] = f["type"]
        elif name == "window_bounds":
            window(f["window_id"])["bounds"] = {k: f[k] for k in ("x", "y", "width", "height", "show_state")}
        elif name == "selected_tab":
            window(f["window_id"])["selected_tab"] = f["index"]
        elif name == "active_window":
            active_window = f["window_id"]
        elif name == "window_user_title":
            window(f["id"])["title"] = f["value"]
        elif name == "window_app_name":
            window(f["id"])["app_name"] = f["value"]
        elif name == "window_workspace":
            window(f["id"])["workspace"] = f["value"]
        elif name == "window_all_workspaces":
            window(f["window_id"])["all_workspaces"] = f["all_workspaces"]
        elif name == "window_extra":
            window(f["id"])["extra"][f["key"]] = f["value"]
        elif name == "unknown":
            unknown[command.id] = unknown.get(command.id, 0) + 1

    for record in tabs.values():
        record["navigations"] = [dict(index=i, **nav) for i, nav in sorted(record["navigations"].items())]
        selected = record["selected_navigation"]
        navs = record["navigations"]
        record["current"] = next((n for n in navs if n["index"] == selected), navs[-1] if navs else None)
    result = []
    for window_id, record in sorted(windows.items()):
        members = sorted((t for t in tabs.values() if t["window_id"] == window_id),
                         key=lambda t: (t["index"] is None, t["index"]))
        record["active"] = window_id == active_window
        record["tabs"] = members
        result.append(record)
    orphans = [t for t in tabs.values() if t["window_id"] not in windows]
    return {"windows": result, "orphan_tabs": orphans, "unknown_commands": unknown}


def build_tab_restore(commands):
    """Group a Tabs_* file's navigation records (id 1) by restored-tab id.
    Other ids are only counted: their layout is not decoded."""
    entries, other = {}, {}
    for command in commands:
        if command.id == 1:
            nav = decode_navigation(command.payload)
            if nav:
                entries.setdefault(nav["tab_id"], []).append(nav)
                continue
        other[command.id] = other.get(command.id, 0) + 1
    tabs = [{"id": tab_id, "navigations": sorted(navs, key=lambda n: n["index"])}
            for tab_id, navs in entries.items()]
    for tab in tabs:
        tab["current"] = tab["navigations"][-1]
    return {"tabs": tabs, "undecoded_commands": other}


def file_kind(path):
    return "tabs" if Path(path).name.startswith("Tabs_") else "session"


def load(path):
    version, commands, trailing = read_snss(Path(path).read_bytes())
    return version, commands, trailing


# ---- edits: each returns the Commands to append -------------------------------------

def next_id(commands):
    """A free session id: ids of tabs and windows share one counter."""
    highest = 0
    for command in commands:
        name, f = decode_command(command)
        for key in ("tab_id", "window_id", "id"):
            if isinstance(f.get(key), int):
                highest = max(highest, f[key])
    return highest + 1


def pair(command_id, a, b):
    return Command(command_id, struct.pack("<ii", a, b))


def closed(command_id, item_id):
    return Command(command_id, struct.pack("<iiq", item_id, 0, now_webkit()))


def find_tab(session, tab_id):
    for window in session["windows"]:
        for tab in window["tabs"]:
            if tab["id"] == tab_id:
                return window, tab
    raise SnssError(f"no such tab: {tab_id}")


def find_window(session, window_id):
    for window in session["windows"]:
        if window["id"] == window_id:
            return window
    raise SnssError(f"no such window: {window_id}")


def edit_close_tabs(session, tab_ids):
    for tab_id in tab_ids:
        find_tab(session, tab_id)
    return [closed(TAB_CLOSED, tab_id) for tab_id in tab_ids]


def edit_close_window(session, window_id):
    find_window(session, window_id)
    return [closed(WINDOW_CLOSED, window_id)]


def edit_pin(session, tab_id, pinned):
    find_tab(session, tab_id)
    return [pair(PINNED, tab_id, int(pinned))]


def index_records(window, order):
    """TAB_INDEX records for the tabs whose position in `order` differs from now."""
    current = {t["id"]: t["index"] for t in window["tabs"]}
    return [pair(TAB_INDEX, tab_id, position) for position, tab_id in enumerate(order)
            if current.get(tab_id) != position]


def edit_reorder(session, window_id, order):
    """Set a window's whole tab order. `order` must name every tab exactly once,
    pinned tabs first (Chromium keeps them as a leading block)."""
    window = find_window(session, window_id)
    ids = [t["id"] for t in window["tabs"]]
    if sorted(order) != sorted(ids):
        missing, extra = set(ids) - set(order), set(order) - set(ids)
        duplicates = sorted({i for i in order if order.count(i) > 1})
        raise SnssError(f"order must list every tab of window {window_id} exactly once "
                        f"(missing {sorted(missing)}, unknown {sorted(extra)}, repeated {duplicates})")
    pinned = {t["id"] for t in window["tabs"] if t["pinned"]}
    flags = [i in pinned for i in order]
    if flags != sorted(flags, reverse=True):
        raise SnssError("pinned tabs must come before unpinned ones")
    return index_records(window, order)


def host(url):
    name = urlsplit(url or "").hostname or ""
    return name[4:] if name.startswith("www.") else name


SORT_KEYS = {
    "index": lambda t: t["index"] if t["index"] is not None else float("inf"),
    "url": lambda t: (t["current"] or {}).get("url") or "",
    "title": lambda t: ((t["current"] or {}).get("title") or "").casefold(),
    "domain": lambda t: (host((t["current"] or {}).get("url")), (t["current"] or {}).get("url") or ""),
    "last-active": lambda t: t["last_active"] or "",
}


def sorted_order(window, by, reverse=False, group_by_domain=False):
    """Pinned and unpinned tabs are ordered separately so pinned ones stay first."""
    order = []
    for block in ([t for t in window["tabs"] if t["pinned"]], [t for t in window["tabs"] if not t["pinned"]]):
        block = sorted(block, key=SORT_KEYS["index"])  # stable base: ties keep today's order
        if group_by_domain:
            first = {}
            for tab in block:
                first.setdefault(host((tab["current"] or {}).get("url")), len(first))
            block = sorted(block, key=lambda t: first[host((t["current"] or {}).get("url"))])
        else:
            block = sorted(block, key=SORT_KEYS[by], reverse=reverse)
        order += [t["id"] for t in block]
    return order


def edit_sort(session, window_id, by="domain", reverse=False, group_by_domain=False):
    window = find_window(session, window_id)
    return index_records(window, sorted_order(window, by, reverse, group_by_domain))


def edit_move_tabs(session, tab_ids, window_id, index=None):
    """Move tabs to a window (in the order given), at `index` or at the end.
    Source windows are closed up; one call is one consistent edit."""
    target = find_window(session, window_id)
    moving = list(dict.fromkeys(tab_ids))
    sources = {}
    for tab_id in moving:
        source, _ = find_tab(session, tab_id)
        sources[source["id"]] = source
    out = []
    for tab_id in moving:
        if find_tab(session, tab_id)[0]["id"] != target["id"]:
            out.append(pair(TAB_WINDOW, target["id"], tab_id))
    for source in sources.values():
        if source["id"] != target["id"]:
            out += index_records(source, [t["id"] for t in source["tabs"] if t["id"] not in moving])
    rest = [t["id"] for t in target["tabs"] if t["id"] not in moving]
    at = len(rest) if index is None else max(0, min(index, len(rest)))
    # Only tabs that are not already in the target are new to its index map.
    current = {t["id"]: t["index"] for t in target["tabs"]}
    for position, tab_id in enumerate(rest[:at] + moving + rest[at:]):
        if current.get(tab_id) != position:
            out.append(pair(TAB_INDEX, tab_id, position))
    return out


def edit_dedupe(session):
    """Close tabs whose current URL repeats; pinned tabs win, then window/tab order."""
    seen, out = set(), []
    tabs = [t for w in session["windows"] for t in w["tabs"]]
    for tab in sorted(tabs, key=lambda t: not t["pinned"]):
        url = tab["current"]["url"] if tab["current"] else None
        if url is None:
            continue
        if url in seen:
            out.append(closed(TAB_CLOSED, tab["id"]))
        seen.add(url)
    return out


def edit_prune_history(session, tab_id=None):
    """Keep only each tab's current navigation. Unverified on a real restore."""
    out = []
    for window in session["windows"]:
        for tab in window["tabs"]:
            if tab_id is not None and tab["id"] != tab_id:
                continue
            selected, navs = tab["selected_navigation"], tab["navigations"]
            if selected is None or len(navs) < 2:
                continue
            position = next((i for i, n in enumerate(navs) if n["index"] == selected), None)
            if position is None:
                continue
            if position + 1 < len(navs):
                out.append(pair(PRUNE_BACK, tab["id"], selected + 1))
            if position > 0:
                out.append(pair(PRUNE_FRONT, tab["id"], position))
    return out


def edit_add_tab(session, commands, url, window_id=None, title="", pinned=False):
    window = find_window(session, window_id) if window_id is not None else next(
        (w for w in session["windows"] if w["active"]), None) or (session["windows"] or [None])[0]
    if window is None:
        raise SnssError("session has no window to add the tab to")
    tab_id = next_id(commands)
    template = next((decode_navigation(c.payload) for c in commands if c.id == NAVIGATION), None)
    tail = bytes.fromhex(template["tail"]) if template and len(template["tail"]) == 72 else b"\0" * 36
    # Pinned tabs sit first: take the slot after the last pinned tab and shift the rest.
    position = sum(t["pinned"] for t in window["tabs"]) if pinned else len(window["tabs"])
    shifted = [pair(TAB_INDEX, t["id"], i + 1) for i, t in enumerate(window["tabs"]) if i >= position]
    created = [pair(TAB_WINDOW, window["id"], tab_id), pair(TAB_INDEX, tab_id, position),
               Command(NAVIGATION, encode_navigation(tab_id, 0, url, title, tail)),
               pair(SELECTED_NAVIGATION, tab_id, 0), pair(PINNED, tab_id, int(pinned)),
               Command(LAST_ACTIVE, struct.pack("<iiq", tab_id, 0, now_webkit()))]
    return shifted + created


# ---- files, safety, CLI --------------------------------------------------------------

def sessions_dir():
    return Path(os.environ.get("SNSS_DIR") or DEFAULT_DIR).expanduser()


def state_dir():
    return Path(os.environ.get("XDG_STATE_HOME") or "~/.local/state").expanduser() / "snss"


def list_files(directory):
    files = [p for p in Path(directory).glob("*_*") if p.name.split("_", 1)[0] in ("Session", "Tabs")]
    return sorted(files, key=lambda p: p.name.split("_", 1)[1].zfill(24))


def default_file():
    sessions = [p for p in list_files(sessions_dir()) if p.name.startswith("Session_")]
    if not sessions:
        raise SnssError(f"no Session_* file in {sessions_dir()}")
    return sessions[-1]


def browser_running():
    for comm in Path("/proc").glob("[0-9]*/comm"):
        try:
            if comm.read_text().strip() in ("brave", ".brave-wrapped", "chrome", "chromium"):
                return True
        except OSError:
            continue
    return False


def apply_edit(args, version, commands, appended):
    """Write the edited log: to --out, or in place after a backup."""
    target = Path(args.file)
    if args.dry_run:
        described = []
        for command in appended:
            name, fields = decode_command(command)
            described.append({"id": command.id, "name": name, "fields": fields})
        return {"dry_run": True, "would_append": described}
    if not appended:
        return {"changed": False, "reason": "nothing to do"}
    data = write_snss(version, commands + appended)
    read_snss(data)  # the result must parse before it is written anywhere
    result = {"changed": True, "appended": len(appended)}
    if args.in_place:
        if browser_running() and not args.force:
            raise SnssError("the browser is running and would overwrite the edit; close it first (or --force)")
        backups = state_dir() / "backups"
        backups.mkdir(parents=True, exist_ok=True)
        backup = backups / f"{target.name}.{time.strftime('%Y%m%d-%H%M%S')}"
        backup.write_bytes(target.read_bytes())
        temporary = target.with_name(target.name + ".snss-tmp")
        temporary.write_bytes(data)
        os.replace(temporary, target)
        result.update(wrote=str(target), backup=str(backup))
    else:
        out = Path(args.out) if args.out else Path.cwd() / (target.name + ".edited")
        out.write_bytes(data)
        result["wrote"] = str(out)
    return result


def tab_summary(tab, window=None):
    current = tab["current"] or {}
    return {"tab": tab["id"], "window": window["id"] if window else tab.get("window_id"), "index": tab["index"],
            "pinned": tab["pinned"], "title": current.get("title"), "url": current.get("url")}


def dump(args, session, version, trailing):
    if args.kind == "tabs":
        return {"file": str(args.file), "version": version, "kind": "tabs", **session}
    if args.no_history:
        for window in session["windows"]:
            for tab in window["tabs"]:
                tab["navigations"] = len(tab["navigations"])
    return {"file": str(args.file), "version": version, "kind": "session",
            "truncated_tail_bytes": trailing, **session}


def text_view(session):
    lines = []
    for window in session["windows"]:
        bounds = window["bounds"] or {}
        lines.append(f"window {window['id']} ({window['type']}, {bounds.get('show_state')})"
                     f"{' [active]' if window['active'] else ''}")
        for tab in window["tabs"]:
            current = tab["current"] or {}
            lines.append(f"  tab {tab['id']:>11} #{tab['index']}{' pinned' if tab['pinned'] else ''}"
                         f" {current.get('title') or ''} <{current.get('url')}>")
    return "\n".join(lines)


def matches(needle, nav):
    return needle in (nav.get("url") or "").lower() or needle in (nav.get("title") or "").lower()


def run(args):
    if args.command == "files":
        return [{"path": str(p), "size": p.stat().st_size, "kind": file_kind(p)} for p in list_files(sessions_dir())]
    args.file = args.file or str(default_file())
    args.kind = file_kind(args.file)
    version, commands, trailing = load(args.file)
    if args.kind == "tabs":
        if args.command not in ("dump", "search", "urls"):
            raise SnssError("Tabs_* files are read-only: edit the Session_* file")
        session = build_tab_restore(commands)
        windows = [{"id": None, "tabs": session["tabs"]}]
    else:
        session = build_session(commands)
        windows = session["windows"]
    command = args.command
    if command == "dump":
        if args.raw:
            return [{"id": c.id, "name": decode_command(c)[0], "size": len(c.payload),
                     "fields": decode_command(c)[1] or c.payload[:32].hex()} for c in commands]
        return dump(args, session, version, trailing)
    if command == "urls":
        if args.all:
            return [{"tab": t["id"], "url": n["url"], "title": n["title"]}
                    for w in windows for t in w["tabs"] for n in t["navigations"]]
        return [tab_summary(t, w) for w in windows for t in w["tabs"]]
    if command == "search":
        needle = args.query.lower()
        return [{**tab_summary(t, w), "matched": n["url"]} for w in windows for t in w["tabs"]
                for n in t["navigations"] if matches(needle, n)]
    if command == "close-tab":
        appended = edit_close_tabs(session, args.tab_ids)
    elif command == "close-window":
        appended = edit_close_window(session, args.window_id)
    elif command in ("pin", "unpin"):
        appended = edit_pin(session, args.tab_id, command == "pin")
    elif command == "move-tab":
        ids = list(args.tab_ids)
        if args.match:
            needle = args.match.lower()
            ids += [t["id"] for w in windows for t in w["tabs"]
                    if t["current"] and matches(needle, t["current"]) and t["id"] not in ids]
        if not ids:
            raise SnssError("no tabs to move: give tab ids or --match")
        appended = edit_move_tabs(session, ids, args.window, args.index)
    elif command == "reorder":
        ids = args.tab_ids
        if ids == [-1]:
            ids = [int(word) for word in sys.stdin.read().split()]
        appended = edit_reorder(session, args.window, ids)
    elif command == "sort":
        if args.window is None and not args.all_windows and len(windows) != 1:
            raise SnssError("several windows: give --window <id> or --all-windows")
        targets = windows if args.all_windows or args.window is None else [find_window(session, args.window)]
        appended = [r for w in targets for r in edit_sort(session, w["id"], args.by, args.reverse, args.group_by_domain)]
    elif command == "dedupe":
        appended = edit_dedupe(session)
    elif command == "prune-history":
        appended = edit_prune_history(session, args.tab)
    elif command == "add-tab":
        appended = edit_add_tab(session, commands, args.url, args.window, args.title, args.pinned)
    else:
        raise SnssError(f"unknown command {command}")
    return apply_edit(args, version, commands, appended)


def parser():
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("-f", "--file", help="session file (default: newest Session_* of $SNSS_DIR)")
    common.add_argument("--text", action="store_true", help="human-readable output for dump/urls/search")
    editing = argparse.ArgumentParser(add_help=False, parents=[common])
    editing.add_argument("-n", "--dry-run", action="store_true", help="show the records that would be appended")
    editing.add_argument("--out", help="output file (default: ./<name>.edited)")
    editing.add_argument("--in-place", action="store_true",
                         help="edit the file itself after a backup; refuses while the browser runs")
    editing.add_argument("--force", action="store_true", help="skip the browser-running check")
    main = argparse.ArgumentParser(prog="snss", description=__doc__.split("\n\n")[0])
    sub = main.add_subparsers(dest="command", required=True)
    sub.add_parser("files", help="list session files").set_defaults(text=False)
    d = sub.add_parser("dump", parents=[common], help="the full model as JSON")
    d.add_argument("--no-history", action="store_true", help="count navigations instead of listing them")
    d.add_argument("--raw", action="store_true", help="every record with its id, instead of the model")
    u = sub.add_parser("urls", parents=[common], help="current page of every tab")
    u.add_argument("--all", action="store_true", help="every history entry")
    s = sub.add_parser("search", parents=[common], help="tabs whose history matches")
    s.add_argument("query")
    c = sub.add_parser("close-tab", parents=[editing])
    c.add_argument("tab_ids", type=int, nargs="+")
    w = sub.add_parser("close-window", parents=[editing])
    w.add_argument("window_id", type=int)
    for name in ("pin", "unpin"):
        sub.add_parser(name, parents=[editing]).add_argument("tab_id", type=int)
    m = sub.add_parser("move-tab", parents=[editing], help="move tabs (ids and/or --match) to a window")
    m.add_argument("tab_ids", type=int, nargs="*")
    m.add_argument("--match", help="also move every tab whose current URL or title contains this")
    m.add_argument("--window", type=int, required=True)
    m.add_argument("--index", type=int)
    r = sub.add_parser("reorder", parents=[editing], help="set a window's full tab order from ids ('-' reads stdin)")
    r.add_argument("--window", type=int, required=True)
    r.add_argument("tab_ids", nargs="+", type=lambda v: -1 if v == "-" else int(v))
    o = sub.add_parser("sort", parents=[editing], help="sort a window's tabs; pinned tabs stay first")
    o.add_argument("--window", type=int, help="window id (required unless --all-windows)")
    o.add_argument("--all-windows", action="store_true", help="sort every window separately")
    o.add_argument("--by", choices=sorted(SORT_KEYS), default="domain")
    o.add_argument("--reverse", action="store_true")
    o.add_argument("--group-by-domain", action="store_true", help="keep domains together in order of first appearance")
    sub.add_parser("dedupe", parents=[editing], help="close tabs with a repeated current URL")
    p = sub.add_parser("prune-history", parents=[editing], help="keep only each tab's current page")
    p.add_argument("--tab", type=int)
    a = sub.add_parser("add-tab", parents=[editing])
    a.add_argument("url")
    a.add_argument("--window", type=int)
    a.add_argument("--title", default="")
    a.add_argument("--pinned", action="store_true")
    return main


def main(argv=None):
    args = parser().parse_args(argv)
    try:
        result = run(args)
    except (SnssError, OSError) as error:
        print(f"snss: {error}", file=sys.stderr)
        return 1
    try:
        emit(args, result)
    except BrokenPipeError:
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
    return 0


def emit(args, result):
    if args.text and args.command in ("urls", "search"):
        for row in result:
            print(f"{row['window']}\t{row['tab']}\t{row['title'] or ''}\t{row['url']}")
    elif args.text and args.command == "dump" and not args.raw and result["kind"] == "session":
        print(text_view(result))
    else:
        json.dump(result, sys.stdout, indent=2, ensure_ascii=False)
        print()


if __name__ == "__main__":
    sys.exit(main())
