(() => {
  const { host, svcHeaders, el, ago, duration } = dashboardPage;
  const processes = createProcessView(el, duration, svcHeaders);
  const sessions = createSessionView(el, ago, svcHeaders);
  const picker = document.getElementById("hosts");
  const availability = document.getElementById("availability");
  const status = document.getElementById("load-status");
  const links = {
    processes: document.getElementById("process-link"),
    sessions: document.getElementById("session-link"),
  };
  let tile, timer, request = 0;

  const showView = () => {
    if (["#overview", "#history", "#compare"].includes(location.hash)) {
      const view = location.hash === "#overview" ? "#target" : location.hash;
      location.replace(`/config/?host=${encodeURIComponent(host)}${view}`);
      return;
    }
    const online = availability.dataset.state === "up";
    const view = location.hash === "#sessions" ? "sessions" : "processes";
    for (const [name, link] of Object.entries(links)) {
      if (name === view) link.setAttribute("aria-current", "page");
      else link.removeAttribute("aria-current");
      if (online) {
        link.href = "#" + name;
        link.removeAttribute("aria-disabled");
        link.removeAttribute("title");
      } else {
        link.removeAttribute("href");
        link.setAttribute("aria-disabled", "true");
        link.title = link.textContent + " require an online host";
      }
    }
    for (const panel of document.querySelectorAll("[data-view]"))
      panel.hidden = !online || panel.dataset.view !== view;
    sessions.show(online && view === "sessions" ? tile : null);
    processes.show(online && view === "processes" ? tile : null);
  };

  const poll = async () => {
    clearTimeout(timer);
    const id = ++request;
    let state = "unknown";
    try {
      const response = await fetch("/api/svc/status", { headers: svcHeaders });
      if (response.ok) state = (await response.json()).tiles?.[tile] ?? "unknown";
    } catch { /* Retry on the next poll. */ }
    if (id !== request) return;
    if (availability.dataset.state !== state) {
      availability.dataset.state = state;
      availability.hidden = state === "up";
      status.textContent = state === "up" ? "Online" : "";
      if (state !== "up") {
        processes.clearSnapshot();
        document.getElementById("availability-title").textContent = state === "down"
          ? `${tile} is offline` : state === "windows" ? `${tile} is running Windows` : `${tile} status unknown`;
        document.getElementById("availability-detail").replaceChildren(
          el("a", { href: `/config/?host=${encodeURIComponent(host)}#history` }, "View cached generation history"));
      }
      showView();
    }
    timer = setTimeout(poll, 15000);
  };

  picker.addEventListener("change", () => {
    if (picker.value) location.href = `?host=${encodeURIComponent(picker.value)}${location.hash}`;
  });
  window.addEventListener("hashchange", () => {
    showView();
    window.scrollTo(0, 0);
  });
  document.getElementById("refresh").addEventListener("click", () => {
    if (!tile) return location.reload();
    poll();
    if (availability.hidden) (location.hash === "#sessions" ? sessions : processes).refresh();
  });
  showView();
  fetch("/api/svc/tiles", { headers: svcHeaders })
    .then(response => response.json())
    .then(({ tiles }) => {
      const pages = tiles.filter(entry => entry.page);
      picker.append(el("option", { value: "" }, "Change host…"),
        ...pages.filter(entry => entry.page !== host).map(entry => el("option", { value: entry.page }, entry.name)));
      picker.hidden = picker.options.length < 2;
      const page = pages.find(entry => entry.page === host);
      if (!page) {
        status.textContent = "Host unavailable.";
        return;
      }
      tile = page.name;
      document.getElementById("title").textContent = tile;
      document.title = `Manage ${tile} · Aperture Science`;
      sessions.setTerminal(page.terminal);
      poll();
    })
    .catch(() => { status.textContent = "Host list unavailable. Retry with Refresh."; });
})();
