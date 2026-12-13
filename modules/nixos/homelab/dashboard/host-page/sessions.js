function createSessionView(el, ago, headers) {
  const id = name => document.getElementById(name);
  const list = id("session-list");
  const status = id("session-status");
  const feedback = id("launch-status");
  const services = id("session-services");
  const search = id("session-search");
  const filter = id("session-agent");
  const states = { waiting: "Needs input", working: "Working", running: "Running", idle: "Idle", recent: "Recent" };
  const endpoint = () => `/api/svc/sessions/${encodeURIComponent(tile)}`;
  let tile, controller, timer, terminal, rows;
  let launching = false;

  const launch = async (row, title) => {
    if (!terminal || launching || !tile) return;
    if (!confirm(`Open “${title}” on ${tile} in a new web terminal? This will run ai-resume on ${tile}.`)) return;
    const tab = window.open("about:blank", "_blank");
    if (!tab) {
      feedback.textContent = "Allow pop-ups for this dashboard to open a terminal.";
      return;
    }
    tab.opener = null;
    tab.document.body.textContent = "Preparing terminal…";
    const host = tile;
    launching = true;
    feedback.textContent = "";
    try {
      const response = await fetch(`${endpoint()}/${row.tool}/${row.id}`, { method: "POST", headers });
      const body = await response.json().catch(() => null);
      if (!response.ok || !/^[a-f0-9]{64}$/.test(body?.ticket))
        throw new Error(body?.error || `Could not prepare terminal (HTTP ${response.status}).`);
      if (host !== tile || tab.closed) return tab.close();
      const url = new URL(terminal);
      url.searchParams.set("arg", body.ticket);
      tab.location.replace(url.href);
    } catch (error) {
      tab.close();
      feedback.textContent = error.message;
    } finally {
      launching = false;
    }
  };

  const card = row => {
    const agent = row.tool === "codex" ? "Codex" : "Claude";
    const title = row.title || `${agent} · ${row.id.slice(0, 8)}`;
    const actions = el("div", { class: "actions" });
    if (row.tool === "claude" && /^(session|cse)_[a-zA-Z0-9_-]{8,128}$/.test(row.bridge)) {
      actions.append(el("a", { href: `https://claude.ai/code/${row.bridge}`, target: "_blank",
        rel: "noopener noreferrer" }, "Open in Claude"));
    }
    if (row.tool === "codex" && !row.remote) {
      actions.append(el("a", { href: `codex://threads/${row.id}`,
        title: `Requires the desktop app on ${tile}` }, "Open locally"));
    }
    if (terminal) actions.append(el("button", { type: "button", onclick: () => launch(row, title) }, "Open terminal"));
    return el("article", { class: "session-row", "data-state": row.state, "data-session": row.id },
      el("div", {},
        el("div", { class: "session-meta" }, agent, row.remote && " · Remote",
          " · ", el("strong", {}, states[row.state] || "Recent"), " · ", row.time ? ago(row.time) : "Time unknown"),
        el("h3", {}, title),
        el("div", { class: "muted", title: row.id }, [row.project, row.id.slice(0, 8)].filter(Boolean).join(" · "))),
      actions);
  };

  const render = () => {
    if (!rows) return;
    const query = search.value.trim().toLowerCase();
    const matches = rows.filter(row => (!filter.value || row.tool === filter.value) &&
      [row.title, row.project, row.id].some(value => value.toLowerCase().includes(query)));
    status.textContent = `${matches.length} of ${rows.length} sessions · Refreshes every 20 seconds` +
      (matches.some(row => row.tool === "codex" && !row.remote) ? ` · Local links require the desktop app on ${tile}.` : "");
    const focus = list.contains(document.activeElement) ? document.activeElement : null;
    const selected = focus?.closest("article")?.dataset.session;
    list.replaceChildren(...matches.map(card));
    if (selected) {
      const row = list.querySelector(`[data-session="${selected}"]`);
      row?.querySelector(focus.localName)?.focus({ preventScroll: true });
    }
  };

  const stop = () => {
    clearTimeout(timer);
    controller?.abort();
  };
  const refresh = async () => {
    stop();
    if (!tile || document.hidden) return;
    controller = new AbortController();
    const { signal } = controller;
    if (!rows) status.textContent = "Finding sessions…";
    try {
      const response = await fetch(endpoint(), { headers, signal, cache: "no-store" });
      const body = await response.json().catch(() => null);
      if (signal.aborted) return;
      if (response.status === 401) {
        rows = null;
        services.textContent = "";
        list.replaceChildren();
        status.replaceChildren(el("a", { href: "/api/svc/login" }, "Log in"), " to view sessions.");
        return;
      }
      if (!response.ok || !Array.isArray(body?.sessions))
        throw new Error(body?.error || `Sessions unavailable (HTTP ${response.status}).`);
      services.textContent = `Remote Control · Codex ${body.services.codex} · Claude ${body.services.claude}`;
      rows = body.sessions.filter(row => ["claude", "codex"].includes(row.tool) &&
        /^[a-f0-9-]{36}$/.test(row.id) && typeof row.title === "string" && typeof row.project === "string");
      render();
      timer = setTimeout(refresh, 20000);
    } catch (error) {
      if (signal.aborted) return;
      status.textContent = error.message + " Use Refresh to retry.";
      rows = null;
      services.textContent = "";
      list.replaceChildren();
    }
  };

  search.oninput = filter.onchange = render;
  document.addEventListener("visibilitychange", () => document.hidden ? stop() : refresh());
  return {
    refresh,
    setTerminal(path) {
      if (!path) return;
      const url = new URL(path, location.href);
      if (url.origin === location.origin) terminal = url.href;
      render();
    },
    show(name) {
      tile = name;
      stop();
      rows = null;
      services.textContent = feedback.textContent = "";
      list.replaceChildren();
      if (tile) refresh();
    },
  };
}
