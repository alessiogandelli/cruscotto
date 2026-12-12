/* Storage & Network: volumes, throughput, interfaces, and where traffic goes. */

import {
  bytes, pct, rate, number, sliceSeries, pairs, uptime, relative, hhmm,
  escapeHtml as esc,
} from "../format.js";
import { panelHead, stat, emptyState, errorState, icon } from "../components.js";
import {
  initChart, setChartOption, baseOption, lineSeries, valueAxis, COLORS,
} from "../charts.js";

const meta = {
  title: "Storage & Network",
  subtitle: "Volumes, throughput and what leaves the machine",
};

const SCOPE_LABEL = {
  local: "local",
  tailnet: "tailnet",
  private: "LAN",
  internet: "internet",
  unknown: "unknown",
};

const SCOPE_CLASS = {
  local: "",
  tailnet: "primary",
  private: "",
  internet: "",
  unknown: "",
};

function mount(el, ctx) {
  const local = { showLocal: false };

  el.innerHTML = `
    <div class="stat-strip" id="infra-stats"></div>
    <div class="grid-12">
      <section class="panel span-5">
        ${panelHead("Volumes", "APFS containers, measured with df")}
        <div id="volumes"></div>
      </section>
      <section class="panel span-7">
        ${panelHead("Disk throughput", "Read plus write across all disks")}
        <div class="chart" id="infra-disk-chart"></div>
      </section>

      <section class="panel span-6">
        ${panelHead("Network throughput", "Physical interfaces, all traffic")}
        <div class="chart" id="infra-net-chart"></div>
      </section>
      <section class="panel span-6">
        ${panelHead("External traffic", "Bytes in and out, loopback excluded")}
        <div class="chart" id="infra-egress-chart"></div>
      </section>

      <section class="panel span-12" style="padding-bottom:12px">
        ${panelHead("Where traffic goes",
          "TCP sockets as counted by nettop: endpoint, process and bytes on each side",
          `<div class="segmented" id="traffic-filter" role="group" aria-label="Traffic scope">
             <button type="button" data-scope="external" class="active">External</button>
             <button type="button" data-scope="all">All</button>
           </div>`)}
        <div class="table-wrap" style="max-height:420px">
          <table class="data" id="traffic-table">
            <thead><tr>
              <th>Destination</th><th>Scope</th><th>Owner</th><th>Process</th>
              <th class="num">Conns</th><th class="num">Out</th><th class="num">In</th>
              <th class="num">First seen</th><th></th>
            </tr></thead>
            <tbody id="traffic-body"><tr><td colspan="9" class="loading-row">Reading nettop…</td></tr></tbody>
          </table>
        </div>
        <div class="panel-foot" id="traffic-foot"></div>
      </section>

      <section class="panel span-6">
        ${panelHead("Egress by process", "External bytes only, ranked by current rate")}
        <div class="mini-list" id="egress-processes"></div>
      </section>
      <section class="panel span-6">
        ${panelHead("New destinations", "First seen in the last hour, newest first")}
        <div class="mini-list" id="new-destinations"></div>
      </section>

      <section class="panel span-6">
        ${panelHead("Interfaces", "Active and physical interfaces")}
        <div id="interfaces"></div>
      </section>
      <section class="panel span-6">
        ${panelHead("Tailscale", "Tailnet status and peers")}
        <div id="tailscale"></div>
      </section>
    </div>`;

  const charts = {
    disk: initChart(el.querySelector("#infra-disk-chart")),
    net: initChart(el.querySelector("#infra-net-chart")),
    egress: initChart(el.querySelector("#infra-egress-chart")),
  };

  el.querySelector("#traffic-filter").addEventListener("click", (event) => {
    const button = event.target.closest("button[data-scope]");
    if (!button) return;
    local.showLocal = button.dataset.scope === "all";
    for (const item of el.querySelectorAll("#traffic-filter button")) {
      item.classList.toggle("active", item === button);
    }
    renderTraffic(el, ctx.state.traffic, local, ctx);
  });

  el.querySelector("#traffic-body").addEventListener("click", (event) => {
    const row = event.target.closest("tr[data-endpoint]");
    if (!row) return;
    const { host, port, process, scope, out, inbound, first, owner, country, ptr } = row.dataset;
    const who = owner
      ? `It is owned by ${owner}${country ? ` (${country})` : ""}${ptr ? `, hostname ${ptr}` : ""}.`
      : "";
    ctx.explain({
      prompt: `Explain this connection: process "${process}" (${scope}) talking to ${host}:${port}. `
        + `${who} It has sent ${out} and received ${inbound}; first seen ${first}. `
        + `Is anything unusual about the destination or the volume?`,
      mode: "explain",
    });
  });

  return {
    update(state) {
      const sample = state.now?.sample;
      if (!sample) return;
      const series = sliceSeries(state.history, state.range);
      renderStats(el, sample, state.network, state.traffic);
      renderVolumes(el, sample);
      renderInterfaces(el, state.network, state.networkError);
      renderTailscale(el, state.network?.tailscale, state.networkError);
      renderTraffic(el, state.traffic, local, ctx, state.trafficError);
      renderEgressProcesses(el, state.traffic, state.trafficError);
      renderNewDestinations(el, state.traffic, state.trafficError);
      drawDisk(charts.disk, series);
      drawNetwork(charts.net, series);
      drawEgress(charts.egress, state.traffic);
    },
    destroy() {
      for (const chart of Object.values(charts)) chart?.dispose();
    },
  };
}

/* ------------------------------------------------------------------ stats */

function renderStats(el, sample, network, traffic) {
  const host = el.querySelector("#infra-stats");
  if (!host) return;
  const usedPct = sample.disk_total ? (sample.disk_used / sample.disk_total) * 100 : null;
  const tailscale = network?.tailscale;
  const swapPct = sample.swap_total ? (sample.swap_used / sample.swap_total) * 100 : null;
  const totals = traffic?.totals || {};
  const internetRows = (traffic?.destinations || []).filter((row) => row.scope === "internet");
  const countries = new Set(internetRows.map((row) => row.net?.country).filter(Boolean));
  host.innerHTML = [
    stat("Data volume", usedPct != null ? pct(usedPct) : "—", `${bytes(sample.disk_free)} free of ${bytes(sample.disk_total)}`),
    stat("Disk I/O", sample.disk_io_mbs != null ? `${number(sample.disk_io_mbs, 2)} MB/s` : "—", "read + write"),
    stat("Download", rate(sample.net_in_rate), "all interfaces"),
    stat("Upload", rate(sample.net_out_rate), "all interfaces"),
    stat("Egress now", traffic ? rate(totals.external_out_rate) : "—",
      traffic ? `${rate(totals.external_in_rate)} in` : "nettop unavailable"),
    stat("Internet peers", traffic ? String(totals.internet ?? 0) : "—",
      traffic ? `${countries.size} countries · ${totals.uncommon || 0} uncommon` : "nettop unavailable"),
    stat("Swap", swapPct != null ? pct(swapPct) : "—", `${bytes(sample.swap_used)} of ${bytes(sample.swap_total)}`),
    stat("Tailscale", tailscale?.available ? (tailscale.online ? "online" : "offline") : "—",
      tailscale?.available ? `${tailscale.peers_online}/${tailscale.peers_total} peers online` : "not detected"),
  ].join("");
}

/* --------------------------------------------------------------- volumes */

function renderVolumes(el, sample) {
  const host = el.querySelector("#volumes");
  if (!host) return;
  const volumes = sample.volumes || [];
  if (!volumes.length) {
    host.innerHTML = emptyState("No volumes reported");
    return;
  }
  host.innerHTML = volumes.map((volume) => {
    const tone = volume.percent >= 95 ? "crit" : volume.percent >= 90 ? "warn" : "";
    const note = volume.mount === "/"
      ? "Read-only system snapshot; space is shared with Data."
      : volume.mount === "/System/Volumes/Data"
        ? "Primary writable volume."
        : "";
    return `<div class="volume">
      <div class="volume-head">
        <span><strong>${esc(volume.label)}</strong> <span class="muted-2 mono">${esc(volume.mount)}</span></span>
        <span class="pct">${pct(volume.percent)}</span>
      </div>
      <div class="meter"><span class="fill ${tone}" style="width:${Math.min(100, volume.percent || 0).toFixed(1)}%"></span></div>
      <div class="volume-sub">${bytes(volume.used)} used · ${bytes(volume.free)} free · ${bytes(volume.total)} total${note ? ` · ${note}` : ""}</div>
    </div>`;
  }).join("");
}

/* --------------------------------------------------------------- traffic */

function renderTraffic(el, traffic, local, ctx, error) {
  const body = el.querySelector("#traffic-body");
  const foot = el.querySelector("#traffic-foot");
  if (!body) return;
  if (error) {
    body.innerHTML = `<tr><td colspan="9">${errorState("Traffic monitor unavailable", error)}</td></tr>`;
    if (foot) foot.textContent = "";
    return;
  }
  if (!traffic) {
    body.innerHTML = `<tr><td colspan="9" class="loading-row">Reading nettop…</td></tr>`;
    return;
  }
  if (!traffic.available) {
    body.innerHTML = `<tr><td colspan="9">${errorState("nettop is not available", traffic.error || "Install macOS command line tools.")}</td></tr>`;
    return;
  }
  const lookup = traffic.netinfo?.enabled !== false;
  const mature = isMature(traffic);
  const rows = (traffic.destinations || [])
    .filter((row) => local.showLocal || row.scope !== "local")
    .sort((a, b) => (b.bytes_out || 0) - (a.bytes_out || 0))
    .slice(0, 40);

  if (!rows.length) {
    body.innerHTML = `<tr><td colspan="9" class="empty">No ${local.showLocal ? "" : "external "}connections right now.</td></tr>`;
  } else {
    body.innerHTML = rows.map((row) => {
      const scopeLabel = SCOPE_LABEL[row.scope] || row.scope;
      const endpoint = `${row.host}:${row.port}`;
      const process = (row.processes || []).join(", ") || "—";
      const net = row.net || null;
      const flags = [
        row.service ? `<span class="chip mono">${esc(row.service)}</span>` : "",
        row.uncommon_port ? '<span class="chip warn">uncommon port</span>' : "",
      ].join(" ");
      return `<tr data-endpoint="${esc(endpoint)}" data-host="${esc(row.host)}" data-port="${esc(row.port)}"
                 data-process="${esc(process)}" data-scope="${esc(scopeLabel)}"
                 data-out="${esc(bytes(row.bytes_out))}" data-inbound="${esc(bytes(row.bytes_in))}"
                 data-first="${esc(row.first_seen ? hhmm(row.first_seen) : "—")}"
                 data-owner="${esc(ownerName(net) || "")}" data-country="${esc(net?.country || "")}"
                 data-ptr="${esc(net?.ptr || "")}">
        <td>
          <span class="mono">${esc(row.host)}</span><span class="muted-2 mono">:${esc(row.port)}</span>
          ${flags}
        </td>
        <td><span class="chip ${SCOPE_CLASS[row.scope] || ""}">${esc(scopeLabel)}</span></td>
        <td>${ownerCell(row, lookup, mature)}</td>
        <td class="name" title="${esc(process)}">${esc(process)}</td>
        <td class="num">${row.connections}</td>
        <td class="num">${bytes(row.bytes_out)}</td>
        <td class="num">${bytes(row.bytes_in)}</td>
        <td class="num muted-2" title="${row.first_seen ? hhmm(row.first_seen) : ""}">${row.first_seen ? relative(row.first_seen) : "—"}</td>
        <td class="num"><span class="icon-btn" title="Explain with Copilot" aria-hidden="true">${icon("copilot", 12)}</span></td>
      </tr>`;
    }).join("");
  }

  if (foot) {
    const totals = traffic.totals || {};
    const connections = ctx?.state?.network?.connections;
    const seen = traffic.seen_count ?? (traffic.new_destinations || []).length;
    foot.innerHTML = `TCP only, counters reported per socket by nettop. `
      + `${totals.sockets ?? 0} sockets in total, ${totals.external_sockets ?? 0} leaving the machine. `
      + (connections?.available
        ? `lsof sees ${connections.established} established sockets for this user, ${connections.listening} listening. `
        : "")
      + `Ownership comes from Team Cymru's DNS service and a PTR lookup, cached for 12 hours. `
      + `The monitor remembers ${seen} destinations since the server started. `
      + `Click a row to ask the Copilot about it.`;
  }
}

function ownerName(net) {
  if (!net || net.status !== "ok") return null;
  return net.org || net.org_raw || null;
}

const NEW_COUNTRY_WINDOW = 15 * 60 * 1000;

/* Right after a restart every country is "new" because the baseline is empty.
   Only flag countries once the monitor has been running long enough to have a
   meaningful baseline. */
function isMature(traffic) {
  const start = traffic?.series?.ts?.[0];
  return Boolean(start) && Date.now() - start > NEW_COUNTRY_WINDOW;
}

function isNewCountry(row, mature = true) {
  if (!mature || row.scope !== "internet" || !row.country_first_seen) return false;
  return Date.now() - row.country_first_seen < NEW_COUNTRY_WINDOW;
}

function ownerCell(row, lookup, mature) {
  if (row.scope !== "internet") {
    return '<span class="muted-2">—</span>';
  }
  if (!lookup) {
    return '<span class="muted-2">lookup off</span>';
  }
  const net = row.net;
  if (!net) {
    return '<span class="muted-2">unknown</span>';
  }
  if (net.status === "pending") {
    return '<span class="muted-2">resolving…</span>';
  }
  if (net.status === "unknown") {
    return '<span class="chip" title="The address has no registered origin prefix">unregistered</span>';
  }
  const name = ownerName(net);
  const country = net.country
    ? `<span class="chip mono" title="${esc(net.country_name || net.country)}">${esc(net.country)}</span>`
    : "";
  const fresh = isNewCountry(row, mature)
    ? '<span class="chip warn" title="First destination in this country since the server started">new country</span>'
    : "";
  const asn = net.asn ? `AS${net.asn}` : "";
  const detail = [asn, net.ptr || net.country_name].filter(Boolean).join(" · ");
  return `<div class="owner">
      <span class="owner-name" title="${esc(net.org_raw || name || "")}">${esc(name || "unknown")}</span>
      ${country}
      ${fresh}
    </div>
    <div class="owner-sub mono" title="${esc(detail)}">${esc(detail || "—")}</div>`;
}

function renderEgressProcesses(el, traffic, error) {
  const host = el.querySelector("#egress-processes");
  if (!host) return;
  if (error) {
    host.innerHTML = emptyState(error);
    return;
  }
  if (!traffic) {
    host.innerHTML = `<div class="loading-row">Sampling…</div>`;
    return;
  }
  if (!traffic.available) {
    host.innerHTML = emptyState("nettop is not available");
    return;
  }
  const raw = (traffic.processes_external || []).filter((row) => row.out_rate || row.bytes_out);
  if (!raw.length) {
    host.innerHTML = emptyState("No external traffic from a local process right now.");
    return;
  }
  // sshd, opencode and friends can own several sockets/PIDs; merge by name so
  // the list reads like "this program", not "this process instance".
  const merged = new Map();
  for (const row of raw) {
    const entry = merged.get(row.name) || { name: row.name, out_rate: 0, bytes_out: 0, pids: 0 };
    entry.out_rate += row.out_rate || 0;
    entry.bytes_out += row.bytes_out || 0;
    entry.pids += 1;
    merged.set(row.name, entry);
  }
  const rows = [...merged.values()]
    .sort((a, b) => (b.out_rate - a.out_rate) || (b.bytes_out - a.bytes_out))
    .slice(0, 8);
  const max = Math.max(...rows.map((row) => row.out_rate), 1);
  host.innerHTML = rows.map((row) => {
    const width = Math.max(2, (row.out_rate / max) * 100);
    const pids = row.pids > 1 ? ` · ${row.pids} sockets` : "";
    return `<div class="mini-row" title="${esc(row.name)}${pids}">
      <span class="name mono">${esc(row.name)}</span>
      <span class="bar"><span class="fill" style="width:${width.toFixed(1)}%"></span></span>
      <span class="val">↑ ${rate(row.out_rate)} · ${bytes(row.bytes_out)} total</span>
    </div>`;
  }).join("") + `<div class="panel-foot">Rates are the difference between two nettop snapshots; totals are cumulative per socket.</div>`;
}

function renderNewDestinations(el, traffic, error) {
  const host = el.querySelector("#new-destinations");
  if (!host) return;
  if (error) {
    host.innerHTML = emptyState(error);
    return;
  }
  if (!traffic) {
    host.innerHTML = `<div class="loading-row">Sampling…</div>`;
    return;
  }
  if (!traffic.available) {
    host.innerHTML = emptyState("nettop is not available");
    return;
  }
  const rows = [...(traffic.new_destinations || [])]
    .sort((a, b) => b.first_seen - a.first_seen)
    .slice(0, 8);
  const mature = isMature(traffic);
  if (!rows.length) {
    host.innerHTML = emptyState("Nothing new in the last hour. Every destination was already known.");
    return;
  }
  host.innerHTML = rows.map((row) => {
    const net = row.net || {};
    const owner = ownerName(net);
    const country = net.country
      ? `<span class="chip mono" title="${esc(net.country_name || net.country)}">${esc(net.country)}</span>`
      : "";
    return `<div class="dest-row" title="${esc(row.host)}:${esc(row.port)}${row.first_seen ? ` · first seen ${hhmm(row.first_seen)}` : ""}">
      <div class="dest-main">
        <span class="dot ${row.scope === "internet" ? "warn" : "ok"}"></span>
        <span class="mono">${esc(row.host)}<span class="muted-2">:${esc(row.port)}</span></span>
        ${country}
        ${isNewCountry(row, mature) ? '<span class="chip warn">new country</span>' : ""}
        ${row.uncommon_port ? '<span class="chip warn">uncommon</span>' : ""}
      </div>
      <div class="dest-sub">
        ${esc(owner || (row.scope === "internet" ? "owner unknown" : row.scope))}
        · ${esc(row.process || "—")} · ${esc(relative(row.first_seen))}
      </div>
    </div>`;
  }).join("") +
    `<div class="panel-foot">First appearance is measured from when this server started; a restart resets it.</div>`;
}

/* ------------------------------------------------------------- interfaces */

function renderInterfaces(el, network, error) {
  const host = el.querySelector("#interfaces");
  if (!host) return;
  if (error) {
    host.innerHTML = errorState("Interface detail unavailable", error);
    return;
  }
  if (!network) {
    host.innerHTML = `<div class="loading-row">Loading interfaces…</div>`;
    return;
  }
  const interfaces = [...(network.interfaces || [])].sort((a, b) => {
    const score = (item) => (item.status === "active" ? 0 : 1) + (item.inet ? 0 : 1);
    return score(a) - score(b) || a.name.localeCompare(b.name);
  });
  if (!interfaces.length) {
    host.innerHTML = emptyState("No interfaces reported");
    return;
  }
  host.innerHTML = interfaces.map((item) => `
    <div class="iface">
      <span class="dot ${item.status === "active" ? "ok" : ""}"></span>
      <span class="iface-name">${esc(item.name)}</span>
      <span class="iface-kind" title="${esc(item.kind)}">${esc(item.kind)}</span>
      <span class="iface-ip">${esc(item.inet || "no IPv4")}</span>
    </div>`).join("") +
    `<div class="panel-foot">Only active links carry an address. Traffic counters cover TCP, not UDP or ICMP.</div>`;
}

function renderTailscale(el, tailscale, error) {
  const host = el.querySelector("#tailscale");
  if (!host) return;
  if (error) {
    host.innerHTML = errorState("Tailscale detail unavailable", error);
    return;
  }
  if (!tailscale) {
    host.innerHTML = `<div class="loading-row">Loading Tailscale state…</div>`;
    return;
  }
  if (!tailscale.available) {
    host.innerHTML = emptyState("Tailscale is not installed or not running");
    return;
  }
  const peers = tailscale.peers || [];
  host.innerHTML = `
    <div style="display:flex;gap:6px;flex-wrap:wrap;margin-bottom:10px">
      <span class="chip ${tailscale.online ? "ok" : "crit"}">${esc(tailscale.backend_state || "unknown")}</span>
      <span class="chip">${esc(tailscale.version || "—")}</span>
      <span class="chip mono">${esc(tailscale.ip || "—")}</span>
      <span class="chip">relay ${esc(tailscale.relay || "—")}</span>
    </div>
    <dl class="kv">
      <dt>DNS name</dt><dd>${esc((tailscale.dns_name || "—").replace(/\.$/, ""))}</dd>
      <dt>Tailnet</dt><dd>${esc(tailscale.tailnet || "—")}</dd>
      <dt>MagicDNS</dt><dd>${esc(tailscale.magic_dns || "—")}</dd>
      <dt>Peers</dt><dd>${tailscale.peers_online} of ${tailscale.peers_total} online</dd>
    </dl>
    <div class="drawer-section" style="margin:10px 0 0">
      <h4>Peers</h4>
      ${peers.length ? peers.slice(0, 6).map((peer) => `
        <div class="mini-row">
          <span class="dot ${peer.online ? "ok" : ""}"></span>
          <span class="name">${esc(peer.hostname || "—")}</span>
          <span class="val">${esc(peer.ip || "—")}${peer.active ? " · active" : ""}</span>
        </div>`).join("") : '<span class="muted">No peers in the tailnet.</span>'}
    </div>`;
}

/* --------------------------------------------------------------- charts */

function drawDisk(chart, series) {
  setChartOption(chart, baseOption({
    xAxis: {},
    yAxis: [valueAxis({ min: 0, axisLabel: { formatter: "{value} MB/s" } })],
    series: [
      lineSeries("Disk I/O", pairs(series, "disk_io_mbs"), COLORS.cyan, {
        areaStyle: { color: COLORS.cyan, opacity: 0.08 },
      }),
    ],
  }));
}

function drawNetwork(chart, series) {
  setChartOption(chart, baseOption({
    xAxis: {},
    yAxis: [valueAxis({ min: 0, axisLabel: { formatter: (value) => `${axisBytes(value)}/s` } })],
    series: [
      lineSeries("Download", pairs(series, "net_in_rate"), COLORS.primary, {
        areaStyle: { color: COLORS.primary, opacity: 0.08 },
      }),
      lineSeries("Upload", pairs(series, "net_out_rate"), COLORS.pink),
    ],
  }));
}

function drawEgress(chart, traffic) {
  if (!chart) return;
  if (!traffic || !traffic.available || !traffic.series) {
    chart.clear();
    return;
  }
  const series = traffic.series;
  const rows = series.ts.map((ts, index) => ({
    ts,
    out: series.out_rate?.[index] ?? null,
    inbound: series.in_rate?.[index] ?? null,
  }));
  setChartOption(chart, baseOption({
    xAxis: {},
    yAxis: [valueAxis({ min: 0, axisLabel: { formatter: (value) => `${axisBytes(value)}/s` } })],
    series: [
      lineSeries("Out", rows.map((row) => [row.ts, row.out]), COLORS.critical, {
        areaStyle: { color: COLORS.critical, opacity: 0.07 },
      }),
      lineSeries("In", rows.map((row) => [row.ts, row.inbound]), COLORS.primary),
    ],
  }));
}

function axisBytes(value) {
  const units = ["B", "K", "M", "G", "T"];
  let size = Math.abs(value);
  let index = 0;
  while (size >= 1024 && index < units.length - 1) {
    size /= 1024;
    index += 1;
  }
  return `${Math.round(size * 10) / 10}${units[index]}`;
}

export default { meta, mount };
