// A host page: the host's generations, what changed between them and whether
// it runs what master builds, from svcctl's host_pages.py (hosts.nix). The switch buttons
// and their state are svcctl's, the same as on the host's dashboard tile
// (controls.js). All three actions share one state there.
(() => {
  const host = new URLSearchParams(location.search).get("host") || "";
  const repo = document.body.dataset.repo;
  const svcHeaders = { "X-Svcctl": "1" };
  let data = null;
  let loadTimer = null;
  let loading = false;
  let requestingSwitch = null;
  // The kind last started from this page, until the host's status says.
  let requestedKind = null;
  let switchError = null;
  let configReport = null;
  let checkingConfig = false;
  let pushingConfig = false;
  let comparison = null;
  let comparisonRequest = 0;
  let logLoading = false;
  let logTimer = null;
  let lastHistory = "";
  // "idle"/"switching"/"failed"/"unknown", from svcctl's status.
  let switchState = null;
  // The status the host keeps of that run, from svcctl's status, or null.
  let switchDetail = null;
  let switchTimer = null;
  let switchPollRequest = 0;
  // Generation number -> {diff} or {error} once fetched, for expanded rows.
  const diffs = {};
  const expanded = new Set();

  const el = (tag, attrs = {}, ...children) => {
    const node = document.createElement(tag);
    for (const [key, value] of Object.entries(attrs)) {
      if (value == null || value === false) continue;
      if (key.startsWith("on")) node.addEventListener(key.slice(2), value);
      else node.setAttribute(key, value);
    }
    node.append(...children.flat().filter((child) => child != null && child !== false));
    return node;
  };

  const ago = (seconds) => {
    if (seconds == null) return "never";
    const elapsed = Math.max(0, Date.now() / 1000 - seconds);
    if (elapsed < 60) return "just now";
    if (elapsed < 3600) return `${Math.floor(elapsed / 60)} min ago`;
    if (elapsed < 86400) return `${Math.floor(elapsed / 3600)} h ago`;
    return `${Math.floor(elapsed / 86400)} d ago`;
  };

  const date = (seconds) =>
    new Date(seconds * 1000).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" });

  // Recorded as "<rev>" or "<rev>-dirty" (services/dotfiles-switch.nix). A
  // commit made and switched to here but not pushed yet has no page on
  // GitHub until it is.
  const splitRevision = (revision) => {
    const [rev, dirty] = (revision || "").split("-");
    return { rev, dirty: dirty === "dirty" };
  };

  const commit = (revision, length = 7) => {
    if (!revision)
      return el(
        "span",
        { class: "commit muted", title: "Switched before commits were recorded" },
        "—",
      );
    const { rev, dirty } = splitRevision(revision);
    return el(
      "span",
      { class: "commit" },
      el("a", { href: `${repo}/commit/${rev}`, target: "_blank", rel: "noopener", title: rev }, rev.slice(0, length)),
      dirty && el("span", { class: "tag dirty", title: "Built with uncommitted changes" }, "dirty"),
    );
  };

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
        document.getElementById("load-status").textContent = data.refreshing
          ? "Refreshing…" : data.report ? `${data.error ? "Cached report" : "Reported"} ${ago(data.fetched_at)}` : "No report yet";
        if (first) {
          pollSwitch();
          if (data.switch) checkConfig();
        }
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

  const pollSwitch = () => {
    clearTimeout(switchTimer);
    const request = ++switchPollRequest;
    fetch("/api/svc/status", { headers: svcHeaders })
      .then((response) => (response.ok ? response.json() : Promise.reject(response.status)))
      .then((status) => {
        if (request !== switchPollRequest) return;
        setLiveAvailability(status.tiles?.[data.tile] === "up");
        const next = status.switch?.[data.tile] ?? "unknown";
        switchDetail = status.switch_detail?.[data.tile] ?? null;
        if (next === "switching") switchError = null;
        // A finished switch made a new generation; fetch it now rather than
        // at the next background refresh.
        if (switchState === "switching" && next !== "switching") {
          load(true);
          checkConfig();
          if (document.getElementById("switch-output").open) loadLog();
        }
        switchState = next;
        renderSwitch();
      })
      .catch(() => {
        if (request !== switchPollRequest) return;
        setLiveAvailability(false);
        switchState = "unknown";
        switchDetail = null;
        renderSwitch();
      })
      .finally(() => {
        if (request === switchPollRequest)
          switchTimer = setTimeout(pollSwitch, switchState === "switching" ? 3000 : 15000);
      });
  };

  // Kinds as the units record them in their status (services/dotfiles-switch.nix).
  const switchKinds = {
    system: {
      id: "switch",
      action: "switch",
      unit: "dotfiles-switch",
      label: "Full switch",
      noun: "switch",
      confirm: (tile) => `Commit tracked edits on ${tile}, rebase onto origin/master and switch NixOS and every user’s Home Manager? Services may restart. On success the host will try to push master, including WIP commits, and the generation tag to origin.`,
      title: "Commit any uncommitted changes, rebase onto origin/master and switch",
    },
    test: {
      id: "system-test",
      action: "system-test",
      unit: "dotfiles-system-test",
      label: "System test",
      noun: "system test",
      confirm: (tile) =>
        `Test the current checkout on ${tile}, including tracked edits, and switch every user's Home Manager? Services may restart. The boot default stays unchanged. Home changes persist after reboot. No pull, commit or push.`,
      title: "Temporarily activate local NixOS changes and switch every user’s Home Manager",
    },
    home: {
      id: "home-switch",
      action: "home-switch",
      unit: "dotfiles-home-switch",
      label: "Home only",
      noun: "home switch",
      confirm: (tile) =>
        `Commit any uncommitted changes on ${tile}, rebase onto origin/master and switch every user's Home Manager, leaving the system as it is?`,
      title: "Commit any uncommitted changes, rebase onto origin/master and switch every user's Home Manager only",
    },
  };

  // The kind of the run the state is about; a status from before the units
  // recorded one is the full switch's.
  const runKind = () => switchKinds[switchDetail?.kind] ? switchDetail.kind : requestedKind || "system";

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
    if (pushingConfig || requestingSwitch || !["idle", "failed"].includes(switchState)) return;
    const spec = switchKinds[kind];
    const tile = data.tile;
    if (!await confirmAction(spec.label, spec.confirm(tile))) return;
    // Polling continues while the sheet is open.
    if (data.tile !== tile || !data.switch || document.getElementById(spec.id).disabled) return;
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

  const statusLabels = {
    current: "Running system matches the evaluated build",
    pending: "Evaluated build awaiting activation",
    differs: "Running system differs from the evaluated build",
    unknown: "Deploy status unknown",
  };

  const duration = (seconds) => {
    const minutes = Math.floor(seconds / 60);
    if (minutes >= 1440) return `${Math.floor(minutes / 1440)}d ${Math.floor(minutes / 60) % 24}h`;
    if (minutes >= 60) return `${Math.floor(minutes / 60)}h ${minutes % 60}m`;
    return `${minutes}m ${Math.floor(seconds % 60)}s`;
  };

  const renderStages = (state) => {
    const { stage, started_at, finished_at, result, push, push_message } = state === "unknown" ? {} : switchDetail || {};
    const live = state === "switching";
    const end = live ? Date.now() / 1000 : finished_at;
    document.getElementById("duration").textContent = started_at && end
      ? `${live ? "Elapsed" : "Duration"} ${duration(Math.max(0, end - started_at))}` : "";
    const steps = runKind() === "test" ? [["build", "Build"], ["test", "Test"]] : [["pull", "Sync"]];
    if (runKind() === "system") steps.push(["build", "Build"], ["record", "Record"], ["activate", "Activate"]);
    steps.push(["home", "Home"]);
    if (stage === "home-others") steps.push(["home-others", "Other users"]);
    // Not a stage of the unit: finish pushes after the last one, and reports
    // the outcome apart from the run's result.
    if (runKind() === "system") steps.push(["push", "Push"]);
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
    build: "building the system",
    record: "recording the commit",
    activate: "activating the system",
    test: "activating the test configuration",
    home: "switching Home Manager",
    "home-others": "switching the other users' homes",
  };

  const activityToggle = document.getElementById("activity-toggle");
  const activityDetails = document.getElementById("activity-details");
  const expandActivity = (open) => {
    activityDetails.hidden = !open;
    activityToggle.setAttribute("aria-expanded", String(open));
    activityToggle.textContent = open ? "Hide" : "Details";
  };
  activityToggle.addEventListener("click", () => expandActivity(activityDetails.hidden));

  const renderActivity = (state) => {
    const detail = switchDetail || {};
    const stage = stageLabels[detail.stage] || detail.stage;
    const label = { system: "Full switch", home: "Home update", test: "System test + home" }[runKind()];
    let outcome = "unknown";
    let heading = "Update status unavailable";
    let reason = "Refresh to check the host before trying again.";
    if (requestingSwitch || !switchState) {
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
      heading = `${label} succeeded`;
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

    const activity = document.getElementById("activity");
    activity.dataset.outcome = outcome;
    // Avoid repeating the same announcement on every poll.
    for (const [id, text] of [["outcome", heading], ["reason", reason]]) {
      const node = document.getElementById(id);
      if (node.textContent !== text) node.textContent = text;
    }
    const live = outcome === "switching";
    const timestamp = live ? detail.started_at : detail.finished_at;
    const hasRun = live || outcome === "failed" || outcome === "success";
    document.getElementById("run-time").textContent = hasRun && timestamp
      ? `${live ? "Started" : "Finished"} ${date(timestamp)}` : "";
    const pushFailed = outcome === "success" && detail.push === "failed";
    activity.classList.toggle("push-failed", pushFailed);
    const compact = outcome === "success" && !pushFailed;
    activity.classList.toggle("compact", compact);
    activityToggle.hidden = !compact;
    const run = compact ? `${runKind()}-${detail.finished_at}` : "";
    if (activity.dataset.run !== run) {
      activity.dataset.run = run;
      expandActivity(!compact);
    }
    document.getElementById("inspect").hidden = outcome !== "failed" && !live && !pushFailed;
    renderStages(hasRun ? state : "unknown");
  };

  const renderSwitch = () => {
    document.getElementById("switch-panel").hidden = !data.switch;
    document.getElementById("activity").hidden = !data.switch || Object.hasOwn(liveViews, location.hash);
    if (!data.switch) return;
    const state = switchState ?? "unknown";
    const current = runKind();
    for (const [kind, spec] of Object.entries(switchKinds)) {
      const button = document.getElementById(spec.id);
      // Only the active action shows progress. All three share the checkout.
      const own = kind === current ? state : "idle";
      button.dataset.state = own;
      button.disabled = pushingConfig || !!requestingSwitch || !["idle", "failed"].includes(state);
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
  const pushButton = document.getElementById("push-config");
  const configStatus = document.getElementById("config-status");
  const configSummary = document.getElementById("config-summary");
  const pushResult = document.getElementById("push-result");
  const configUrl = () => `/api/svc/config/${encodeURIComponent(data.tile)}`;

  const countLabel = (count, label) => `${count} ${label}${count === 1 ? "" : "s"}`;

  const configControls = () => {
    document.getElementById("config-panel").hidden = !data.switch;
    checkButton.disabled = checkingConfig || pushingConfig;
    pushButton.disabled = checkButton.disabled || !configReport || !!configReport.blocked ||
      !!requestingSwitch || !["idle", "failed"].includes(switchState);
    pushButton.textContent = pushingConfig ? "Pushing…" : "Push config";
  };

  const revisionRow = (label, revision, ...details) =>
    el("div", { class: "revision" },
      el("dt", {}, label),
      el("dd", {}, revision ? commit(revision, 10) : "Unknown"),
      el("dd", {}, ...details));

  const checkConfig = async () => {
    if (!data?.switch || checkingConfig || pushingConfig || document.querySelector("[data-view=overview]").hidden) return;
    checkingConfig = true;
    configReport = null;
    renderRunning();
    configControls();
    configSummary.replaceChildren();
    configStatus.classList.remove("error");
    configStatus.textContent = "Comparing this checkout with origin/master…";
    try {
      const response = await fetch(configUrl(), { headers: svcHeaders, cache: "no-store" });
      if (response.status === 401) {
        configStatus.replaceChildren(el("a", { href: "/api/svc/login" }, "Log in"), " to compare and push this host’s config.");
        return;
      }
      const body = await response.json().catch(() => null);
      if (!response.ok || !body?.token) throw new Error(body?.error || "Git comparison unavailable on this host.");
      const { local, remote, branch, ahead, behind, tags, changed, files, blocked } = body;
      const relation = ahead && behind ? `Local: ${ahead} ahead · ${behind} behind`
        : ahead ? `Local is ${countLabel(ahead, "commit")} ahead`
        : behind ? `Local is ${countLabel(behind, "commit")} behind`
        : "Same commit as local master";
      configSummary.replaceChildren(
        revisionRow("Local master", local,
          branch !== "master" && el("p", { class: "error" }, `Checked out: ${branch}`),
          changed ? el("details", {},
            el("summary", {}, `${countLabel(changed, "tracked file")} to commit as WIP`),
            el("ul", {}, files.map(file => el("li", {}, file))),
            changed > files.length && `and ${changed - files.length} more`)
            : "No tracked edits",
          tags.length > 0 && el("p", {}, `Tags to push: ${tags.join(", ")}`)),
        revisionRow("Remote origin/master", remote, relation,
          el("p", { class: "muted" }, `Checked ${new Date().toLocaleTimeString()}`)),
      );
      configStatus.textContent = blocked || "Push publishes master and generation tags without switching. Untracked files stay local.";
      configReport = body;
      renderRunning();
    } catch (error) {
      configStatus.textContent = error.message;
      configStatus.classList.add("error");
    } finally {
      checkingConfig = false;
      configControls();
    }
  };

  checkButton.addEventListener("click", checkConfig);
  pushButton.addEventListener("click", async () => {
    if (pushButton.disabled) return;
    const { token, local, ahead, tags, changed } = configReport;
    const wip = changed ? `Commit ${countLabel(changed, "tracked file")} as WIP, then push` : "Push";
    if (!await confirmAction("Push config", `Local master · ${local.slice(0, 10)}
${wip} master to origin?
${countLabel(ahead, "local commit")}, ${countLabel(tags.length, "generation tag")}. Untracked files stay local.`)) return;
    if (pushButton.disabled || configReport?.token !== token) return;
    pushingConfig = true;
    configReport = null;
    renderRunning();
    renderSwitch();
    pushResult.className = "";
    pushResult.textContent = "Rechecking the checkout and pushing to origin…";
    try {
      const response = await fetch(`${configUrl()}/${token}`, { method: "POST", headers: svcHeaders });
      const body = await response.json().catch(() => null);
      if (!response.ok || !body?.pushed) throw new Error(body?.error || `HTTP ${response.status}. Check the remote before retrying.`);
      pushResult.className = "pushed";
      pushResult.textContent = `Pushed ${body.pushed.slice(0, 10)} to origin/master with ${countLabel(body.tags.length, "generation tag")}.`;
    } catch (error) {
      pushResult.className = "error";
      pushResult.textContent = `Push unconfirmed. ${error.message}`;
    } finally {
      pushingConfig = false;
      renderSwitch();
      checkConfig();
    }
  });

  const renderTree = (current, rev, dirty) => {
    const panel = document.getElementById("commit-tree");
    panel.hidden = !configReport;
    if (!configReport) return;
    const { tree, local, remote } = configReport;
    if (!tree) {
      panel.textContent = "Commit history unavailable on this host.";
      return;
    }
    const split = tree.local.count && tree.remote.count;
    const graph = el("ol", { class: split ? "forked" : "" });
    const gap = (side, count) => {
      if (count) graph.append(el("li", { class: side + " omitted muted" }, countLabel(count, "more commit")));
    };
    let marked = false;
    for (const side of ["local", "remote", "shared"]) {
      const { commits, count, positions, gap: skipped } = tree[side];
      let next = 0;
      commits.forEach((sha, index) => {
        // Older hosts only report a single gap before the running commit.
        const position = positions?.[index] ?? index + (index === commits.length - 1 ? skipped : 0);
        gap(side, position - next);
        next = position + 1;
        const tags = tree.tags?.[sha];
        const running = sha === rev && side !== "remote";
        marked ||= running;
        graph.append(el("li", { class: side + (running ? " deployed" : "") },
          el("div", { class: "refs" },
            commit(sha, 10),
            sha === local && el("span", { class: "local-ref" }, "Local"),
            sha === remote && el("span", { class: "remote-ref" }, "Remote"),
            running && el("strong", {}, `Running #${current.number}${dirty ? " · base" : ""}`)),
          el("p", {}, tree.subjects[sha]),
          tags?.length && el("div", { class: "generation-tags" },
            tags.map(tag => el("span", {}, tag)))));
      });
      if (side !== "shared") gap(side, count - next);
    }
    panel.replaceChildren(el("h3", {}, "Commit history"), graph);
    if (rev && !marked) {
      panel.append(el("p", { class: "muted" }, tree.running === rev
        ? `Running #${current.number} is outside local master’s history.`
        : "Running commit not shown. Refresh to check both reports."));
    }
  };

  const renderRunning = () => {
    const { report } = data;
    const current = report && byPath(report.current);
    const booted = report && byPath(report.booted);
    const reboot = current && booted && current.kernel && booted.kernel && current.kernel !== booted.kernel;
    const { rev, dirty } = splitRevision(current?.revision);
    renderTree(current, rev, dirty);
    let match = "";
    if (rev && configReport) {
      const local = rev === configReport.local;
      const remote = rev === configReport.remote;
      match = local && remote ? "Matches local and remote" : local ? "Matches local only"
        : remote ? "Matches remote only" : "Differs from local and remote";
    }
    document.getElementById("running").replaceChildren(
      revisionRow(current ? `Running #${current.number}` : "Running", rev,
        !current ? (report ? "Generation not listed" : "No host report")
          : !current.revision ? "No commit recorded"
          : dirty ? [el("p", { class: "error" }, "Built with uncommitted edits"),
            match && `Base commit: ${match.toLowerCase()}`] : match,
        reboot && el("span", { class: "tag warn" }, "Reboot for new kernel")));
  };

  const renderSummary = () => {
    renderRunning();
    const { report, master, status, error } = data;
    const current = report && byPath(report.current);
    const booted = report && byPath(report.booted);
    const target = generations().find(g => g.number === status.generation);
    const warning = document.getElementById("report-error");
    warning.hidden = !error;
    warning.textContent = error ? (report ? "Showing cached host report. " : "Host report unavailable. ") + error : "";
    const systems = document.getElementById("systems");
    systems.hidden = false;
    const versions = g => [g?.nixos && `NixOS ${g.nixos}`, g?.kernel && `Linux ${g.kernel}`].filter(Boolean).join(" · ") || "Unknown";
    systems.replaceChildren(...[
      el("h2", {}, "System details"),
      el("dl", { class: "facts" },
        el("dt", {}, "Running"), el("dd", {}, versions(current), current?.date && ` · created ${date(current.date)}`),
        el("dt", {}, "Booted"), el("dd", {}, report?.booted && report.current === report.booted
          ? "Same as running" : booted ? [`#${booted.number} · `, commit(booted.revision), " · ", versions(booted)] : report ? "Unlisted" : "Unknown"),
        report?.uptime != null && [el("dt", {}, "Uptime at report"), el("dd", {}, duration(report.uptime))],
        el("dt", {}, "Last report"), el("dd", {}, data.fetched_at ? date(data.fetched_at) : "Never"),
        el("dt", {}, "Evaluated master"), el("dd", {}, master ? [commit(master.rev), ` · checked ${ago(master.checked_at)}`] : "Not evaluated yet",
          master?.evaluated_at && ` · evaluated ${date(master.evaluated_at)}`),
        el("dt", {}, "NixOS build"), el("dd", {}, statusLabels[status.state],
          target ? ` · #${target.number}` : master?.path && report ? " · Not kept" : ""),
      ),
      master?.error && el("pre", { class: "error" }, master.error),
      !target && status.state === "differs" && configLink(current?.revision, master?.rev),
      current && target && current.path !== target.path &&
        el("button", { type: "button", onclick: () => comparePair(current, target) },
          `Compare running → #${target.number}`),
    ].filter(Boolean));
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
    document.title = `${name} · Aperture Science`;
    document.getElementById("title").textContent = name;
    renderSummary();
    renderSwitch();
    if (location.hash === "#history") renderGenerations();
    updateSelectors();
  };

  const renderMissing = () => {
    document.body.dataset.missing = "true";
    document.getElementById("load-status").textContent = "Host unavailable.";
    document.getElementById("title").textContent = host || "No host";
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

  const scheduleLog = () => {
    if (document.querySelector("[data-view=overview]").hidden || !document.getElementById("switch-output").open || switchState !== "switching") {
      clearTimeout(logTimer);
      logTimer = null;
    } else if (logTimer === null && !logLoading) {
      logTimer = setTimeout(() => { logTimer = null; loadLog(); }, 3000);
    }
  };

  const loadLog = async () => {
    if (logLoading || !data?.switch) return;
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

  const processes = createProcessView(el, duration, svcHeaders);
  const sessions = createSessionView(el, ago, svcHeaders);
  const liveViews = {
    "#processes": document.getElementById("process-link"),
    "#sessions": document.getElementById("session-link"),
  };
  let online = null;
  const setLiveAvailability = (available) => {
    if (online === available) return;
    online = available;
    if (!online) processes.clearSnapshot();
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
  };

  const showView = () => {
    if (Object.hasOwn(liveViews, location.hash) && online === false) {
      history.replaceState(null, "", "#overview");
    }
    const view = Object.hasOwn(liveViews, location.hash) || ["#history", "#compare"].includes(location.hash)
      ? location.hash : "#overview";
    for (const link of document.querySelectorAll("nav a")) {
      if (link.hash === view) {
        link.setAttribute("aria-current", "page");
        const nav = link.parentElement;
        nav.scrollLeft = link.offsetLeft - (nav.clientWidth - link.offsetWidth) / 2;
      } else link.removeAttribute("aria-current");
    }
    for (const panel of document.querySelectorAll("[data-view]")) panel.hidden = "#" + panel.dataset.view !== view;
    document.getElementById("activity").hidden = !data?.switch || Object.hasOwn(liveViews, view);
    sessions.show(view === "#sessions" && online ? data.tile : null);
    processes.show(view === "#processes" && online ? data.tile : null);
    if (view === "#overview") checkConfig();
    if (view === "#history" && data) renderGenerations();
    if (view === "#overview" && document.getElementById("switch-output").open) loadLog();
    scheduleLog();
  };

  const comparePair = (from, to) => {
    document.getElementById("compare-from").value = from.number;
    document.getElementById("compare-to").value = to.number;
    document.getElementById("package-search").value = "";
    document.getElementById("change-kind").value = "";
    location.hash = "compare";
    doCompare();
  };

  for (const [kind, spec] of Object.entries(switchKinds)) {
    document.getElementById(spec.id).addEventListener("click", () => doSwitch(kind));
  }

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
    confirmation.close("cancel");
    window.scrollTo(0, 0);
  });
  showView();
  document.getElementById("refresh").addEventListener("click", () => {
    load(true);
    checkConfig();
    if (location.hash === "#processes") processes.refresh();
    if (location.hash === "#sessions") sessions.refresh();
    switchError = null;
    if (data) pollSwitch();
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
  document.getElementById("inspect").addEventListener("click", () => {
    const output = document.getElementById("switch-output");
    const reveal = () => {
      if (output.open) loadLog();
      else output.open = true;
      output.querySelector("summary").focus();
      output.scrollIntoView({ block: "start" });
    };
    if (document.querySelector("[data-view=overview]").hidden) {
      window.addEventListener("hashchange", reveal, { once: true });
      location.hash = "overview";
    } else reveal();
  });
  document.getElementById("refresh-log").addEventListener("click", loadLog);
  document.getElementById("switch-output").addEventListener("toggle", () => {
    if (document.getElementById("switch-output").open) loadLog();
    else { clearTimeout(logTimer); logTimer = null; }
  });
  document.getElementById("title").textContent = host;
  load(true);
})();
