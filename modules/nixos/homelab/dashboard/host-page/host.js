(() => {
  const { host, svcHeaders, el, ago, date, commit, splitRevision, duration, repo } = dashboardPage;
  if (location.hash === "#overview") {
    location.replace("/config/?host=" + encodeURIComponent(host));
    return;
  }
  let data = null;
  let loadTimer = null;
  let loading = false;
  let comparison = null;
  let comparisonRequest = 0;
  let lastHistory = "";
  // Generation number -> {diff} or {error} once fetched, for expanded rows.
  const diffs = {};
  const expanded = new Set();

  const configLink = (base, target) => {
    const from = splitRevision(base);
    const to = splitRevision(target);
    if (!from.rev || !to.rev || from.rev === to.rev || from.dirty || to.dirty) return null;
    return el("a", { href: `${repo}/compare/${from.rev}...${to.rev}`, target: "_blank", rel: "noopener" },
      "Configuration changes");
  };

  const generations = () => data?.report?.generations ?? [];
  const byPath = (path) => generations().find((generation) => generation.path === path);

  // --------------------------------------------------------------- loading

  const load = (refresh = false) => {
    if (loading) return;
    loading = true;
    document.getElementById("refresh").disabled = true;
    document.getElementById("load-status").textContent = "Fetching host report…";
    clearTimeout(loadTimer);
    fetch(`/api/hosts/${encodeURIComponent(host)}${refresh ? "?refresh=1" : ""}`)
      .then((response) => (response.ok ? response.json() : Promise.reject(response.status)))
      .then((next) => {
        const first = data === null;
        data = next;
        render();
        renderAvailability();
        if (first) pollAvailability();
      })
      .catch((status) => {
        if (status === 404) return renderMissing();
        document.getElementById("load-status").textContent = "Report unavailable. Retry with Refresh.";
      })
      .finally(() => {
        loading = false;
        document.getElementById("refresh").disabled = false;
        if (data === null && document.body.dataset.missing) return;
        // Quickly while svcctl is fetching a report, so it shows as soon as
        // it lands.
        loadTimer = setTimeout(load, data?.refreshing ? 2000 : 60000);
      });
  };

  let availabilityTimer;
  const pollAvailability = async () => {
    clearTimeout(availabilityTimer);
    try {
      const response = await fetch("/api/svc/status", { headers: svcHeaders });
      if (!response.ok) throw new Error();
      setLiveAvailability((await response.json()).tiles?.[data.tile] ?? "unknown");
    } catch {
      setLiveAvailability("unknown");
    }
    availabilityTimer = setTimeout(pollAvailability, 15000);
  };

  const toggle = (number) => {
    if (expanded.has(number)) expanded.delete(number);
    else expanded.add(number);
    if (expanded.has(number) && !diffs[number]) {
      fetch(`/api/hosts/${encodeURIComponent(host)}/diff/${number}`)
        .then((response) =>
          response.json().then((body) => (response.ok ? body : Promise.reject(body.error))),
        )
        .then((diff) => (diffs[number] = { diff }))
        .catch((error) => (diffs[number] = { error: String(error || "unavailable") }))
        .finally(render);
    }
    render();
  };

  // ------------------------------------------------------------- rendering

  const renderSummary = () => {
    const { report, error } = data;
    const current = report && byPath(report.current);
    const booted = report && byPath(report.booted);
    const reboot = current?.kernel && booted?.kernel && current.kernel !== booted.kernel;
    document.getElementById("reboot-warning").hidden = !reboot;
    document.getElementById("summary").hidden = !error && !reboot;
    const warning = document.getElementById("report-error");
    warning.hidden = !error;
    warning.textContent = error ? (report ? "Showing cached host report. " : "Host report unavailable. ") + error : "";
  };

  // One `nix store diff-closures` line: "<name>: <old> → <new>, <size>",
  // either part optional. Versions are comma-separated lists, "∅" for not in
  // the closure and "ε" for a path without a version (config files and the
  // like). The size is coloured even through a pipe or with NO_COLOR, and
  // only signed when it shrinks, so the escapes are stripped here, which
  // also covers diffs cached before this.
  const change = (line) => {
    line = line.replace(/\x1b\[[0-9;]*m/g, "");
    const split = line.indexOf(": ");
    const name = split < 0 ? line : line.slice(0, split);
    let rest = split < 0 ? "" : line.slice(split + 2);
    let size = null;
    const sized = rest.match(/(?:^|, )(-?[\d.]+ [KMGTP]?i?B)$/);
    if (sized) {
      size = sized[1];
      rest = rest.slice(0, sized.index);
    }
    let kind = "resized";
    let detail = "";
    if (rest.includes(" → ")) {
      const [from, to] = rest.split(" → ");
      const versions = (list) =>
        list
          .split(", ")
          .filter((version) => version !== "ε")
          .join(", ");
      if (from === "∅") [kind, detail] = ["added", versions(to)];
      else if (to === "∅") [kind, detail] = ["removed", versions(from)];
      else {
        kind = "updated";
        detail = `${versions(from) || "unversioned"} → ${versions(to) || "unversioned"}`;
      }
    }
    return { name, kind, detail, size };
  };

  const changeRow = ({ name, kind, detail, size }) => {
    const shrunk = size?.startsWith("-");
    return el(
      "li",
      { class: kind },
      el("span", { class: "kind" }, kind),
      el("span", { class: "name" }, name),
      el("span", { class: "detail" }, detail),
      size &&
        el("span", { class: shrunk ? "size shrunk" : "size grown" }, shrunk ? `−${size.slice(1)}` : `+${size}`),
    );
  };

  const details = (generation, previous) => {
    const fetched = diffs[generation.number];
    if (!fetched) return el("div", { class: "details muted" }, "Loading changes…");
    if (fetched.error) return el("div", { class: "details error" }, fetched.error, " ",
      el("button", { type: "button", onclick: () => {
        delete diffs[generation.number];
        expanded.delete(generation.number);
        toggle(generation.number);
      } }, "Retry changes"));
    const { diff } = fetched;
    if (diff.base == null) return el("div", { class: "details muted" }, "Oldest kept generation.");
    const base = generations().find((other) => other.number === diff.base) ?? previous;
    const compare = configLink(base?.revision, generation.revision);
    const lines = diff.changes.split("\n").filter(Boolean);
    return el(
      "div",
      { class: "details" },
      el("p", {}, `Changes from generation ${diff.base}`, compare && [" · ", compare]),
      base && el("button", { type: "button", onclick: () => comparePair(base, generation) }, "Filter in Compare"),
      lines.length
        ? el("ul", { class: "changes" }, lines.map(change).map(changeRow))
        : el("p", { class: "muted" }, "No version changes; configuration only."),
    );
  };

  const renderGenerations = () => {
    const list = document.getElementById("generations");
    const report = data.report;
    if (!report) {
      lastHistory = "";
      list.replaceChildren(el("li", { class: "muted" }, "No report yet."));
      filterHistory();
      return;
    }
    const historyKey = JSON.stringify([report.generations, report.current, report.booted, data.master?.path, [...expanded], diffs]);
    if (lastHistory === historyKey) { filterHistory(); return; }
    lastHistory = historyKey;
    const focused = document.activeElement?.closest("[data-generation]")?.dataset.generation;
    const masterPath = data.master?.path;
    const all = generations();
    list.replaceChildren(
      ...all
        .map((generation, index) => {
          const open = expanded.has(generation.number);
          const onToggle = (event) => {
            if (event.target.closest("a")) return;
            if (event.type === "keydown" && event.key !== "Enter" && event.key !== " ") return;
            event.preventDefault();
            toggle(generation.number);
          };
          return el(
            "li",
            { class: open ? "generation open" : "generation" },
            el(
              "div",
              {
                class: "row",
                "data-generation": generation.number,
                role: "button",
                tabindex: "0",
                "aria-expanded": String(open),
                onclick: onToggle,
                onkeydown: onToggle,
              },
              el("span", { class: "number" }, `#${generation.number}`),
              el("span", { class: "date" }, date(generation.date)),
              el(
                "span",
                { class: "tags" },
                generation.path === report.current && el("span", { class: "tag current" }, "running"),
                generation.path === report.booted && el("span", { class: "tag" }, "booted"),
                generation.path === masterPath && el("span", { class: "tag master" }, "master"),
              ),
              el(
                "span",
                { class: "meta" },
                [generation.nixos, generation.kernel && `Linux ${generation.kernel}`]
                  .filter(Boolean)
                  .join(" · "),
              ),
              commit(generation.revision),
            ),
            open && details(generation, all[index - 1]),
          );
        })
        .reverse(),
    );
    if (focused) list.querySelector(`[data-generation="${focused}"]`)?.focus({ preventScroll: true });
    if (!all.length) list.replaceChildren(el("li", { class: "muted" }, "No kept generations."));
    filterHistory();
  };

  const render = () => {
    const name = data.tile || host;
    document.title = `Manage ${name} · Aperture Science`;
    document.getElementById("title").textContent = name;
    renderSummary();
    if (!location.hash || location.hash === "#history") renderGenerations();
    updateSelectors();
  };

  const renderMissing = () => {
    document.body.dataset.missing = "true";
    document.getElementById("load-status").textContent = "Host unavailable.";
    document.getElementById("title").textContent = host || "No host";
    document.getElementById("summary").hidden = false;
    document
      .getElementById("summary")
      .replaceChildren(el("p", { class: "muted" }, `No host page for "${host}".`));
  };

  const filterHistory = () => {
    const query = document.getElementById("history-search").value.trim().toLowerCase();
    const rows = [...document.querySelectorAll("#generations > .generation")];
    for (const row of rows) row.hidden = !row.querySelector(".row").textContent.toLowerCase().includes(query);
    const matches = rows.filter(row => !row.hidden).length;
    document.getElementById("no-results").hidden = !rows.length || matches > 0;
    document.getElementById("history-count").textContent = `${matches} of ${rows.length} generations`;
  };

  const updateSelectors = () => {
    const all = generations();
    const target = byPath(data.report?.current) || all.at(-1);
    const previous = all[all.indexOf(target) - 1] || all.at(-2) || target;
    for (const [id, fallback] of [["compare-from", previous], ["compare-to", target]]) {
      const select = document.getElementById(id);
      const key = JSON.stringify(all.map(g => [g.number, g.revision, g.path]));
      if (select.dataset.key !== key) {
        const selected = select.value;
        select.replaceChildren(...all.map(g => el("option", { value: g.number }, `#${g.number} · ${g.revision?.slice(0, 7) || "unknown revision"}`)));
        select.value = all.some(g => String(g.number) === selected) ? selected : String(fallback?.number || "");
        select.dataset.key = key;
        if (selected && select.value !== selected) invalidateComparison();
      }
      select.disabled = !all.length;
    }
    const panel = document.getElementById("comparison");
    if (!all.length) panel.textContent = "No kept generations available.";
    else if (document.getElementById("compare").disabled) panel.textContent = "Choose two kept generations to compare.";
    document.getElementById("compare").disabled = !all.length;
    document.getElementById("swap").disabled = !all.length;
  };

  const renderComparison = () => {
    const panel = document.getElementById("comparison");
    if (!comparison) return;
    const { diff, from, to, changes } = comparison;
    const query = document.getElementById("package-search").value.toLowerCase().trim();
    const kind = document.getElementById("change-kind").value;
    const visible = changes.filter(c => (!kind || c.kind === kind) && `${c.name} ${c.detail}`.toLowerCase().includes(query));
    const counts = ["added", "removed", "updated", "resized"].map(k => `${changes.filter(c => c.kind === k).length} ${k}`).join(" · ");
    const link = configLink(from?.revision, to?.revision);
    panel.replaceChildren(...[
      el("p", {}, `Generation ${diff.base} → ${diff.number}`, link && [" · ", link]),
      el("p", { class: "muted" }, counts),
      changes.length ? el("p", { class: "muted" }, `${visible.length} of ${changes.length} changes`) : el("p", {}, "No closure version or size changes reported."),
      el("ul", { class: "changes" }, visible.map(changeRow)),
      changes.length > 0 && !visible.length && el("p", {}, "No changes match these filters."),
    ].filter(Boolean));
  };

  const invalidateComparison = () => {
    comparisonRequest++;
    comparison = null;
    document.getElementById("filters").hidden = true;
    document.getElementById("comparison").textContent = "Selection changed. Choose Compare to load changes.";
  };

  const doCompare = async () => {
    const request = ++comparisonRequest;
    const base = document.getElementById("compare-from").value;
    const number = document.getElementById("compare-to").value;
    const panel = document.getElementById("comparison");
    comparison = null;
    document.getElementById("filters").hidden = true;
    panel.textContent = "Comparing closures…";
    try {
      const response = await fetch(`/api/hosts/${encodeURIComponent(host)}/compare/${base}/${number}`);
      if (!response.ok) throw new Error(response.status === 404 ? "Comparison unavailable on this dashboard" : (await response.json()).error || "Comparison unavailable");
      const diff = await response.json();
      if (request !== comparisonRequest) return;
      document.getElementById("filters").hidden = !diff.changes.trim();
      comparison = { diff, changes: diff.changes.split("\n").filter(Boolean).map(change), from: generations().find(g => g.number === Number(base)), to: generations().find(g => g.number === Number(number)) };
      renderComparison();
    } catch (error) {
      if (request === comparisonRequest) panel.textContent = `${error.message}. Refresh the host report or retry; remote hosts may need updating.`;
    }
  };

  const processes = createProcessView(el, duration, svcHeaders);
  const sessions = createSessionView(el, ago, svcHeaders);
  const liveViews = {
    "#processes": document.getElementById("process-link"),
    "#sessions": document.getElementById("session-link"),
  };
  let online = null;
  const availability = document.getElementById("availability");
  const renderAvailability = () => {
    const cached = online === false || data.error;
    document.getElementById("load-status").textContent = data.refreshing && !cached
      ? "Refreshing…" : data.report ? `${cached ? "Cached report" : "Reported"} ${ago(data.fetched_at)}` : "No report yet";
    if (online !== false) return;
    const detail = data.report
      ? "History and previously loaded comparisons use cached data."
      : "No cached generation report is available.";
    const node = document.getElementById("availability-detail");
    if (node.textContent !== detail) node.textContent = detail;
  };

  const setLiveAvailability = (state) => {
    if (availability.dataset.state === state) return;
    const reconnecting = online === false && state === "up";
    online = state === "up";
    availability.dataset.state = state;
    availability.hidden = online;
    if (!online) {
      const name = data.tile || host;
      document.getElementById("availability-title").textContent = state === "down"
        ? `${name} is offline` : state === "windows" ? `${name} is running Windows` : `${name} status unknown`;
      processes.clearSnapshot();
    }
    renderAvailability();
    renderSummary();
    for (const [hash, link] of Object.entries(liveViews)) {
      if (online) {
        link.href = hash;
        link.removeAttribute("aria-disabled");
        link.removeAttribute("title");
      } else {
        link.removeAttribute("href");
        link.setAttribute("aria-disabled", "true");
        link.title = link.textContent + " require an online host";
      }
    }
    if (Object.hasOwn(liveViews, location.hash)) showView();
    if (reconnecting) load(true);
  };

  const showView = () => {
    if (Object.hasOwn(liveViews, location.hash) && online === false) {
      history.replaceState(null, "", "#history");
    }
    const view = Object.hasOwn(liveViews, location.hash) || ["#history", "#compare"].includes(location.hash)
      ? location.hash : "#history";
    for (const link of document.querySelectorAll("nav a")) {
      if (link.hash === view) {
        link.setAttribute("aria-current", "page");
        const nav = link.parentElement;
        nav.scrollLeft = link.offsetLeft - (nav.clientWidth - link.offsetWidth) / 2;
      } else link.removeAttribute("aria-current");
    }
    for (const panel of document.querySelectorAll("[data-view]")) panel.hidden = "#" + panel.dataset.view !== view;
    sessions.show(view === "#sessions" && online ? data.tile : null);
    processes.show(view === "#processes" && online ? data.tile : null);

    if (view === "#history" && data) renderGenerations();
  };

  const comparePair = (from, to) => {
    document.getElementById("compare-from").value = from.number;
    document.getElementById("compare-to").value = to.number;
    document.getElementById("package-search").value = "";
    document.getElementById("change-kind").value = "";
    location.hash = "compare";
    doCompare();
  };

  const picker = document.getElementById("hosts");
  fetch("/api/svc/tiles", { headers: svcHeaders })
    .then(response => response.json())
    .then(({ tiles }) => {
      const pages = tiles.filter(tile => tile.page);
      sessions.setTerminal(pages.find(tile => tile.page === host)?.terminal);
      picker.append(el("option", { value: "" }, "Change host…"),
        ...pages.filter(tile => tile.page !== host).map(tile => el("option", { value: tile.page }, tile.name)));
      picker.hidden = picker.options.length < 2;
    })
    .catch(() => {}); // The dashboard link remains usable if discovery fails.
  picker.addEventListener("change", () => {
    if (picker.value) location.href = `?host=${encodeURIComponent(picker.value)}${location.hash}`;
  });
  window.addEventListener("hashchange", () => {
    showView();
    window.scrollTo(0, 0);
  });
  showView();
  document.getElementById("refresh").addEventListener("click", () => {
    load(true);
    if (data) pollAvailability();
    if (location.hash === "#processes") processes.refresh();
    if (location.hash === "#sessions") sessions.refresh();
  });
  document.getElementById("history-search").addEventListener("input", filterHistory);
  document.getElementById("compare").addEventListener("click", doCompare);
  for (const id of ["compare-from", "compare-to"]) document.getElementById(id).addEventListener("change", invalidateComparison);
  document.getElementById("swap").addEventListener("click", () => {
    const from = document.getElementById("compare-from"), to = document.getElementById("compare-to");
    [from.value, to.value] = [to.value, from.value];
    invalidateComparison();
  });
  document.getElementById("package-search").addEventListener("input", renderComparison);
  document.getElementById("change-kind").addEventListener("change", renderComparison);
  document.getElementById("title").textContent = host;
  load(true);
})();
