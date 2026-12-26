const dashboardPage = (() => {
  const host = new URLSearchParams(location.search).get("host") || "";
  const repo = document.body.dataset.repo;
  const svcHeaders = { "X-Svcctl": "1" };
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

  const duration = (seconds) => {
    const minutes = Math.floor(seconds / 60);
    if (minutes >= 1440) return `${Math.floor(minutes / 1440)}d ${Math.floor(minutes / 60) % 24}h`;
    if (minutes >= 60) return `${Math.floor(minutes / 60)}h ${minutes % 60}m`;
    return `${minutes}m ${Math.floor(seconds % 60)}s`;
  };

  return { host, svcHeaders, el, ago, date, commit, splitRevision, duration, repo };
})();
