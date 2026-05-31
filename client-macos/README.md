# macOS client

Native SwiftUI client for the game-distribution server. Browses the catalog, installs
games (download → verify sha256 → extract), and launches them — with first-class offline
support for already-installed games. See [`../SPEC.md`](../SPEC.md).

Requires Xcode 16+ / Swift 6 toolchain, macOS 14+.

## Targets

```
Sources/GDKit            engine: models, config, API client, install store,
                         downloader (resumable), extractor, launcher  (UI-agnostic)
Sources/GameDistribution SwiftUI app (depends on GDKit)
Sources/gdsmoke          headless harness that runs the full install+launch loop
```

The engine lives entirely in `GDKit` so it can be exercised without the UI.

## Build & run

```sh
swift build
swift run GameDistribution          # launches the app

# headless end-to-end check against a running server:
swift run gdsmoke http://localhost:8080 <entryId> [installRoot]
```

## What it does

- **Browse**: pulls `/api/v1/catalog` from the selected server; filters foreign-OS games
  per Settings (shown with a "needs Wine/Whiskey" warning when no compat layer is found).
- **Install** (one-at-a-time): resumable ranged download, SHA-256 verification, extraction
  (`zip` via `ditto`, `tar.gz`/`tar.zst` via `tar`), `stripTopLevelDir` handling, recursive
  Gatekeeper-quarantine clearing, `+x` on the entrypoint, then a one-time `setup` run.
- **Play**: launches the recorded executable (or `.app` via `open`); foreign-OS games are
  wrapped through the configured compatibility layer (`wine`/`whiskey`, optional WINEPREFIX).
- **Offline**: install records under `<installRoot>/.meta/*.json` are self-sufficient — the
  library lists, launches, and uninstalls installed games with no server reachable.

## Storage layout (per machine)

```
~/Library/Application Support/GameDistribution/
  config.json            client settings (servers, prefs, compat)
  apps/<subdir>/         extracted game contents
  .meta/<id>.json        install records (version, paths, launch/setup, sha256)
  downloads/<id>.part    in-progress (resumable) downloads
```

## Notes / skeleton scope

- Swift 5 language mode (see `Package.swift`) to keep the SwiftUI layer free of
  strict-concurrency churn; the engine is plain value types + async/await.
- The resumable downloader streams via `URLSession.bytes` (fine for typical artifacts;
  swap for a delegate-based `URLSessionDownloadTask` if very large files need it).
- `saveData` is recorded but not yet acted on during uninstall/update (matches SPEC).
