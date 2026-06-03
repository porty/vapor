# Client — High-Level Design & UX

**Status:** Draft v0.1
**Companion to:** [`SPEC.md`](./SPEC.md) (the server/protocol contract and packaging formats)

This document describes the **design and user experience** that every native client
(macOS, Windows, Linux) should deliver. It is deliberately **toolkit-agnostic**: it
defines the screens, flows, states, and behaviors, and then maps each concept to the
native idiom of each platform. `SPEC.md` remains the source of truth for the API,
catalog model, packaging, install/launch semantics, and config schema; this document
does not restate the wire contract, it describes how a user experiences it.

> **Equivalent experiences, native dress.** All three clients implement the same
> information architecture, flows, and states. They must *not* share UI code or look
> cross-platform; each adopts its platform's controls, spacing, iconography, window
> chrome, and keyboard/pointer conventions.

---

## 1. Design Principles

1. **Native-first.** Use the platform's standard widgets and layout containers, not a
   cross-platform skin. A user should feel the app belongs on their OS.
2. **Offline-first.** Listing, launching, and removing already-installed games never
   require a reachable server (`SPEC.md` §1, §11). The server is needed only to browse
   the catalog and download artifacts.
3. **Simple over rich.** Function over storefront polish. One operator, one library,
   no accounts/marketing. Prefer a small number of obvious actions per game.
4. **Truthful status.** Always reflect real state: in progress, finishing, running,
   installed, update-available, needs-compatibility-layer, error. Never show a stale
   action (e.g. "Install" on something already installed).
5. **Local state is authoritative for installed games.** What is installed, where, and
   which version lives in the per-machine install records (`SPEC.md` §6.1), not on the
   server.

---

## 2. Information Architecture

The app is a single primary window with a **two-pane list/detail** layout, plus modal
**Settings** and a one-time **First-run** prompt.

```
+----------------------------------------------------------+
| Toolbar:  [server picker*]            [refresh] [settings]|
+---------------------+------------------------------------+
| Library (list)      | Detail (selected game)             |
|                     |                                    |
| ◍ Game A   ▣ 42%    |  ┌─────┐  Title                    |
| ✓ Game B            |  │cover│  Version · os/arch         |
| ◌ Game C   ⚠         |  └─────┘  [ Install / Play / … ]   |
| ...                 |                                    |
|                     |  Summary / description             |
|                     |  Categories · Install path · Setup |
+---------------------+------------------------------------+
```

\* The server picker appears only when more than one server is configured.

- **Library list** — every game the client knows about: catalog entries (filtered by the
  user's platform/preferences) unioned with locally-installed records. Each row shows
  title, `os/arch`, version, an install indicator, an update badge when applicable, and a
  live status accessory (progress / queued / running / needs-compat warning).
- **Detail pane** — the selected game: cover art, identity, the contextual action bar,
  description, and metadata. Shows an "unavailable" placeholder if the selected game is
  no longer in the library (e.g. uninstalled while selected).
- Selecting a row updates the detail pane. With nothing selected, the detail pane shows
  an empty state ("Select a game" / "No games").

---

## 3. Screens & Components

### 3.1 Library row
States surfaced inline:
- **Install indicator** — installed vs not (filled vs hollow marker).
- **Update badge** — shown when the catalog version differs from the installed version
  (`SPEC.md` §8.1, plain string compare).
- **Status accessory** — one of: queued, downloading (compact progress), finishing
  (indeterminate), running, or a **compatibility warning** marker for a foreign-OS game
  with no usable compatibility layer.

### 3.2 Detail — action bar
The action bar is **state-driven** (see §5). In the idle state it presents the contextual
actions for the game:

- **Not installed, catalog entry present:** `Install` (primary).
- **Installed:** `Play` (primary), plus `Update` (when an update is available),
  `Run setup again` (when the game declares a setup step), and `Uninstall`
  (destructive).
- **In progress:** progress bar + percentage + **rate** + **elapsed** while downloading;
  an indeterminate "Finishing…" indicator during extract/fixups/setup.
- **Running:** a "Running" indicator and a way to stop the game.

### 3.3 Foreign-OS banner
When a game targets a different OS than the client and can run via a compatibility layer,
the detail shows it normally. When **no** compatibility layer is configured/detected, show
a non-blocking banner: *"This is a `<os>` game. Install/enable a compatibility layer in
Settings to run it."* (`SPEC.md` §7.1). A user setting can hide foreign-OS games entirely.

### 3.4 Settings (modal)
Grouped sections:
- **Servers** — list of configured servers (name + base URL), add/remove. Optional admin
  token per server (only needed to operate server admin endpoints).
- **Catalog** — "Show games for other operating systems", "Native games only".
- **Compatibility layer** — enable/disable, tool selection (e.g. Wine/Proton/Whiskey),
  optional explicit tool path (else auto-detect on PATH), optional prefix directory.
- **Install location** — shows the effective install root (OS default unless overridden).

Settings persist as JSON in the OS-standard config location (`SPEC.md` §11) and are saved
as the user edits.

### 3.5 First-run
On first launch with no servers configured, offer to add one (name + URL). The user may
**skip** and use the app fully offline to manage already-installed games. Do not block the
app behind this prompt.

---

## 4. Core Flows

### 4.1 Add a server / browse
Add server → client fetches the catalog → library populates. If the catalog fetch fails,
keep showing installed games and surface a soft, dismissible error (offline-first).

### 4.2 Install
One artifact installs at a time (single-flight queue; `SPEC.md` §6.2). The lifecycle:

1. **Queued** → **Downloading** — resumable, integrity-checked download to a partial file.
2. **Verify** — checksum the downloaded artifact; on mismatch, discard and error
   (verification happens *before* anything is written to the install directory).
3. **Finishing** — extract into the install directory (applying strip-top-level-dir /
   subdir), then per-OS post-install fixups, then the optional one-time setup step.
4. **Installed** — record written locally; the row/detail flip to the installed actions.

Failure at any step leaves the library consistent (no half-installed game shown as
installed) and surfaces an error.

### 4.3 Play / Stop
Launch the installed game using the platform launch mechanism (§7). Track the running
process so the UI can show "Running" and offer Stop; return to idle when it exits. For
foreign-OS games, wrap the launch through the configured compatibility layer.

### 4.4 Update
When the catalog version differs from the installed version, offer `Update`, which is a
full re-download + re-extract (no binary deltas in v1). Same lifecycle as install.

### 4.5 Uninstall
Remove the installed contents and the local record. The row flips to not-installed (or
disappears if it was a purely-local entry with no catalog counterpart). Save-data
preservation is declared in metadata but not yet acted on (`SPEC.md` §6.3).

### 4.6 Run setup again
For games that declare a setup step, expose a manual "Run setup again" action in addition
to the automatic run-once after install (`SPEC.md` §7.2).

---

## 5. Per-Game State Model

A single coarse status per game drives the row accessory and the detail action bar:

```
            requestInstall
   idle ───────────────────────▶ queued ──▶ downloading ──▶ finishing ──▶ idle
    ▲                                                                       │
    │                                              install/extract/setup ───┘
    │
    └────────────────── running ◀── play ── (installed) ──▶ uninstall ─▶ idle
```

- `idle` — show contextual actions (Install, or Play/Update/Uninstall/Setup).
- `queued` — waiting behind another in-progress install.
- `downloading` — show progress (see §6).
- `finishing` — indeterminate; covers verify/extract/fixups/setup.
- `running` — game process is alive; offer Stop.

**Design rule:** keep this status **coarse and low-frequency**. High-frequency figures
(progress bytes, rate) are *not* part of this status — see §6 and §9.

---

## 6. Download Progress UX

While downloading, show: **percentage**, a determinate **progress bar**, the current
**transfer rate** (e.g. "5.1 MB/s"), and **elapsed duration** (e.g. "23s"). The rate is a
smoothed value sampled on a fixed ~0.5–1s wall-clock cadence so it updates steadily and
**decays toward zero during a stall** rather than freezing. Downloads are **resumable**:
an interrupted download continues from the partial file on retry (`SPEC.md` §6.2).

Rate/size formatting follows platform conventions (binary vs decimal units); pick one and
be consistent.

---

## 7. Per-Platform Mapping

The same concepts, realized natively. This table is guidance, not prescription.

| Concept | macOS | Windows | Linux |
|---|---|---|---|
| UI toolkit | SwiftUI / AppKit | .NET WPF | C++/Qt (Qt Widgets, KDE-friendly) |
| List/detail layout | NavigationSplitView | NavigationView / split grid | QSplitter + list + detail panel |
| Iconography | SF Symbols | Segoe Fluent icons | theme icons (Breeze, etc.) |
| Settings surface | sheet / window | dialog | dialog |
| HTTP + resume | URLSession (range) | HttpClient (range) | QNetworkAccessManager (range) |
| Launch mechanism | `open -a` for app bundles, else exec the entrypoint | start the `.exe`/`.bat` | exec the entrypoint |
| Post-install fixups | clear quarantine xattr; set exec bit on entrypoints | (typically none) | set exec bit on entrypoints |
| Compatibility layer | Whiskey / Wine | (n/a for native Windows; foreign-OS rare) | Wine / Proton |
| Config location | `~/Library/Application Support/<App>/config.json` | `%APPDATA%\<App>\config.json` | `${XDG_CONFIG_HOME:-~/.config}/<App>/config.json` |
| Install root (default) | `~/Library/Application Support/<App>/` | `%LOCALAPPDATA%\<App>\` | `${XDG_DATA_HOME:-~/.local/share}/<App>/` |

Per-OS launch and fixup details are defined in `SPEC.md` §7; config/data locations in
`SPEC.md` §6.1 and §11. Arch/OS identifiers use Go `GOARCH`/`GOOS` naming
(`amd64`/`arm64`, `windows`/`macos`/`linux`) — never `x86_64`/`aarch64`.

---

## 8. Offline Behavior

- The library always lists installed games from local records, even with no server.
- Play, Stop, Uninstall, and Run-setup-again work fully offline.
- Catalog browse, Install, and Update require a reachable server; when unavailable, show a
  soft error and keep the installed games usable.
- The compatibility-layer availability check is local (does the tool resolve on PATH / at
  the configured path).

---

## 9. Cross-Platform Implementation Notes

These are UX-affecting behaviors learned building the reference client. They are
**framework-independent** — each client should achieve the equivalent, however its toolkit
expresses it.

1. **Resolve list/detail data live, not from a captured snapshot.** Bind rows and the
   detail pane to the current model keyed by game id, so install/uninstall/version changes
   are reflected immediately. A stale snapshot causes bugs like "still shows Install after
   the download finished" or an install indicator that doesn't clear on uninstall.
2. **Keep high-frequency progress out of the global app-state notification path.** Routing
   per-tick download figures through the same observable that backs the whole window forces
   the entire list/detail tree to re-render every tick — wasteful, and on some toolkits it
   triggers layout-feedback warnings/cycles. Scope progress updates to the small progress
   widget that displays them.
3. **Single-flight installs.** Process one download/install at a time; queue the rest and
   show `queued`. (`SPEC.md` §6.2.)
4. **Stream → hash inline → verify before extract.** Hash the artifact as it streams to
   disk (no second read pass), verify the checksum before touching the install directory,
   and only then extract. Resume uses an on-disk partial file plus an HTTP range request;
   seed the running hash from the already-present bytes on resume.
5. **Bound download memory with backpressure.** If the network can outpace the disk, pause
   the transfer when unwritten bytes exceed a high-water mark and resume after draining —
   don't buffer an entire large artifact in memory.
6. **Never block the UI thread on subprocess probes.** Things like detecting the
   compatibility tool (`which`) should run off the UI thread and be cached, refreshed only
   when settings change — not recomputed during rendering.
7. **Keep status coarse; derive presentation.** Model a small status enum (idle / queued /
   downloading / finishing / running) and derive button sets and indicators from it plus
   the local install record.

---

## 10. Out of Scope (v1)

Mirrors `SPEC.md` non-goals: accounts/licensing/payments/DRM, social features, cloud save
sync, binary-delta patching, storefront polish. Deferred client items: acting on
`saveData` during uninstall/update, per-game compatibility prefixes.
