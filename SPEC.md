# Game Distribution Platform — Specification

**Status:** Draft v0.4
**Date:** 2026-05-31

A self-hosted family of applications to browse, download/install, and play games
across macOS, Linux, and Windows. Conceptually similar to Steam / GoG Galaxy, but
deliberately **simple**: functionality over marketing/looks, and **OS-native UI**
on each platform.

---

## 1. Goals & Non-Goals

### Goals
- A single self-hosted **server** that publishes a catalog of games and serves their files.
- **Native clients** for macOS, Linux (Qt/KDE), and Windows that can:
  - Browse the catalog.
  - Download + install a game to a local directory.
  - Launch ("play") an installed game — natively, or for foreign-OS games (typically
    **Windows/amd64**) via a **compatibility layer** (Wine, Whiskey, etc.).
  - Track what is installed and update/uninstall it.
- Support a **first-class packaging format** you control, plus ingestion of **raw archives**
  (zip/tar) with a hand-written manifest.
- Integrity-checked, resumable downloads.
- **First-class offline support:** the server is never required to list, play, or remove
  already-installed games.

### Non-Goals (v1)
- Multi-user accounts, ownership/licensing, payments, DRM.
- Social features (friends, achievements, reviews).
- Cloud save sync.
- Auto-patching with binary deltas (full-artifact updates only in v1).
- Marketplace polish / storefront marketing.

---

## 2. Deployment Model

- **Single user, self-hosted.** Typically the server runs on the user's LAN or a
  personal box. One operator owns the catalog.
- **Auth:** all **read-only** operations (catalog, artifacts, media) are **public** with
  no auth. **Admin** operations (e.g. `/admin/reload`) sit behind a **shared secret /
  bearer token**.
- **Transport:** HTTP. TLS optional (self-signed acceptable on LAN); recommend
  supporting `https://` so a reverse proxy can terminate TLS.
- **Supported OS / arch matrix:**
  | OS | Arch |
  |---|---|
  | Windows | `amd64` only |
  | macOS | `amd64`, `arm64` (Apple Silicon) |
  | Linux | `amd64`, `arm64` |
  | Server | `amd64`, `arm64` |

  Arch identifiers use **Go's `GOARCH` naming** (`amd64`, `arm64`), not `x86_64`/`aarch64`.

---

## 3. High-Level Architecture

```
            +-------------------+
            |   Go Server       |
            |  - Catalog API    |
            |  - File serving   |   filesystem
            |  - Manifest build |◄─────────────  /games/<id>/...
            +---------┬---------+
                      │ HTTP (REST + JSON, range requests)
       ┌──────────────┼──────────────┐
       ▼              ▼               ▼
 macOS client    Linux client    Windows client
 (Swift/SwiftUI) (C++/Qt/KDE)    (C#/.NET WPF)
       │              │               │
       ▼              ▼               ▼
   local install dir + local install DB (per client)
```

- Clients are **stateless toward the server** for browsing; all per-machine install
  state (what's installed, where, which version) lives **locally** on each client.
- The server is the single source of truth for the **catalog** and **artifacts**.

---

## 4. Catalog Model

A **catalog entry** is one downloadable build. Per the chosen design, entries are
**OS-specific**: a game that runs on three OSes is three entries (clients filter the
listing to their own platform, optionally grouped by a shared `gameKey`).

### 4.1 Catalog entry fields
```jsonc
{
  "id": "supertux-0.6.3-linux-amd64",    // unique, stable
  "gameKey": "supertux",                  // optional: groups OS variants of same game
  "title": "SuperTux",
  "version": "0.6.3",
  "os": "linux",                          // "linux" | "macos" | "windows"
  "arch": "amd64",                        // "amd64" | "arm64" | "any" (Go GOARCH naming)
  "summary": "Classic 2D platformer.",
  "description": "…longer markdown/plain text…",
  "categories": ["platformer", "open-source"],
  "coverImage": "media/supertux/cover.png",   // server-relative (fetch via /media/{path})
  "screenshots": ["media/supertux/1.png"],
  "publishedAt": "2026-05-01T00:00:00Z",       // download size lives in artifact.sizeBytes
  "artifact": { /* see 5 */ },
  "install": { /* see 6 */ },
  "launch": { /* see 7 */ }
}
```

### 4.2 Catalog assembly (server side)
- The server scans a `games/` root. Each entry lives in its own folder containing a
  `game.json` (the per-entry manifest) plus its artifact + media.
- The server builds the aggregate catalog from these manifests at startup and on a
  manual `reload`. **No database** — the per-game JSON metadata is the source of truth.
- The default scan is **shallow** (read each `game.json`, trust its declared fields).
  A **deep scan** is an *optional* operator-triggered mode that additionally:
  re-computes/verifies artifact `sha256`, confirms declared launch entrypoints exist
  inside the artifact, and validates schema. Deep scan is slower and run on demand.

```
games/
  supertux-0.6.3-linux-amd64/
    game.json
    supertux-0.6.3.tar.zst
    media/cover.png
```

---

## 5. Artifact & Packaging Formats

Two supported kinds, both described by the entry's `artifact` block:

```jsonc
"artifact": {
  "kind": "package",          // "package" | "archive"
  "file": "supertux-0.6.3.tar.zst",
  "format": "tar.zst",        // "zip" | "tar.gz" | "tar.zst"
  "sizeBytes": 84217712,
  "sha256": "…hex…"           // integrity check, required
}
```

### 5.1 First-class **package** (`kind: "package"`)
- An archive whose layout you control, with a top-level `game.json` (same schema as
  the catalog entry's install/launch sections) so the package is self-describing.
- Recommended container: **tar + zstd** (good ratio/speed; cross-platform libs exist).
  zip also fully supported for convenience.

### 5.2 **Raw archive** (`kind: "archive"`)
- An arbitrary zip/tar you didn't produce. The operator hand-writes the entry's
  `install`/`launch` blocks in `game.json` so the client knows what to do with it.

> Out of scope for v1: wrapping third-party OS installers (`.exe` / `.dmg` / `.msi` /
> `.deb`). All artifacts are extract-and-run.

---

## 6. Install Model

```jsonc
"install": {
  "strategy": "extract",          // v1 only supports "extract"
  "stripTopLevelDir": true,       // collapse a single wrapping folder in the archive
  "subdir": "SuperTux",           // optional install subfolder name; default = id
  "saveData": [                   // optional; case-insensitive glob patterns,
    "saves/*",                    //   relative to the install dir
    "*.SC2"
  ]
}
```

- `saveData` is **metadata only in v1** — clients record it but do not yet act on it.
  It is intended for a future "preserve saves on uninstall/update" feature. Patterns are
  case-insensitive globs evaluated relative to the install dir.

### 6.1 Client install directory layout (per machine)
```
<install-root>/
  apps/<id>/            ← extracted game contents
  .meta/<id>.json       ← local record: version, paths, checksum, installedAt, setupCompletedAt
  downloads/<id>.part   ← in-progress download (resumable)
```
- `<install-root>` default per OS, user-overridable:
  - macOS: `~/Library/Application Support/<AppName>/`
  - Linux: `${XDG_DATA_HOME:-~/.local/share}/<AppName>/`
  - Windows: `%LOCALAPPDATA%\<AppName>\`

### 6.2 Install flow
1. `GET` artifact with `Range` support → write to `downloads/<id>.part`.
2. On completion verify `sha256`. Mismatch → discard + error.
3. Extract into `apps/<id>/` (applying `stripTopLevelDir` / `subdir`).
4. Apply per-OS post-extract fixups (clear macOS quarantine xattr; set +x on entrypoints).
5. Write `.meta/<id>.json`. Delete `.part`.
6. If `setup` is declared, run it once (§7.2) and record `setupCompletedAt` on success.

### 6.3 Uninstall
- Remove `apps/<id>/` and `.meta/<id>.json`. (Save-data preservation per `install.saveData`
  is deferred — see §6 note.)

---

## 7. Launch Model

```jsonc
"launch": {
  "executable": "bin/supertux2",   // relative to install dir
  "args": ["--fullscreen"],
  "workingDir": ".",               // relative to install dir; default = install dir
  "env": { "FOO": "bar" },         // optional extra env vars
  "macAppBundle": "SuperTux.app"   // macOS: if set, `open` this bundle instead
}
```

- **macOS:** if `macAppBundle` set, launch via `open -a <bundle>`; else exec
  `executable` directly. On install, **clear the Gatekeeper quarantine xattr**
  (recursively `xattr -d com.apple.quarantine` on the install dir) so extracted binaries
  run without per-launch prompts.
- **Linux:** archives often don't preserve the executable bit, so on install the client
  **sets +x on the declared launch entrypoint(s)** rather than relying on archive perms.
  Then exec with args/env/cwd.
- **Windows:** spawn `executable` (`.exe`/`.bat`) with args/env/cwd.

Clients track the running process so the UI can show "Running" and offer Stop.

### 7.1 Compatibility layer (foreign-OS games)

Many games ship only as **Windows/amd64**. A non-Windows client may run such a game
through a **compatibility layer** (Wine, Whiskey on macOS, etc.).

- **When it applies:** the catalog entry's `os` differs from the client's OS *and* the
  client has a compatibility layer configured (see §11). Otherwise the game is shown as
  not directly runnable.
- **Server-side:** **nothing special is required** — a Windows entry is just `os:windows`.
  Compatibility is purely a **client concern**.
- **Launch wrapping:** instead of exec-ing `executable` directly, the client invokes the
  configured tool, e.g. `wine <install>/<executable> <args>` (or the Whiskey equivalent),
  with `workingDir`/`env` applied. A **single global prefix directory** (e.g. one Wine
  prefix shared by all foreign-OS games) is managed by the client under its data dir.
  (Per-game prefixes may come later.)
- **Filtering:** platform filtering is therefore **optional**. By default a client surfaces
  foreign-OS games; if no compatibility layer is configured/detected, such a game is shown
  with a **warning visual and a "needs Wine/Whiskey" prompt** rather than being hidden. A
  user setting can restrict the catalog to native-only.

### 7.2 One-off setup program (optional)

Some games need a one-time post-install step (e.g. registering DLLs, installing a
redistributable, writing registry entries). An entry may declare an optional `setup`
block:

```jsonc
"setup": {
  "executable": "redist/vc_redist.x64.exe",  // relative to install dir
  "args": ["/quiet", "/norestart"],
  "workingDir": ".",                          // relative to install dir; default = install dir
  "env": {},
  "macAppBundle": null                        // same semantics as launch.macAppBundle
}
```

- **Run-once semantics:** the client runs `setup` **exactly once**, automatically after a
  successful install/extract (and after exec-bit / quarantine handling). Completion is
  recorded in the local install record as `setupCompletedAt`.
- **Re-run:** the UI **exposes a "Run setup again" action** so the user can re-trigger it
  on demand; this does not change the run-once-by-default behavior.
- **Compatibility layer:** if the game is foreign-OS, `setup` is wrapped through the same
  configured compatibility layer as `launch` (§7.1), using the shared prefix.
- **Failure:** a failed setup leaves `setupCompletedAt` unset; the game is still listed as
  installed, and setup is retried on next launch attempt (or via the manual action). The
  client surfaces the failure.

---

## 8. Server API (REST + JSON)

Base path `/api/v1`. All list/detail responses JSON; artifacts/media are raw bytes.

| Method | Path | Purpose |
|---|---|---|
| `GET` | `/health` | Liveness probe. |
| `GET` | `/catalog` | Full catalog. Query: `?os=linux&arch=x86_64&q=tux&category=platformer`. |
| `GET` | `/catalog/{id}` | Single entry detail. |
| `GET` | `/artifacts/{id}` | Download artifact bytes. **Must support `Range`** + `ETag`/`Content-Length`. |
| `GET` | `/media/{path}` | Cover/screenshot images. |
| `POST` | `/admin/reload` | Re-scan `games/`. `?deep=true` for deep scan. **Bearer-token gated.** |

- **Read-only endpoints are public**; only `/admin/*` requires
  `Authorization: Bearer <token>`.
- **Filtering** (`?os=&arch=&q=&category=`) is **optional**: clients may request the full
  catalog and decide locally what to show (e.g. to surface Windows games runnable via a
  compatibility layer). The server supports the filters as a convenience.
- **Redirects:** clients **must follow HTTP redirects** on artifact/media fetches (so a
  future CDN/object-store offload is transparent). The server does **not** issue redirects
  in v1 — it serves bytes directly — but the client capability is required now.
- **Versioning**: `/api/v1` prefix.

### 8.1 Update detection
- Client compares local `.meta/<id>.json` `version` **string** vs catalog `version` for the
  same `id` (or same `gameKey`+os+arch). Different/newer → offer update = full re-download +
  re-extract. Plain string comparison is sufficient; no semver parsing or `buildId`.
  (Delta patching deferred.)

### 8.2 Server configuration
Configured via **command-line flags and environment variables** (no config file in v1).
Precedence: **explicit flag > environment variable > built-in default.**

| Flag | Env | Default | Purpose |
|---|---|---|---|
| `--games-root` | `GDS_GAMES_ROOT` | `./games` | Root directory scanned for entries. |
| `--listen` | `GDS_LISTEN` | `:8080` | Listen address. |
| `--admin-token` | `GDS_ADMIN_TOKEN` | (unset) | Bearer token for `/admin/*`. If unset, admin endpoints are disabled. |
| `--tls-cert` / `--tls-key` | `GDS_TLS_CERT` / `GDS_TLS_KEY` | (unset) | Optional inline TLS. |

---

## 9. Technology Stack

| Component | Language / Framework | Notes |
|---|---|---|
| Server | **Go** | Single static binary; **`net/http` + [chi](https://github.com/go-chi/chi)** router. `http.ServeContent` gives Range/ETag for free. |
| macOS client | **Swift + SwiftUI** | Native. URLSession download tasks (resumable). |
| Linux client | **C++ + Qt** (Qt Widgets, KDE-friendly) | Native KDE look. `QNetworkAccessManager` / Qt Concurrent. |
| Windows client | **C# + .NET (WPF)** | Native. `HttpClient` + range requests. |

- No shared client code across languages; the **API contract (this spec + an OpenAPI
  doc)** is the shared interface. Recommend authoring an `openapi.yaml` so each client
  generates/validates DTOs independently.
- Server is fully decoupled from all clients.

---

## 10. Shared Conventions

- **IDs**: lowercase, hyphenated, embed os/arch (`<gamekey>-<version>-<os>-<arch>`,
  e.g. `supertux-0.6.3-linux-amd64`).
- **Arch values**: Go `GOARCH` naming — `amd64`, `arm64` (or `any`). Never `x86_64`/`aarch64`.
- **OS values**: `windows`, `macos`, `linux`.
- **Checksums**: SHA-256, lowercase hex, mandatory on every artifact.
- **Timestamps**: RFC 3339 / ISO 8601 UTC.
- **Sizes**: bytes, integer.
- **Text**: descriptions plain text or restricted markdown (clients may render minimally).

---

## 11. Client Configuration

Each client persists its own settings as **JSON** in the OS config location, editable via
a **settings UI**.

- **Config locations:**
  - macOS: `~/Library/Application Support/<AppName>/config.json`
  - Linux: `${XDG_CONFIG_HOME:-~/.config}/<AppName>/config.json`
  - Windows: `%APPDATA%\<AppName>\config.json`
- **First run:** if no servers are defined, prompt the user to (optionally) add a server
  to connect to. A user may decline and still use the app fully **offline** to manage
  already-installed games.

```jsonc
{
  "servers": [
    { "name": "home", "baseUrl": "https://nas.lan:8443", "adminToken": null }
  ],
  "installRoot": null,            // null = OS default (see §6.1)
  "catalog": {
    "showForeignOsGames": true,   // surface games runnable via compatibility layer
    "nativeOnly": false
  },
  "compatibility": {
    "enabled": true,
    "tool": "whiskey",            // "wine" | "whiskey" | custom
    "toolPath": null,             // null = autodetect on PATH
    "prefixDir": null             // null = <data-dir>/prefix (one global prefix)
  }
}
```

- `adminToken` is only needed if the user also operates the server's admin endpoints from
  this client; normal browsing/downloading needs no token.
- **Offline contract:** listing, launching, and removing installed games depend only on
  local install state (`.meta/`), never on a reachable server.

---

## 12. Publishing CLI (`gdctl`)

A small operator-side CLI (Go, shipped with the server) to author catalog entries so the
operator isn't hand-writing JSON and checksums.

| Command | Purpose |
|---|---|
| `gdctl new --game-key K --title T --version V --os OS --arch ARCH [--id ID]` | Scaffold a new game folder under `games/`: writes a `game.json` skeleton (artifact left blank, `launch.executable` = `REPLACE_ME`). |
| `gdctl add <archive> --id ID [--move] [--kind ...]` | Copy/move an archive into the game folder, detect `format` from extension, compute `sha256` + `sizeBytes`, and fill the `artifact` block. |
| `gdctl media <image> --id ID [--cover\|--screenshot]` | Validate + copy a cover/screenshot into `media/` and update the manifest. |
| `gdctl checksum <id>` | (Re)compute and write the artifact checksum/size for an existing entry. |
| `gdctl validate [<id>]` | Local checks: required fields/enums, artifact exists + sha256 matches, launch/setup entrypoints exist inside the artifact, ids unique (when validating all). |
| `gdctl reload [--deep]` | Call the server's `POST /admin/reload` (uses `--admin-token` / `GDS_ADMIN_TOKEN`). |

- ID convention auto-derived as `<gameKey>-<version>-<os>-<arch>` unless overridden.
- Common flag `--games-root` (env `GDS_GAMES_ROOT`, default `./games`). Positional args may
  appear before or after flags.
- `gdctl` operates directly on the `games/` directory; it does not require the server to
  be running except for `reload`.
- **Media ingestion** (`gdctl media`): accepts **JPEG or PNG only**, and **rejects images
  larger than 1920×1200**. Other formats/oversized images are an error (no silent
  re-encoding/resize).
- **Entrypoint inspection** in `validate` supports `zip`, `tar.gz`, and `tar.zst`
  (best-effort; honors `install.stripTopLevelDir`, treats `macAppBundle` as a prefix).

---

## 13. Open Questions / Decisions To Make

All v0.1/v0.2 questions are now resolved:

- **Auth**: public reads, token-gated `/admin/*` (§2, §8).
- **Catalog store**: filesystem scan, shallow default + optional deep scan (§4.2).
- **Arch matrix**: Windows amd64; macOS/Linux/server amd64+arm64 (§2).
- **Save data**: `install.saveData` globs, install-dir-relative, metadata only for now (§6).
- **Gatekeeper / exec bit**: clear quarantine xattr; set +x on entrypoints (§7).
- **Concurrent downloads**: one-at-a-time (§6.2/§8).
- **Media/redirects**: same-server media; clients follow redirects, server emits none (§8).
- **Compatibility prefix**: one global prefix for now (§7.1).
- **Compat UX**: foreign-OS games shown with a "needs Wine/Whiskey" warning when no layer (§7.1).
- **Update detection**: `version` string compare, no `buildId` (§8.1).
- **`gdctl` media**: JPEG/PNG only, reject > 1920×1200 (§12).
- **Server config**: flags + env, no config file (§8.2).

Remaining deferred items (post-v1, not blocking): per-game compat prefixes, acting on
`saveData` during uninstall/update, binary delta patching, SQLite catalog index, CDN
offload, exact `gdctl` flag surface.

---

## 14. Suggested Build Order

1. **Define `game.json` schema + `openapi.yaml`** (the contract everything depends on).
2. **Go server**: catalog scan + `/catalog`, `/catalog/{id}`, ranged `/artifacts/{id}`.
3. **One reference client** (pick the OS you use most) to validate the full
   browse → download → verify → extract → launch loop end-to-end.
4. Harden: resume, update detection, uninstall.
5. **Remaining two clients** against the now-proven contract.
6. Optional `gdctl` publishing CLI + auth gate.
