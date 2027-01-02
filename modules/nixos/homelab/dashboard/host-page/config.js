(() => {
  const { host, svcHeaders, el, ago, date, commit, duration } = dashboardPage;
  let online = false;
  let pages = [];
  let data = null;
  let requestingSwitch = null;
  // The kind last started from this page, until the host's status says.
  let requestedKind = null;
  let switchError = null;
  let configReport = null;
  let checkingConfig = false;
  let configAction = null;
  let operation = null;
  let capabilities = null;
  const activeOperation = () => ["accepted", "running"].includes(operation?.state);
  const activeGit = () => configAction || (activeOperation() && ["push", "rebase"].includes(operation.kind) ? operation.kind : null);
  const supported = (action) => !capabilities || capabilities.includes(action);
  let logLoading = false;
  let logTimer = null;
  let switchState = null;
  // The status the host keeps of that run, from svcctl's status, or null.
  let switchDetail = null;
  let switchTimer = null;
  let switchPollRequest = 0;
  const pollSwitch = () => {
    clearTimeout(switchTimer);
    const request = ++switchPollRequest;
    fetch("/api/svc/status", { headers: svcHeaders })
      .then((response) => (response.ok ? response.json() : Promise.reject(response.status)))
      .catch(() => null)
      .then((status) => {
        if (request !== switchPollRequest) return;
        showHosts(status ?? {});
        if (!data) return;
        if (!status) {
          setLiveAvailability("unknown");
          switchState = "unknown";
          switchDetail = null;
          renderSwitch();
          return;
        }
        const wasOnline = online;
        setLiveAvailability(status.tiles?.[data.tile] ?? "unknown");
        const previousGit = activeGit();
        operation = status.operations?.[data.tile] ?? null;
        capabilities = status.hosts?.[data.tile]?.capabilities;
        if (previousGit && !activeGit()) {
          checkConfig();
          refreshHistory(true);
          if (operation?.kind === previousGit) {
            configResult.className = operation.state === "failed" ? "error" : "success";
            const action = previousGit === "push" ? "Push" : "Rebase";
            configResult.textContent = operation.state === "failed"
              ? `${action} failed or could not be confirmed. Check the remote before retrying.`
              : `${action} completed.`;
          }
        }
        const next = status.switch?.[data.tile] ?? "unknown";
        switchDetail = status.switch_detail?.[data.tile] ?? null;
        if (next === "switching") switchError = null;
        // A finished switch made a new generation; fetch it now rather than
        // at the next background refresh.
        const finished = switchState === "switching" && next !== "switching";
        if (finished) {
          refreshHistory(true);
          generations.load();
          checkConfig();
        }
        switchState = next;
        if (!wasOnline && online) checkConfig();
        renderSwitch();
        if (finished || !wasOnline) loadLog();
      })
      .catch(error => console.error("Could not display host status", error))
      .finally(() => {
        if (request === switchPollRequest)
          switchTimer = setTimeout(pollSwitch, switchState === "switching" || activeOperation() ? 3000 : 15000);
      });
  };

  // Kinds as the units record them in their status (services/dotfiles-switch.nix).
  const switchKinds = {
    system: {
      ...switches.system,
      noun: "switch",
      confirm: (tile) => `Commit tracked edits on ${tile}, rebase onto origin/master and switch NixOS and every user’s Home Manager? Services may restart. On success the host will try to push master, including WIP commits, and the generation tag to origin.`,
      title: "Commit any uncommitted changes, rebase onto origin/master and switch",
    },
    upgrade: {
      ...switches.upgrade,
      noun: "upgrade",
      confirm: (tile) =>
        `Run just upgrade on ${tile}? Start on master with no tracked edits. The host rebases onto origin/master, updates all flake inputs and commits changes.
If anything changes, it checks patches, switches NixOS and every user’s home, cleans old generations (keeps at least four), tags the generation and attempts to push master (including local commits) and the tag. Services may restart.`,
      title: "Update all flake inputs, check patches and switch if anything changed",
    },
    test: {
      ...switches.test,
      noun: "system test",
      confirm: (tile) =>
        `Test the current checkout on ${tile}, including tracked edits, and switch every user's Home Manager? Services may restart. The boot default stays unchanged. Home changes persist after reboot. No pull, commit or push.`,
      title: "Temporarily activate local NixOS changes and switch every user’s Home Manager",
    },
    home: {
      ...switches.home,
      noun: "home switch",
      confirm: (tile) =>
        `Commit any uncommitted changes on ${tile}, rebase onto origin/master and switch every user's Home Manager, leaving the system as it is?`,
      title: "Commit any uncommitted changes, rebase onto origin/master and switch every user's Home Manager only",
    },
  };

  // The kind of the run the state is about; a status from before the units
  // recorded one is the full switch's.
  const runKind = () => {
    if (switchKinds[switchDetail?.kind]) return switchDetail.kind;
    if (activeOperation() && switchKinds[operation.kind]) return operation.kind;
    return requestedKind || "system";
  };

  const confirmation = document.getElementById("confirmation");
  const confirmAction = (label, message) => new Promise(resolve => {
    document.getElementById("confirmation-title").textContent = `${label} · ${data.tile}`;
    document.getElementById("confirmation-message").textContent = message;
    document.getElementById("approve").textContent = label;
    confirmation.returnValue = "cancel";
    confirmation.addEventListener("close", () => resolve(confirmation.returnValue === "approve"), { once: true });
    confirmation.showModal();
  });

  const doSwitch = async (kind) => {
    if (configAction || requestingSwitch || !["idle", "failed"].includes(switchState)) return;
    const spec = switchKinds[kind];
    const tile = data.tile;
    if (!await confirmAction(spec.label, spec.confirm(tile))) return;
    // Polling continues while the sheet is open.
    if (data.tile !== tile || !data.switch || document.getElementById(spec.action).disabled) return;
    requestingSwitch = kind;
    switchError = null;
    renderSwitch();
    try {
      const response = await fetch(`/api/svc/${switchKinds[kind].action}/${encodeURIComponent(data.tile)}`, {
        method: "POST", headers: svcHeaders,
      });
      if (response.status === 401) {
        switchError = { heading: "Login required", reason: "Log in to start this update." };
        if (await confirmAction("Log in", "Log in to use the dashboard controls?")) location.href = "/api/svc/login";
        return;
      }
      if (!response.ok) {
        const body = await response.json().catch(() => null);
        switchError = {
          heading: `Update request failed (HTTP ${response.status})`,
          reason: body?.error || "The server gave no details. Refresh before retrying.",
        };
        return;
      }
      requestedKind = kind;
      switchState = "switching";
      switchDetail = null;
      clearTimeout(switchTimer);
      switchPollRequest++;
      switchTimer = setTimeout(pollSwitch, 3000);
    } catch (error) {
      switchError = {
        heading: "Update request unconfirmed",
        reason: `${error.message}. Refresh to check whether the update started before retrying.`,
      };
    } finally {
      requestingSwitch = null;
      renderSwitch();
    }
  };

  const renderStages = (state) => {
    const { stage, started_at, finished_at, result, push, push_message } = state === "unknown" ? {} : switchDetail || {};
    const live = state === "switching";
    const end = live ? Date.now() / 1000 : finished_at;
    document.getElementById("duration").textContent = started_at && end
      ? `${live ? "Elapsed" : "Duration"} ${duration(Math.max(0, end - started_at))}` : "";
    const kind = runKind();
    const upgrade = kind === "upgrade";
    const system = kind === "system" || upgrade;
    const steps = [["pull", "Sync"]];
    if (kind === "test") steps.push(["build", "Build"], ["test", "Test"]);
    if (upgrade) steps.push(["update", "Inputs"]);
    if (stage === "unchanged") {
      steps.push(["unchanged", "Up to date"]);
    } else {
      if (upgrade) steps.push(["patches", "Patches"]);
      if (system) steps.push(["build", "Build"], ["record", "Record"], ["activate", "Activate"]);
      steps.push(["home", "Home"]);
      if (stage === "home-others") steps.push(["home-others", "Other users"]);
      if (upgrade) steps.push(["clean", "Clean"]);
      // Finish reports the push separately from the switch result.
      if (system) steps.push(["push", "Push"]);
    }
    const index = steps.findIndex(([key]) => key === stage);
    const list = document.getElementById("stages");
    list.hidden = index < 0 || (!live && state !== "failed" && result !== "success");
    if (list.hidden) return;
    list.replaceChildren(...steps.map(([key, label], i) => {
      if (key === "push") {
        const outcome = push === "success" ? "done" : push === "failed" ? "failed" : "";
        return el("li", { class: outcome, title: push_message || false },
          outcome === "done" ? "✓ " + label : label);
      }
      const done = i < index || (i === index && state === "idle" && result === "success");
      const active = !done && i === index;
      return el("li", { class: done ? "done" : active ? state : "", "aria-current": active && "step" },
        done ? "✓ " + label : label);
    }));
  };

  // The unit's stages (services/dotfiles-switch.nix).
  const stageLabels = {
    pull: "pulling origin/master",
    update: "updating flake inputs",
    patches: "checking patches",
    clean: "cleaning old generations",
    build: "building the system",
    record: "recording the commit",
    activate: "activating the system",
    test: "activating the test configuration",
    home: "switching Home Manager",
    "home-others": "switching the other users' homes",
  };

  const activity = document.getElementById("activity");
  const switchOutput = document.getElementById("switch-output");
  const activityToggle = document.getElementById("activity-toggle");
  const activityDetails = document.getElementById("activity-details");
  const expandActivity = (open) => {
    activityDetails.hidden = !open;
    if (!open) switchOutput.open = false;
    activityToggle.setAttribute("aria-expanded", String(open));
    activityToggle.textContent = open ? "Hide" : "Details";
  };
  activityToggle.addEventListener("click", () => expandActivity(activityDetails.hidden));

  const renderActivity = (state) => {
    const detail = switchDetail || {};
    const stage = stageLabels[detail.stage] || detail.stage;
    const label = switchKinds[runKind()].label;
    let outcome = "unknown";
    let heading = "Update status unavailable";
    let reason = "Refresh to check the host before trying again.";
    if (activeGit()) {
      outcome = "switching";
      heading = activeGit() === "rebase" ? "Rebasing local master…" : "Pushing configuration…";
      reason = "";
    } else if (requestingSwitch || !switchState) {
      heading = requestingSwitch ? "Submitting update…" : "Checking update status…";
      reason = "";
    } else if (switchError) {
      outcome = "request-error";
      heading = switchError.heading;
      reason = switchError.reason;
    } else if (state === "switching") {
      outcome = state;
      heading = `${label} in progress`;
      reason = stage ? `Currently ${stage}.` : "Waiting for the host to report its first step.";
    } else if (state === "failed") {
      outcome = state;
      heading = `${label} failed${stage ? " while " + stage : ""}`;
      reason = detail.message || (detail.result && detail.result !== "success"
        ? `Service result: ${detail.result}. Check the switch output for details.`
        : "The host supplied no reason. Check the switch output for details.");
    } else if (state === "idle" && detail.result === "success") {
      outcome = "success";
      heading = detail.stage === "unchanged" ? "Already up to date · switch skipped" : `${label} succeeded`;
      reason = detail.tag ? `Generation tagged ${detail.tag}.` : "";
      if (runKind() === "test") reason = "Boot default unchanged. Home Manager changes persist after reboot.";
      if (detail.push === "success") reason += detail.tag
        ? " Pushed to origin." : "Master pushed to origin without a generation tag.";
      if (detail.push === "failed") {
        heading += " · push failed";
        reason += " Could not push to origin. Check the switch output for Git’s error.";
      }
      reason = reason.trim();
    } else if (state === "idle") {
      heading = "No confirmed update result";
      reason = "The switch service is idle. No completed result was reported.";
    }

    // Only beside the host's own report, not a Git or request outcome.
    const skipped = !activeGit() && ["switching", "failed", "success"].includes(outcome) && detail.skipped;
    if (skipped) reason = `${reason} ${skipped}`.trim();

    activity.dataset.outcome = outcome;
    // Avoid repeating the same announcement on every poll.
    for (const [id, text] of [["outcome", heading], ["reason", reason]]) {
      const node = document.getElementById(id);
      if (node.textContent !== text) node.textContent = text;
    }
    const live = outcome === "switching";
    const timestamp = activeGit() ? (activeOperation() && operation.started_at)
      : live ? detail.started_at : detail.finished_at;
    const hasRun = live || outcome === "failed" || outcome === "success";
    document.getElementById("run-time").textContent = hasRun && timestamp
      ? `${live ? "Started" : "Finished"} ${date(timestamp)}` : "";
    const pushFailed = outcome === "success" && detail.push === "failed";
    activity.classList.toggle("push-failed", pushFailed);
    const compact = outcome === "success" && !pushFailed && !skipped;
    activity.classList.toggle("compact", compact);
    activityToggle.hidden = !compact;
    const run = compact ? `${runKind()}-${detail.finished_at}` : "";
    if (activity.dataset.run !== run) {
      activity.dataset.run = run;
      expandActivity(!compact || switchOutput.open);
    }
    renderStages(hasRun && !activeGit() ? state : "unknown");
  };

  const renderSwitch = () => {
    document.getElementById("switch-panel").hidden = !online || !data.switch;
    activity.hidden = !online || !data.switch || hostView() !== "#target";
    if (!data.switch) return;
    const state = switchState ?? "unknown";
    const current = runKind();
    for (const [kind, spec] of Object.entries(switchKinds)) {
      const button = document.getElementById(spec.action);
      // Only the active action shows progress. All four share the checkout.
      const own = kind === current ? state : "idle";
      button.dataset.state = own;
      button.disabled = !online || !supported(spec.action) || !!activeGit() || activeOperation() || !!requestingSwitch || !["idle", "failed"].includes(state);
      button.textContent = requestingSwitch === kind ? "Requesting…" : own === "switching" ? `${spec.label}…` : spec.label;
      button.title =
        own === "failed"
          ? `The last ${spec.noun} failed; see journalctl -u ${spec.unit} on the host. Click to retry.`
          : spec.title;
    }
    configControls();
    renderActivity(state);
    scheduleLog();
  };

  const checkButton = document.getElementById("check-config");
  const rebaseButton = document.getElementById("rebase-config");
  const pushButton = document.getElementById("push-config");
  const configStatus = document.getElementById("config-status");
  const configSummary = document.getElementById("config-summary");
  const configResult = document.getElementById("config-result");
  const configUrl = () => `/api/svc/config/${encodeURIComponent(data.tile)}`;

  const countLabel = (count, label) => `${count} ${label}${count === 1 ? "" : "s"}`;

  const configControls = () => {
    document.getElementById("config-panel").hidden = !data.switch;
    checkButton.disabled = !online || checkingConfig || !!activeGit();
    const busy = checkButton.disabled || activeOperation() || !configReport || !!requestingSwitch ||
      !["idle", "failed"].includes(switchState);
    pushButton.disabled = busy || !supported("config-push") || !!configReport.blocked;
    rebaseButton.disabled = busy || !supported("config-rebase") || configReport.rebase_blocked !== "";
    rebaseButton.textContent = activeGit() === "rebase" ? "Rebasing…" : "Rebase";
    pushButton.textContent = activeGit() === "push" ? "Pushing…" : "Push config";
  };

  const checkConfig = async () => {
    if (hostView() !== "#target" || !online || !data?.switch || checkingConfig || activeGit()) return;
    checkingConfig = true;
    configReport = null;
    configControls();
    configSummary.replaceChildren();
    configStatus.classList.remove("error");
    configStatus.textContent = "Comparing this checkout with origin/master…";
    try {
      const response = await fetch(configUrl(), { headers: svcHeaders, cache: "no-store" });
      if (response.status === 401) {
        configStatus.replaceChildren(el("a", { href: "/api/svc/login" }, "Log in"), " to manage this host’s config.");
        return;
      }
      const body = await response.json().catch(() => null);
      if (!response.ok || !body?.token) throw new Error(body?.error || "Git comparison unavailable on this host.");
      const { branch, ahead, behind, tags, changed, files, blocked } = body;
      const relation = [ahead && `${ahead} ahead`, behind && `${behind} behind`].filter(Boolean).join(" · ") || "Up to date";
      configSummary.replaceChildren(...[
        el("p", { class: "muted" }, `${changed ? "Tracked edits" : "Clean"} · ${relation} · Checked ${new Date().toLocaleTimeString()}`),
        branch !== "master" && el("p", { class: "error" }, `Checked out: ${branch}`),
        changed && el("details", {},
          el("summary", {}, `${countLabel(changed, "tracked file")} with edits`),
          el("ul", {}, files.map(file => el("li", {}, file))),
          changed > files.length && `and ${changed - files.length} more`),
        tags.length && el("p", {}, `Tags to push: ${tags.join(", ")}`),
      ].filter(Boolean));
      configStatus.textContent = behind && branch === "master"
        ? (body.rebase_blocked ?? "Update this host’s dashboard service to enable Rebase.") ||
          "Rebase local master onto origin/master before pushing."
        : blocked || "Push publishes master and generation tags without switching. Untracked files stay local.";
      configReport = body;
    } catch (error) {
      configStatus.textContent = error.message;
      configStatus.classList.add("error");
    } finally {
      checkingConfig = false;
      configControls();
    }
  };

  checkButton.addEventListener("click", () => { checkConfig(); refreshHistory(true); });
  const changeConfig = async (action) => {
    const rebase = action === "rebase";
    const button = rebase ? rebaseButton : pushButton;
    if (button.disabled) return;
    const { token, local, remote, ahead, behind, tags, changed } = configReport;
    const wip = changed ? `Commit ${countLabel(changed, "tracked file")} as WIP, then push` : "Push";
    const message = rebase
      ? `Local master · ${local.slice(0, 10)}
origin/master · ${remote.slice(0, 10)}
Bring in ${countLabel(behind, "remote commit")}${ahead ? ` and replay ${countLabel(ahead, "local commit")} with new IDs` : ""}?
Conflicts abort the rebase. No switch, tag changes or push.`
      : `Local master · ${local.slice(0, 10)}
${wip} master to origin?
${countLabel(ahead, "local commit")}, ${countLabel(tags.length, "generation tag")}. Untracked files stay local.`;
    if (!await confirmAction(button.textContent, message)) return;
    if (button.disabled || configReport?.token !== token) return;
    configAction = action;
    configReport = null;
    renderSwitch();
    configResult.className = "";
    configResult.textContent = rebase ? "Rechecking and rebasing local master…" : "Rechecking the checkout and pushing to origin…";
    try {
      const url = rebase ? `${configUrl()}/rebase/${token}` : `${configUrl()}/${token}`;
      const response = await fetch(url, { method: "POST", headers: svcHeaders });
      const body = await response.json().catch(() => null);
      if (response.status === 409 && body?.error) {
        configResult.className = "error";
        configResult.textContent = body.error;
        return;
      }
      if (!response.ok || !(rebase ? body?.rebased : body?.pushed))
        throw new Error(body?.error || `HTTP ${response.status}. Check the remote before retrying.`);
      configResult.className = "success";
      configResult.textContent = rebase
        ? `Rebased local master onto ${remote.slice(0, 10)}. Now at ${body.rebased.slice(0, 10)}.`
        : `Pushed ${body.pushed.slice(0, 10)} to origin/master with ${countLabel(body.tags.length, "generation tag")}.`;
    } catch (error) {
      configResult.className = "error";
      configResult.textContent = `${rebase ? "Rebase" : "Push"} unconfirmed. ${error.message}`;
    } finally {
      configAction = null;
      operation = null;
      refreshHistory(true);
      pollSwitch();
      renderSwitch();
      checkConfig();
    }
  };

  rebaseButton.addEventListener("click", () => changeConfig("rebase"));
  pushButton.addEventListener("click", () => changeConfig("push"));

  const scheduleLog = () => {
    if (activity.hidden || !switchOutput.open || switchState !== "switching") {
      clearTimeout(logTimer);
      logTimer = null;
    } else if (logTimer === null && !logLoading) {
      logTimer = setTimeout(() => { logTimer = null; loadLog(); }, 3000);
    }
  };

  const loadLog = async () => {
    if (!online || logLoading || !data?.switch || activity.hidden || !switchOutput.open) return;
    logLoading = true;
    const status = document.getElementById("log-status");
    status.textContent = "Fetching output…";
    document.getElementById("refresh-log").disabled = true;
    try {
      const response = await fetch(`/api/svc/switch-log/${encodeURIComponent(data.tile)}`, { headers: svcHeaders });
      // Behind the dashboard login, like the switch itself (controls.nix).
      if (response.status === 401) {
        const login = document.createElement("a");
        login.href = "/api/svc/login";
        login.textContent = "Log in";
        status.replaceChildren(login, " to see the switch output.");
        return;
      }
      if (!response.ok) throw new Error(response.status === 404 ? "Switch output unavailable on this host" : (await response.json()).error || "Switch output unavailable");
      const result = await response.json();
      const output = document.getElementById("log-output");
      const atBottom = output.scrollHeight - output.scrollTop - output.clientHeight < 24;
      const position = output.scrollTop;
      output.textContent = result.output || "No switch output recorded in this boot.";
      output.scrollTop = atBottom ? output.scrollHeight : position;
      status.textContent = `Fetched ${date(result.fetched_at)}${result.truncated ? " · output truncated" : ""}`;
    } catch (error) {
      status.textContent = `${error.message}. Previous output retained.`;
    } finally {
      logLoading = false;
      document.getElementById("refresh-log").disabled = false;
      scheduleLog();
    }
  };

  for (const [kind, spec] of Object.entries(switchKinds)) {
    document.querySelector("#switch-panel .actions").append(
      el("button", { type: "button", id: spec.action, onclick: () => doSwitch(kind) }, spec.label),
    );
  }

  document.getElementById("refresh-log").addEventListener("click", loadLog);
  switchOutput.addEventListener("toggle", () => {
    if (switchOutput.open) loadLog();
    else { clearTimeout(logTimer); logTimer = null; }
  });

  const setLiveAvailability = (state) => {
    online = state === "up";
    document.getElementById("availability").hidden = online;
    document.getElementById("checkout").hidden = !online;
    if (!online) {
      confirmation.close("cancel");
      configReport = null;
      document.getElementById("availability-title").textContent = state === "down"
        ? `${data.tile} is offline` : state === "windows" ? `${data.tile} is running Windows` : `${data.tile} status unknown`;
      document.getElementById("availability-detail").textContent = "Controls return when NixOS is reachable. History and previously fetched comparisons use cached data.";
    }
  };

  const generations = createGenerationView();
  const hostView = () => ["#history", "#compare"].includes(location.hash) ? location.hash : "#target";
  const showView = () => {
    const hash = hostView();
    const view = hash === "#target" ? "updates" : hash.slice(1);
    document.getElementById("host-views").hidden = !data;
    for (const link of document.querySelectorAll("#host-views a")) {
      if (link.hash === hash) link.setAttribute("aria-current", "page");
      else link.removeAttribute("aria-current");
    }
    for (const link of picker.querySelectorAll("a")) link.hash = hash;
    for (const panel of document.querySelectorAll("[data-view]"))
      panel.hidden = !data || panel.dataset.view !== view;
    if (!data) return;
    confirmation.close("cancel");
    generations.render();
    renderSwitch();
    if (view === "updates") {
      checkConfig();
      if (switchOutput.open) loadLog();
    }
  };

  const showHosts = status => {
    for (const page of pages) {
      const name = page.name;
      const state = status.tiles?.[name];
      const run = status.operations?.[name];
      const busy = ["accepted", "running"].includes(run?.state) || status.switch?.[name] === "switching";
      const failed = run?.state === "failed" || status.switch?.[name] === "failed" || status.switch_detail?.[name]?.push === "failed";
      page.badge.textContent = state === "up" ? busy ? "Updating" : failed ? "Failed" : "Online"
        : state === "down" ? "Offline" : state === "windows" ? "Windows" : "Unknown";
      page.badge.dataset.state = state === "up" && failed ? "failed" : state;
    }
  };

  // A lane stays open until its parent is drawn. Converging paths reuse
  // the same lane, so a shared commit only gets one node.
  const drawLanes = (row, lanes, sha, parents) => {
    const incoming = lanes.indexOf(sha);
    let lane = incoming >= 0 ? incoming : lanes.indexOf(null);
    if (lane < 0) lane = lanes.length;
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("aria-hidden", "true");
    svg.setAttribute("preserveAspectRatio", "none");
    const line = (from, to, start, end, gap = false) => {
      const path = document.createElementNS(svg.namespaceURI, "path");
      path.setAttribute("d", `M${from * 14 + 7},${start} L${to * 14 + 7},${end}`);
      if (gap) path.setAttribute("stroke-dasharray", "3 3");
      svg.append(path);
    };
    lanes.forEach((target, i) => {
      if (target) line(i, i, 0, i === incoming ? 50 : 100);
    });
    lanes[lane] = null;
    for (const [parent, skipped] of Object.entries(parents)) {
      let dest = lanes.indexOf(parent);
      if (dest < 0) {
        dest = lanes[lane] === null ? lane : lanes.indexOf(null);
        if (dest < 0) dest = lanes.length;
        lanes[dest] = parent;
      }
      line(lane, dest, 50, 100, skipped > 0);
    }
    const width = 14 * lanes.length;
    svg.setAttribute("viewBox", `0 0 ${width} 100`);
    svg.setAttribute("width", width);
    row.style.setProperty("--node", `${lane * 14 + 7}px`);
    row.style.paddingLeft = `${width + 8}px`;
    row.append(svg);
    while (lanes.length && !lanes.at(-1)) lanes.pop();
  };

  const renderGraph = ({ hosts, commits, remote, cached }) => {
    const list = el("ol");
    const lanes = [];
    const notes = [];
    for (const [name, info] of Object.entries(hosts)) {
      if (!info.local) notes.push(`${name} · ${info.refreshing ? "Checking…" : "Checkout unavailable"}`);
      else if (info.cached) notes.push(`${name} · Cached ${ago(info.fetched)}`);
      if (info.local && info.partial) notes.push(`${name} · Partial history`);
      if (!info.running && info.local) notes.push(`${name} · Running commit unknown`);
    }
    for (const { sha, subject, parents, tags } of commits) {
      const row = el("li");
      drawLanes(row, lanes, sha, parents);
      const refs = el("div", { class: "refs" }, commit(sha, 10));
      if (sha === remote) refs.append(el("span", { class: "remote-ref" }, "origin/master" + (cached ? " · cached" : "")));
      for (const [name, info] of Object.entries(hosts)) {
        if (sha !== info.local && sha !== info.running) continue;
        if (name === data?.tile) row.classList.add("deployed");
        const suffix = info.cached ? " · cached" : "";
        if (sha === info.local) refs.append(el("span", { class: "local-ref" }, `${name} · Local${suffix}`));
        if (sha === info.running) {
          const generation = info.generation;
          const matches = generation?.revision?.replace(/-dirty$/, "") === sha;
          const number = matches ? ` #${generation.number}` : "";
          const dirty = matches && generation.revision.endsWith("-dirty") ? " · dirty base" : "";
          refs.append(el("strong", {}, `${name} · Running${number}${dirty}${generation?.cached ? " · cached" : suffix}`));
        }
      }
      row.append(refs, el("p", {}, subject || "Commit details unavailable"));
      if (tags.length) row.append(el("div", { class: "generation-tags" }, tags.map(tag => el("span", {}, tag))));
      for (const [parent, count] of Object.entries(parents)) {
        if (count) row.append(el("small", { class: "muted" }, `${countLabel(count, "more commit")} to ${parent.slice(0, 7)}`));
      }
      list.append(row);
    }
    document.getElementById("commit-tree").replaceChildren(list);
    document.getElementById("graph-note").textContent = notes.join(" · ");
  };

  let historyTimer, historyRequest = 0;
  let jumpToHost = Boolean(location.hash);
  const refreshHistory = async (force = false) => {
    clearTimeout(historyTimer);
    const request = ++historyRequest;
    const label = document.getElementById("load-status");
    try {
      const response = await fetch("/api/svc/config/" + (force ? "?refresh=1" : ""), { headers: svcHeaders, cache: "no-store" });
      if (request !== historyRequest) return;
      if (response.status === 401) {
        label.replaceChildren(el("a", { href: "/api/svc/login" }, "Log in to see Git history"));
        return;
      }
      if (response.status === 403) {
        label.textContent = "Git history requires Tailscale";
        return;
      }
      if (!response.ok) throw new Error();
      const graph = await response.json();
      if (request !== historyRequest) return;
      renderGraph(graph);
      if (jumpToHost && graph.commits.length) {
        document.getElementById("target").scrollIntoView();
        jumpToHost = false;
      }
      const pending = Object.values(graph.hosts).some(info => info.refreshing);
      label.textContent = pending ? "Refreshing…" : graph.commits.length ? "" : "No history available";
      historyTimer = setTimeout(refreshHistory, pending ? 2000 : 60000);
    } catch {
      if (request === historyRequest) label.textContent = "Git history unavailable";
    }
  };

  document.getElementById("refresh").addEventListener("click", () => {
    switchError = null;
    refreshHistory(true);
    pollSwitch();
    if (data) generations.load(online);
    checkConfig();
  });

  // Each selection has its own document. No previous log, token or pending
  // response can be applied to a different host.
  const picker = document.getElementById("host-picker");
  window.addEventListener("hashchange", () => {
    showView();
    document.getElementById("target").scrollIntoView();
  });
  fetch("/api/svc/tiles", { headers: svcHeaders })
    .then(response => response.json())
    .then(({ tiles }) => {
      pages = tiles.filter(tile => tile.page && tile.controls.includes("switch"));
      for (const page of pages) {
        const selected = page.page === host;
        page.badge = el("small", {}, "Checking…");
        const link = el("a", { href: `?host=${encodeURIComponent(page.page)}#target`,
          "aria-current": selected ? "page" : false }, page.name, page.badge);
        picker.append(link);
        if (selected) {
          data = { tile: page.name, switch: true };
          document.getElementById("host-title").textContent = page.name;
          document.title = `Config · ${page.name}`;
          document.querySelector("#switch-panel h2").textContent = `Controls · ${page.name}`;
          document.getElementById("config-title").textContent = `Local repository · ${page.name}`;
          picker.scrollLeft = link.offsetLeft - picker.offsetLeft;
        }
      }
      if (host && !data) document.getElementById("host-title").textContent = "Unknown host · select another";
      showView();
      if (data) generations.load();
      pollSwitch();
    })
    .catch(() => { picker.textContent = "Could not load hosts. Reload the page to retry."; })
    .finally(() => refreshHistory());
  window.addEventListener("pagehide", () => confirmation.close("cancel"));
  window.addEventListener("pageshow", event => { if (event.persisted) location.reload(); });
})();
