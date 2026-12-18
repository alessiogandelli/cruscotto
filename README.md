# cruscotto-b

A control center for this Mac mini: live system metrics, service discovery, and a
local AI Copilot that answers questions about the machine using the installed oMLX
model. Everything runs locally, nothing is sent to a cloud service, and no metric
is ever faked — a value the system cannot report is shown as `—`.

It lives in its own folder and shares nothing with the sibling project
`minicruscotto`.

## What it is

A single Python process (standard library only) that samples the machine every
five seconds, keeps 24 hours of history on disk, and serves a dark dashboard built
with plain ES modules and the vendored ECharts file.

- **No ctypes.** Numbers come from `macmon`, `top`, `vm_stat`, `sysctl`, `netstat`,
  `iostat`, `ps`, `footprint`, `df`, `ifconfig`, `lsof`, `launchctl`, `brew`,
  `tailscale`, `pmset` and the oMLX HTTP API. A failing tool leaves a value empty
  and is listed in the collector errors; it can never crash the server.
- **No database.** History is a `deque` backed by hourly NDJSON files in
  `~/Library/Application Support/Cruscotto/history` (~7 MB per day). The archive
  is reloaded at startup, so a restart or an app update no longer erases it.
  Set `CRUSCOTTO_DATA_DIR` to use another directory.
- **No new dependencies.** Python 3.15 from uv, no virtual environment, no pip
  packages. The only third-party file is `web/vendor/echarts.min.js` (Apache 2.0).

## Security

The server has **no authentication**. It exposes system metrics, the process
list, service discovery, the AI chat proxies (Copilot and Playground) and the
image-studio controls (generate, cancel, delete). It uses the oMLX key stored on
the machine and, only if you configure one, an OpenAI key from the server
environment; keys never reach the app. The Playground and Images endpoints
change state (they spend GPU time and write or delete files). Never expose it to
the internet or to an untrusted LAN: publish it on the tailnet only
(`tailscale serve`), or keep it on loopback.

## Configuration

Personal addresses live in `.env`, which is git-ignored. Start from the
committed template:

```bash
cp .env.example .env
$EDITOR .env                 # server URL, release URL, optional GitHub repo
```

The shell scripts read it, and `server.py` loads it at startup for the optional
settings below (a variable already present in the real environment wins). The
Swift app does not need it (its server address is set from the app settings or
by the install script). Relevant optional variables: `CRUSCOTTO_IMAGE_URL`
(image-studio address, default `http://127.0.0.1:8899`), `OPENAI_API_KEY` /
`CRUSCOTTO_OPENAI_API_KEY` and `OPENAI_BASE_URL` / `OPENAI_MODEL` for the
optional Playground fallback. With no key the Playground stays entirely local.

## Run

```bash
~/.local/bin/python3 server.py --host 127.0.0.1 --port 8766
```

To reach it from another device on the tailnet, pass the Tailscale address:

```bash
~/.local/bin/python3 server.py --host <tailscale-ip> --port 8766
```

The server is plain HTTP. It does not run any `tailscale` command to bind.

`python3 collector.py` prints one full reading and is the quickest way to check
that the command-line tools still work after a macOS update.
`python3 services.py` prints the service inventory, `python3 ai.py` the oMLX
status and model list, `python3 traffic.py` the current destinations and
`python3 netinfo.py` sample address ownership lookups.

## The menu bar app

A native macOS client lives in `mac/`. It is not a web view: the interface is
SwiftUI + Swift Charts, and it reads the same JSON endpoints from `server.py`.
The server is unchanged, so the browser dashboard and the app can be used at the
same time.

The app ships the shell, all nine views, the native Copilot, the Playground and
Images:

- **Dock and menu bar**: it is a regular macOS app with a permanent Dock icon
  (generated locally with Qwen-Image 2.1 Turbo; `mac/Resources/AppIcon.icns`),
  so it stays reachable from the Dock, ⌘-Tab and Spotlight even when the menu
  bar is crowded or has a notch. A normal launch (or clicking the Dock icon)
  opens the dashboard window; the login item starts it with `--background` so
  at login it only adds the Dock icon and the menu bar item until asked. The
  menu bar item is `RAM 62% · 48°` next to a Mac mini symbol, updated every
  5 s: right-click for the menu, left-click for the popover with RAM,
  temperature, CPU, power, disk, network, health reasons and the top three
  processes. The menu has **Open Dashboard** (native), **Browser dashboard
  (complete)** (the same data in the browser), **Check for Updates…** and the
  server controls.
- **Window**: all nine views are native, grouped in the sidebar. Monitor:
  Overview, AI & Workloads, Resources, Processes, Storage & Network, Services.
  AI Tools: Playground, Images. Analysis: History & Diagnostics. Processes has
  search, category filter, sortable columns and a server-side detail sheet;
  Services has status filters and search; Storage & Network has volumes,
  interfaces, Tailscale peers and the live destination table; History shows
  peaks with the processes at each peak. The window opens at 1440x900 (minimum
  1080x700).
- **Copilot** (machine diagnostics): the chat panel lives inside the window
  (sparkles button or the menu). It streams the local oMLX model through the
  server's SSE proxy with machine context attached, with Chat, Explain and
  Diagnose modes, an optional Think toggle, Markdown and code blocks, and Stop.
  The conversation stays in memory and is never sent anywhere.
- **Playground** (plain chat): a separate AI Tools view with a toolbar for
  provider, model, live loading status, refresh and a Model Manager sheet; a
  centered conversation with Markdown, tables, lists and syntax-highlighted
  code; a bottom composer with Enter to send, Shift+Enter for a newline,
  auto-growing input, Send/Stop, elapsed time and token/tok/s metadata when the
  provider reports usage. Fenced `html`/`svg` blocks (or untagged full HTML
  documents) render inline as artifacts: a card with Preview/Code toggle,
  reload, copy and an expanded viewer (Save `.html`/`.svg`, Open in browser,
  Esc to close). Previews run JavaScript in a `WKWebView` with a non-persistent
  data store and external `http`/`https` requests blocked, so artifacts must be
  self-contained. The composer's "HTML artifact" button adds a one-shot system
  instruction requesting a single self-contained HTML file; two empty-state
  suggestions create artifacts directly. A collapsible settings popover holds system prompt,
  temperature, max tokens and the oMLX-only Think toggle. Conversations are
  saved on this Mac (`~/Library/Application Support/Cruscotto/playground.json`)
  with new/rename/delete/history, and survive switching sections. It never
  attaches machine metrics, events or diagnostics and has no Explain/Diagnose
  modes: that separation is deliberate. Providers are oMLX, any local
  OpenAI-compatible server discovered by `inference.py`, and an optional OpenAI
  entry that appears only when `OPENAI_API_KEY` (or `CRUSCOTTO_OPENAI_API_KEY`)
  is set in the server environment.
- **Model Manager** (from Playground → Models): lists every provider and model
  with runtime, quantization, size on disk, context length and loaded/loading
  state. For a selected model it shows a memory-impact panel (physical RAM,
  current usage, available memory, model size on disk, estimated requirement,
  expected headroom and a segmented bar with low/moderate/high/insufficient
  guidance). oMLX models can be loaded and unloaded with one action through the
  server proxy (`/api/ai/models/load|unload`); loading is never blocked in the
  UI, and backend refusals (409 busy, 507 does not fit) are shown verbatim.
  Other runtimes have no load/unload API and are shown as managed by their own
  process rather than pretending otherwise.
- **Images**: generates and manages images through the local image-studio API
  (`CRUSCOTTO_IMAGE_URL`, default `http://127.0.0.1:8899`). Model cards for
  Z-Image-Turbo and Qwen-Image 2.1 Turbo, prompt, negative prompt, size presets,
  steps and seed; progress with step/percent/elapsed and live preview; Cancel;
  the result with its metadata; and the gallery of generated images with delete.
  Click any image (result or gallery) to open it in a borderless full-screen
  viewer with fit/100% zoom, previous/next navigation and Esc to close. Every
  result and gallery item can be downloaded as a PNG through a save panel.
  image-studio stays untouched and owns the queue and the files; if it is not
  running the view says so and reconnects. The server proxies its JSON and PNG
  endpoints, so the app still talks to a single host.

The app is only a client. The server address is a setting (⌘,): loopback on the
Mac mini, the Tailscale address on another Mac.

### Build and run

```bash
cd mac
./scripts/dev.sh                                  # local server on 127.0.0.1:8766
./scripts/dev.sh http://100.x.y.z:8766            # explicit server
```

`dev.sh` builds `dist/Cruscotto.app` (ad-hoc signed), replaces the running
instance and opens the dashboard window. The whole build is `swift build`; there
is no Xcode project and no third-party package. The Command Line Tools are
enough. If Xcode is installed and the toolchain lacks the SwiftUI macro plugin,
the app still builds: it uses `ObservableObject`/`@StateObject` and explicit
parameter passing instead of `@State`/`@Environment`.

### Install on this Mac

```bash
cd mac
./scripts/install-mini.sh          # refuses if port 8766 is taken
./scripts/install-mini.sh --force  # stops the old manual server first
```

It copies the app to `~/Applications/Cruscotto.app`, writes
`com.cruscotto.server` (always on, `PATH` with Homebrew so `macmon`, `brew` and
`tailscale` are found under launchd) and `com.cruscotto.menubar` (login item),
logs to `~/Library/Logs/Cruscotto/`, and points the app at
`http://127.0.0.1:8766`. `./scripts/uninstall.sh` removes both.

### Tailnet

Keep the server on loopback and let Tailscale publish it once. Use a port
Tailscale allows (443, 8443 or 10000); the mini uses 8443 so 443 stays free:

```bash
/Applications/Tailscale.app/Contents/MacOS/Tailscale \
  --socket=/var/run/tailscaled.socket serve --bg --https=8443 8766
# https://<machine>.<tailnet>.ts.net:8443
```

On macOS use the Tailscale app binary with that socket: the Homebrew `tailscale`
CLI may point at a different, stopped daemon.

### Install on another Mac (the MacBook)

The mini publishes the client and the app builds under `/download/`. From the
MacBook:

```bash
curl -fsSL https://<machine>.<tailnet>.ts.net:8443/download/client.sh -o /tmp/client.sh
zsh /tmp/client.sh install https://<machine>.<tailnet>.ts.net:8443
```

It downloads the latest build, verifies its SHA-256, installs
`~/Applications/Cruscotto.app`, removes the quarantine flag (the app is ad-hoc
signed), stores the server address and adds a login item. The menu bar shows the
**mini's** metrics, not the MacBook's: the app is only a client.

### Updates

Server-side Python code runs on the mini: update the files there and
`launchctl kickstart -k gui/$(id -u)/com.cruscotto.server`. Nothing to do on the
MacBook.

The native app is versioned and published by the mini:

```bash
cd mac
printf '0.4.1\n' > VERSION
./scripts/release.sh --notes "What changed"
```

From then on the app updates itself: **Check for Updates…** in the menu bar (or
in Settings) reads `<server>/download/latest.json`, shows the notes, downloads
with a progress bar, checks the SHA-256 and the code signature, then swaps the
bundle and relaunches. It also checks silently once a day.

`client.sh update` remains the terminal equivalent and is useful for the first
install or when the app is not running:

```bash
zsh /tmp/client.sh update      # reads the server from the app settings
```

`latest.json`, the versioned zips and `client.sh` live in `mac/dist/release/`
(git-ignored) and are served read-only by `server.py`. `--github` also mirrors
the zip to a GitHub release without changing the update channel.

## The dashboard

Seven views, reachable from the sidebar (hash routing, no page reloads):

| View | What it answers |
|---|---|
| **Overview** | Is the machine healthy right now? Six KPI cards (CPU, memory, temperature, power, disk, network) with sparklines and honest trends, a health strip derived from measured thresholds, and the main charts. |
| **AI & Workloads** | What are the local models doing? oMLX plus every local OpenAI-compatible server (MLX Metal, vLLM Metal) discovered on the machine, loaded models, token counters, prompt-cache efficiency, and a memory map of what occupies RAM. For vLLM it also reads `/metrics`: tok/s, queue depth, KV cache, TTFT and inter-token latency. |
| **Resources** | CPU cores, memory composition, GPU, thermals and power in detail. |
| **Processes** | Every process, searchable and sortable, with CPU, real memory, ownership and a detail drawer. |
| **Storage & Network** | Volumes, disk throughput, interfaces, Tailscale state/peers, and a live map of where TCP traffic goes: endpoint, process, bytes each way, and destinations seen for the first time. |
| **Services** | launchd agents, Homebrew services and tracked processes, with filters. |
| **History & Diagnostics** | Peaks in the selected window, events, and the processes that ran at each peak. |

A time range selector (5 m, 30 m, 1 h, 6 h, 24 h) drives every chart. The x-axis
always spans the selected window, even when the archive is shorter, and the top
bar shows a "since" note until the requested span has accumulated. Values that
need a previous sample (`…/s` rates, trends) stay empty until a second sample
exists, rather than showing zero.

The AI view reads oMLX through its admin API and discovers other local inference
servers by scanning listening processes for `mlx_lm.server`, `vllm` and similar
OpenAI-compatible servers, then probing `/health` and `/v1/models`. Servers on
another port or host can be declared with `CRUSCOTTO_INFERENCE_URLS` (comma
separated, `vllm@http://…` when the URL cannot tell the engine), or with
`VLLM_BASE_URL` / `MLX_BASE_URL`. Counters that a server does not expose are left
empty, not faked.

vLLM and vLLM Metal expose Prometheus counters at `/metrics`, and
`vllm_metrics.py` scrapes them on the collector tick (every 5 s). Everything there
is aggregate: vLLM labels series by model only, with no client and no request id.
The dashboard therefore shows generation and prompt tok/s (differences between two
scrapes, `None` after a server restart instead of a negative rate), running and
waiting requests, KV cache usage, TTFT/inter-token/queue percentiles from the
histogram deltas, and the prefix-cache hit rate — not who generated a given token.
For the "who", it reads `lsof` and lists the local processes holding an
established connection to the port: that says who is talking to the engine right
now, which is a different question, and the panel says so.

### Where traffic goes

`traffic.py` runs `nettop -n -m tcp -L 1` every eight seconds and diffs the
cumulative counters. nettop needs no root and no capture: it reads the kernel's
per-socket byte counters, so the dashboard can say *which process* opened *which
remote endpoint* and how many bytes went each way, but never what the bytes
contain.

`netinfo.py` resolves the owner behind each internet address over DNS: Team
Cymru's origin service for the ASN and registry country, a second query for the
organization name, and a PTR lookup for the hostname. No account, no key, no
third-party package; only the address being looked up leaves the machine, and
answers are cached in memory. Set `CRUSCOTTO_NO_DNS=1` to turn it off.

- **Destination table** — every TCP destination with scope (`local`, `tailnet`,
  `LAN`, `internet`), owning process, number of sockets, bytes out/in and when it
  was first seen. Loopback IPC is hidden by default; the *All* toggle shows it.
- **Owner** — for internet destinations, the ASN, organization and registry
  country, resolved from Team Cymru's DNS service plus a PTR lookup
  (`netinfo.py`). This is what turns `104.18.10.66` into *Cloudflare, US,
  AS13335* or `17.57.146.22` into *Apple, US, AS714* without an API key. A PTR
  hostname is shown when the operator publishes one (`lb.fra.tailscale.com`,
  `server-…r.cloudfront.net`). Answers are cached for 12 hours.
- **new country** — a warning chip on destinations in a country not seen since
  the server started, so an unexpected jurisdiction stands out instead of
  blending in. It is a fact from the registry, not a threat score.
- **Egress by process** — external bytes only, ranked by current rate, merged by
  process name so three `sshd` sessions read as one program.
- **New destinations** — anything first observed since the server started, so a
  previously unseen host is visible instead of blending in. Internet endpoints on
  uncommon ports get a warning chip.
- **External traffic chart** — out/in rates for the hour, loopback excluded.

Known limits, stated in the panel instead of hidden: TCP only (no UDP or ICMP),
only sockets visible to the current user, byte counters are cumulative per
socket, ownership lookups need DNS and are only as accurate as the registry, and
the first-seen memory resets when the server restarts.

### Design

Dark, desktop-first, monospace for technical values. Tokens live at the top of
`web/css/app.css`:

| Token | Value |
|---|---|
| background | `#111318` |
| surface | `#191D26` |
| elevated | `#202633` |
| border | `#2A3040` |
| primary | `#64A6FF` |
| success | `#39C99A` |
| warning | `#F5B84B` |
| critical | `#F06B78` |

No gradients beyond chart fills, modest 6–10 px radii, animation limited to
streaming text in the Copilot. `prefers-reduced-motion` is respected, and the
layout collapses to a compact sidebar and single-column grids on smaller screens.

## The Copilot

The panel on the right talks to the oMLX server already running on
`http://127.0.0.1:8000`, using the chat-completions API with streaming.

- **Server-built context.** The browser sends only the conversation, a mode, an
  optional focus and a time range. `ai.build_context()` then assembles a compact
  JSON snapshot (current sample, range summary, peaks, recent events, top
  processes, services, oMLX status) from the collector. There is no tool calling
  and no client-side access to the API key.
- **The key never leaves the machine.** It is read from `~/.omlx/settings.json`
  (`auth.api_key`) or the `OMLX_API_KEY` environment variable, inside the Python
  process only.
- **The right model on demand.** oMLX may evict the model when idle, and its
  configured default is a *helper* model that cannot be loaded on its own. The
  proxy therefore picks, in order: the requested regular model, a resident one,
  the last one that worked, then the largest installed regular model.
- **Three modes.**
  - *Chat* — answers questions using the context.
  - *Diagnose* — a fixed structure: Verdict, Evidence, Likely causes,
    Recommendations, Confidence, Data gaps.
  - *Explain* — explains the selected KPI, process, service or peak; used by the
    small Copilot buttons on cards, drawers and peaks.
- **Think is opt-in.** Qwen4 is a hybrid-reasoning model; on this machine every
  token is generated at roughly 7 tok/s, so a reasoning pass can cost minutes and
  eat the whole budget. The composer keeps thinking off by default, and the
  *Think* toggle hands the choice to the user. If the model spends the entire
  budget reasoning, the answer says so instead of showing an empty box.
- **Honest by instruction.** The system prompt forbids inventing numbers, requires
  citing `captured_at`, and says the dashboard is read-only. Missing values must be
  described as missing.
- **Streaming UI.** Tokens appear as they arrive, reasoning tokens (when the model
  emits `reasoning_content`) are collapsible, and the final usage line shows tokens
  and generation speed reported by oMLX.

## API

Every endpoint is read-only except the chat proxies and the image actions.
JSON in, JSON out.

| Endpoint | Purpose |
|---|---|
| `GET /api/now` | Latest snapshot: metrics, top processes, cores, volumes, collector errors. |
| `GET /api/history?seconds=` | Downsampled series for charts (10 s – 24 h, max 600 points) plus `oldest_ts`, the start of the archive. |
| `GET /api/info` | Machine description (model, CPU, cores, memory, macOS, kernel). |
| `GET /api/processes?q=&category=&sort=&order=&limit=&offset=` | Server-side filtered process list. |
| `GET /api/process/<pid>` | One process: command line, path, children, listening ports. |
| `GET /api/services` | launchd / brew / process services with status and resources. |
| `GET /api/network` | Interfaces, Tailscale state and peers, TCP socket counts, rates. |
| `GET /api/traffic?seconds=` | Per-destination and per-process TCP bytes from nettop, with owner (ASN, org, country, PTR) for internet endpoints. |
| `GET /api/storage` | Volumes, disk usage, swap. |
| `GET /api/diagnostics?seconds=` | Peaks, events and the process samples at each peak. |
| `GET /api/ai/status` | oMLX health plus `providers[]` for every local OpenAI-compatible server found; vLLM providers carry `engine` (scraped `/metrics`) and `clients` (lsof connections). |
| `GET /api/ai/models` | oMLX registry and `/v1/models` from the other providers, tagged with `provider`. |
| `GET /api/ai/usage?range=today\|yesterday\|7d\|30d\|90d\|month` | oMLX usage counters. |
| `GET /api/ai/providers` | Chat providers for the Playground: oMLX, discovered local servers, optional OpenAI. |
| `GET /api/ai/playground/models` | Providers with model metadata (quantization, disk size, RAM estimate, loaded state) and the machine memory snapshot used by the Model Manager. |
| `POST /api/ai/models/load` | Load one oMLX model into memory (`{provider:"omlx", model}`); 409/507 from oMLX are relayed. |
| `POST /api/ai/models/unload` | Unload one loaded oMLX model. |
| `POST /api/ai/chat` | Copilot streaming SSE proxy (machine context, Chat/Explain/Diagnose). |
| `POST /api/ai/playground/chat` | Playground streaming SSE proxy: plain chat, no machine context, provider + model. |
| `GET /api/images/status` | image-studio job snapshot through the proxy (`available`, `engine_url`, job fields). |
| `GET /api/images/models` | Image models and descriptions from image-studio. |
| `GET /api/images/gallery` | Generated images with `proxy_url` on this server. |
| `GET /api/images/file/<name>` | PNG bytes proxied from image-studio (whitelisted names only). |
| `GET /api/images/preview/<job>/<name>` | Live preview bytes proxied from image-studio. |
| `POST /api/images/generate` | Start a generation in image-studio; 409 if one is already running. |
| `POST /api/images/cancel` | Cancel the running generation. |
| `POST /api/images/delete` | Delete one generated image and its metadata. |

`/api/now`, `/api/history` and `/api/info` keep the shapes the old page used, so an
existing client keeps working; the other endpoints are additive.

## Layout

```
collector.py        sampling loop, history deque, events, diagnostics
history_store.py    hourly NDJSON archive, 24 h retention, reload at startup
services.py         launchctl / brew / process / tailscale discovery, 8 s cache
traffic.py          nettop per-socket counters, destinations, first-seen memory
netinfo.py          ASN / organization / country / PTR lookups over DNS, cached
ai.py               oMLX client, context builder, mode prompts, SSE passthrough
inference.py        discover mlx_lm / vLLM Metal servers, probe /v1/models
providers.py        unified chat-provider registry for Playground (local + optional OpenAI)
chat.py             Playground plain-chat proxy (no machine context)
images.py           client/proxy for the local image-studio API
vllm_metrics.py     scrape vLLM /metrics, rates and percentiles, lsof clients
server.py           stdlib HTTP server, JSON routes, chat and image proxies
mac/                native SwiftUI menu bar app
  Package.swift
  Sources/Cruscotto/ app shell, store, models, charts, views
  scripts/          build.sh, dev.sh, install-mini.sh, uninstall.sh, client.sh, release.sh
web/
  index.html        shell (sidebar, top bar, view container, Copilot)
  css/app.css       design tokens and layout
  js/app.js         router, sidebar, top bar
  js/store.js       shared state and polling loops
  js/api.js         fetch + SSE helpers
  js/format.js      units, durations, trends
  js/health.js      threshold-based verdict
  js/charts.js      ECharts theme and helpers
  js/components.js  cards, badges, icons
  js/markdown.js    safe Markdown renderer for answers
  js/copilot.js     Copilot panel
  js/drawer.js      process/service detail drawer
  js/views/         overview, ai, resources, processes, infra, services, history
  vendor/           echarts.min.js
  archive/          original single-file dashboard, kept for reference
```

## Not shown

- **Per-process disk I/O** needs root; the process drawer says so instead of
  guessing.
- **`/` is read-only** on modern macOS, so storage figures use
  `/System/Volumes/Data`; both volumes are listed with a note.
- **Socket counts** come from `lsof` as the current user, which cannot see every
  process on the machine. The count is labelled as visible sockets.
- **Traffic is TCP only.** nettop exposes socket counters, not packet contents;
  UDP, ICMP and encrypted payloads are out of reach without root packet capture,
  and the dashboard says so rather than implying it can see them.
- **Ownership is registry data, not a reputation verdict.** The ASN, organization
  and country come from public routing registries via DNS; a hosting provider in
  an unexpected country is worth a look, but the dashboard does not label
  addresses as malicious. Reverse names are shown only when published.
- **Memory groups** use `footprint` for the 40 largest processes and RSS for the
  rest, so the unattributed remainder is shown explicitly rather than spread over
  the groups.
