# gds — game distribution server

Headless Go server that scans a games directory and serves the catalog + artifacts over
the `/api/v1` HTTP API. See [`../SPEC.md`](../SPEC.md) and [`../openapi.yaml`](../openapi.yaml).

## Run

```sh
go run ./cmd/gds --games-root ../games --listen :8080
# admin endpoints require a token:
GDS_ADMIN_TOKEN=secret go run ./cmd/gds --games-root ../games
```

## Configuration

Precedence: explicit flag > env var > default.

| Flag | Env | Default | Purpose |
|---|---|---|---|
| `--games-root` | `GDS_GAMES_ROOT` | `./games` | Directory scanned for `<id>/game.json` entries. |
| `--listen` | `GDS_LISTEN` | `:8080` | Listen address. |
| `--admin-token` | `GDS_ADMIN_TOKEN` | (unset) | Bearer token for `/admin/*`; unset disables admin. |
| `--tls-cert` / `--tls-key` | `GDS_TLS_CERT` / `GDS_TLS_KEY` | (unset) | Optional inline TLS. |

## Games directory layout

```
games/
  <id>/
    game.json          # manifest (validated against ../game.schema.json)
    <artifact>.zip     # artifact.file, relative to this folder
    media/cover.png    # coverImage / screenshots, relative to this folder
```

## Endpoints

| Method | Path | Notes |
|---|---|---|
| GET | `/api/v1/health` | Liveness. |
| GET | `/api/v1/catalog` | Optional `?os=&arch=&q=&category=` filters. |
| GET | `/api/v1/catalog/{id}` | Single entry. |
| GET | `/api/v1/artifacts/{id}` | Ranged download; `ETag` = artifact sha256. |
| GET | `/api/v1/media/{id}/{path}` | Cover/screenshot assets. |
| POST | `/api/v1/admin/reload` | Bearer-gated; `?deep=true` verifies artifact sha256. |

## gdctl — publishing CLI

Operator-side tool to author/validate `game.json` entries (SPEC §12). Works directly on
the games directory; only `reload` needs a running server.

```sh
go build -o gdctl ./cmd/gdctl

gdctl new --game-key supertux --title SuperTux --version 0.6.3 --os linux --arch amd64
gdctl add supertux-0.6.3.zip --id supertux-0.6.3-linux-amd64   # fills artifact (sha256/size/format)
# edit launch.executable in game.json
gdctl media cover.png --id supertux-0.6.3-linux-amd64 --cover  # jpeg/png, <= 1920x1200
gdctl validate                                                 # all entries
GDS_ADMIN_TOKEN=secret gdctl reload --server http://localhost:8080 --deep
```

Common flag `--games-root` (env `GDS_GAMES_ROOT`, default `./games`). `validate` confirms
required fields, artifact existence + sha256, and that launch/setup entrypoints exist
inside the artifact (zip / tar.gz / tar.zst).

## Layout

```
cmd/gds          server entrypoint (flags/env -> scan -> serve)
cmd/gdctl        publishing CLI
internal/config  flag + env loading
internal/catalog manifest types, filesystem scan, in-memory store, shared read/write/hash
internal/api     chi router + handlers
```

## Not yet implemented (skeleton scope)

- Server-side deep-scan inspection of entrypoints *inside* artifacts (server verifies
  sha256; `gdctl validate` does the entrypoint check).
- Filesystem-watch auto-reload (reload is manual via `/admin/reload`).
