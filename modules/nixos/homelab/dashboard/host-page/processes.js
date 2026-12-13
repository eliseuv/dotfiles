// One snapshot at a time, only while this host's process view is visible.
function createProcessView(el, duration, headers) {
  const id = name => document.getElementById(name);
  const panel = id("process-detail");
  const status = id("process-status");
  const feedback = id("signal-status");
  const list = id("process-list");
  const states = { R: "Running", S: "Sleeping", D: "Waiting for I/O", T: "Stopped",
    t: "Tracing stop", Z: "Zombie", I: "Idle", X: "Dead" };
  const pageSize = 40;
  let tile, timer, request, snapshot, selected;
  let paused = false;
  let sending = false;
  let page = 0;
  const endpoint = () => `/api/svc/processes/${encodeURIComponent(tile)}`;
  const bytes = value => {
    const units = ["B", "KiB", "MiB", "GiB", "TiB"];
    let i = 0;
    while (value >= 1024 && i < units.length - 1) { value /= 1024; i++; }
    return `${value.toFixed(i ? 1 : 0)} ${units[i]}`;
  };
  const percent = value => value == null ? "—" : `${value.toFixed(1)}%`;
  const state = row => states[row.state] || row.state;

  const cancel = () => {
    clearTimeout(timer);
    request?.abort();
    request = null;
  };

  const inspect = row => {
    if (sending) return;
    cancel();
    selected = row;
    id("process-name").textContent = row.name;
    const info = {
      Host: tile, PID: row.pid, User: `${row.user} (${row.uid})`, State: state(row),
      Service: row.unit || "—", CPU: percent(row.cpu), Memory: bytes(row.memory),
      Runtime: duration(Math.max(0, snapshot.uptime - row.started / snapshot.hz)),
    };
    id("process-info").replaceChildren(...Object.entries(info).flatMap(([key, value]) =>
      [el("dt", {}, key), el("dd", {}, value)]));
    id("process-policy").textContent = row.protected ? "This process is protected or already exited."
      : "Terminate allows cleanup. Force kill stops immediately and can lose unsaved work. Managed services may restart.";
    id("terminate").hidden = id("kill").hidden = row.protected;
    panel.showModal();
  };

  const render = () => {
    if (!snapshot) return;
    const query = id("process-search").value.toLowerCase().trim();
    const key = id("process-sort").value;
    const rows = snapshot.processes.filter(row =>
      `${row.pid} ${row.name} ${row.user} ${row.unit} ${state(row)}`.toLowerCase().includes(query));
    rows.sort((a, b) => {
      if (key === "user" || key === "name") return a[key].localeCompare(b[key]) || a.pid - b.pid;
      if (key === "pid") return a.pid - b.pid;
      return (b[key] ?? -1) - (a[key] ?? -1) || b.memory - a.memory || a.pid - b.pid;
    });
    page = Math.max(0, Math.min(page, Math.ceil(rows.length / pageSize) - 1));
    const start = page * pageSize;
    const shown = rows.slice(start, start + pageSize);
    const focus = document.activeElement?.dataset.process;
    list.replaceChildren(...shown.map(row => el("button", {
      type: "button", class: "process-row", "data-process": row.token,
      onclick: () => inspect(row),
    },
    el("span", {}, el("strong", {}, row.name), el("small", {}, `PID ${row.pid} · ${row.user}`)),
    el("span", { class: "process-state" }, state(row), el("small", {}, row.unit)),
    el("span", {}, percent(row.cpu), el("small", {}, "CPU")),
    el("span", {}, bytes(row.memory), el("small", {}, "RSS")))));
    if (focus) list.querySelector(`[data-process="${focus}"]`)?.focus({ preventScroll: true });
    id("process-count").textContent = rows.length ? `${start + 1}–${start + shown.length} of ${rows.length}` : "No matches";
    id("previous").disabled = !page;
    id("next").disabled = start + shown.length >= rows.length;
  };

  const update = next => {
    const previous = snapshot?.boot === next.boot ? snapshot : null;
    const elapsed = next.uptime - previous?.uptime;
    const total = next.total - previous?.total;
    const cpu = total > 0 ? 100 * (1 - (next.idle - previous.idle) / total) : null;
    const ticks = new Map(previous?.processes.map(row => [row.token, row.ticks]));
    for (const row of next.processes) {
      row.cpu = elapsed > 0 && ticks.has(row.token)
        ? 100 * (row.ticks - ticks.get(row.token)) / (elapsed * next.hz) : null;
    }
    snapshot = next;
    const metric = (label, value, hint) => el("div", {},
      el("small", {}, label), el("strong", {}, value), el("small", {}, hint));
    id("resources").replaceChildren(
      metric("CPU", cpu == null ? "Sampling…" : percent(cpu), `${next.cores} cores`),
      metric("Memory", bytes(next.memory - next.available), `of ${bytes(next.memory)}`),
      metric("Swap", bytes(next.swap - next.swap_free), `of ${bytes(next.swap)}`),
      metric("Processes", next.processes.length, `1 min load ${next.load[0].toFixed(2)}`),
    );
    render();
  };

  const clearSnapshot = () => {
    snapshot = null;
    list.replaceChildren();
    id("resources").replaceChildren();
    id("process-count").textContent = "";
    id("next").disabled = id("previous").disabled = true;
  };

  const refresh = async () => {
    cancel();
    if (!tile || document.hidden || panel.open || sending) return;
    const controller = new AbortController();
    request = controller;
    try {
      const response = await fetch(endpoint(), { headers, signal: controller.signal, cache: "no-store" });
      const body = await response.json().catch(() => null);
      if (controller.signal.aborted) return;
      if (response.status === 401) {
        clearSnapshot();
        status.replaceChildren(el("a", { href: "/api/svc/login" }, "Log in"), " to view processes.");
        return;
      }
      if (!response.ok || !body?.processes)
        throw new Error(body?.error || `Processes unavailable (HTTP ${response.status})`);
      update(body);
      status.textContent = `${paused ? "Paused" : "Live"} · sampled at ${new Date().toLocaleTimeString()}`;
      if (!paused) timer = setTimeout(refresh, 3000);
    } catch (error) {
      if (controller.signal.aborted) return;
      status.textContent = `${error.message}. Use Refresh to retry.`;
      clearSnapshot();
    }
  };

  const signal = async action => {
    const row = selected;
    const verb = action === "TERM" ? "Terminate" : "Force kill";
    const warning = action === "KILL" ? " Unsaved work may be lost." : "";
    if (!row || row.protected || sending || !confirm(
      `${verb} ${row.name} (PID ${row.pid}, ${row.user}) on ${tile} with SIG${action}?${warning}`
    )) return;
    sending = true;
    panel.close();
    feedback.textContent = `Sending SIG${action}…`;
    feedback.classList.remove("error");
    feedback.scrollIntoView({ block: "nearest" });
    try {
      const response = await fetch(`${endpoint()}/${action}/${row.pid}/${row.token}`, { method: "POST", headers });
      const body = await response.json().catch(() => null);
      if (!response.ok || body?.sent !== action || body.pid !== row.pid)
        throw new Error(body?.error || `Delivery unconfirmed (HTTP ${response.status})`);
      const outcome = body.exited ? "Exit confirmed." : "Exit not yet confirmed. Check the refreshed list.";
      feedback.textContent = `SIG${action} sent to ${row.name} (PID ${row.pid}). ${outcome}`;
    } catch (error) {
      feedback.textContent = `${verb} ${row.name} (PID ${row.pid}): ${error.message}`;
      feedback.classList.add("error");
    } finally {
      sending = false;
      refresh();
    }
  };

  id("terminate").onclick = () => signal("TERM");
  id("kill").onclick = () => signal("KILL");
  id("dismiss").onclick = () => panel.close();
  panel.onclose = () => { selected = null; if (!paused && !sending) refresh(); };
  id("pause-processes").onclick = () => {
    paused = !paused;
    id("pause-processes").textContent = paused ? "Resume updates" : "Pause updates";
    if (paused) {
      cancel();
      status.textContent = "Updates paused";
    } else refresh();
  };
  id("process-search").oninput = id("process-sort").onchange = () => { page = 0; render(); };
  const move = offset => {
    page += offset;
    render();
    list.scrollIntoView({ block: "start" });
  };
  id("previous").onclick = () => move(-1);
  id("next").onclick = () => move(1);
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) cancel();
    else if (!paused) refresh();
  });
  return {
    refresh,
    clearSnapshot,
    show(name) {
      tile = name;
      if (panel.open) panel.close();
      if (tile && (!paused || !snapshot)) refresh();
      else cancel();
    },
  };
}
