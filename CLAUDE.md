# homelab-apps — working notes

Deployment manifests only. Read `docs/notes.md` for the stack-by-stack detail; this file is the
short list of things that are easy to get wrong here.

## The one rule

**There is no application source in this repo.** Every image is `ghcr.io/malishn22/*`, built by CI
in its own upstream repo (`ghms-dev`, `discord-bot`, `bgl-discord-bot`, `spotify-archiver`,
`spotify-archiver-web`; `calimali-backend` is retired). Deploying is a digest bump in the manifest and `kubectl apply` — never a build.

The `ghms/` Dockerfiles look buildable but are not: they use `context: ../..` and
`COPY apps/minecraft/...`, paths that only resolve inside the upstream checkout. If a change is
needed to application behaviour, it belongs in the upstream repo, not here.

That `apps/minecraft/` is the **upstream** repo's own layout and is correct as written — it has
nothing to do with this repo's directory, which was renamed `minecraft/` → `ghms/` in July 2026.
Do not "fix" it to match.

## Conventions

- Commits: plain imperative, sentence case. No Conventional Commits prefixes.
  Match `git log` — e.g. "Nest Spotify scheduler and web under spotify-archiver/".
- A stack is complete when it has `docker-compose.yml`, `.env`, `.env.example`, and an entry in
  `README.md`. Every stack has its own `README.md`.
  calimali was retired and its directory removed on 2026-12-04 (data kept as a `pg_dumpall`, off-repo).
- All stacks join the external bridge network `homelab`. Declare it `external: true` — never let
  Compose create its own, or Prometheus loses name resolution to the container. (Since 2026-12-07
  GHMS and its game servers are on Kubernetes, so this only matters for the Compose rollback copies.)

## Traps

- **GHMS runs on Kubernetes since 2026-12-07** (`ghms/k8s/`, `docs/ghms.md`). Game servers are
  pods in `ghms-servers`, created by the backend through a Role (no Docker socket any more) and
  checked by the ValidatingAdmissionPolicy `ghms-game-pods`: world `hostPath` of type `Directory`
  under the servers dir, game port ranges only, nothing privileged, no API token. A new game or
  port range needs that policy extended, or every start is denied.
- **`HOST_SERVERS_ROOT` must be the absolute host path** of `ghms/backend/data/servers` (ConfigMap
  in `ghms/k8s/workloads.yaml`; `HOMELAB_ROOT` in `.env` for the Compose rollback). The game
  pods' hostPath volumes are built from it.
- **Never run two GHMS backends.** Both would write `instances.json`. The Compose copy stays
  stopped; scale the Deployment to 0 before ever starting it (`docs/ghms.md`, Rollback).
- **Secrets from `.env` need quotes stripped**: `kubectl --from-env-file` keeps them, Compose
  doesn't. A quoted CurseForge key gave 403 on 2026-12-07.
- **GHMS writes absolute host paths into `instances.json`.** Renaming any directory above
  `ghms/backend/data/servers/` silently breaks instances until that file is edited too. Worse, a
  container created *before* such a rename keeps the old path baked into its mount config, and
  Docker **auto-creates missing bind-mount sources** — so starting it yields an empty world with no
  error. (On Kubernetes the world volume is `type: Directory`, so a wrong path now fails loudly
  instead.)
  Inconsistency to know about: the Minecraft instance stores a *container-side* path
  (`/data/servers/...`) in that same field while Hytale and Satisfactory store host paths.
- **Game servers are GHMS instances, not stacks.** Never write a compose file for one. A leftover
  `apps/satisfactory/docker-compose.yml` took ports 7777/8888 on 2026-07-22 and knocked the live
  server offline. GHMS's hostPorts are checked by the scheduler against other pods only, not
  against host processes or Docker. Check `~/homelab/PORTS.md` first.
- **No Postgres on the host any more.** spotify-archiver's runs in Kubernetes (`postgres-0`, not
  exposed on the LAN); calimali's is retired. Reach it with `kubectl -n spotify-archiver exec postgres-0 -- psql ...`.
- **Exactly one instance of each Discord bot.** Same token on two sessions = every command
  answered twice. Both bots run on Kubernetes (`replicas: 1` plus `strategy: Recreate`); never
  `docker compose up` their old stacks alongside.
- **Apply stacks with `scripts/apply.sh <stack>`, never a bare `kubectl apply -k`.** CI deploys
  move the cluster ahead of git; a bare apply rolls the app back to git's older digest. The
  script refuses on any image mismatch and prints the live digest to copy into the manifest.
- **Kustomizations that embed files live at the stack root** (`bgl-discord-bot/kustomization.yaml`),
  because kustomize reads nothing above its own directory. Apply them with `--server-side`: big
  ConfigMaps overflow client-side apply's 256 KB annotation.
- **The Spotify token cache is one PVC (`token-cache`)** mounted by both the backend and the sync
  CronJob. A sync that fails with an auth error means re-login (see `spotify-archiver/README.md`).
- **The spotify `backend` Service name is load-bearing**: the frontend image's nginx proxies to
  `backend:8000`, and Prometheus scrapes its pinned ClusterIP `10.96.100.11`. Don't rename it.

## Never commit

Any `.env`, `ghms/backend/data/`, `satisfactory/satisfactory-server/`,
`spotify-archiver/*/exports/`, `spotify-archiver/*/data/`, `.spotify_token_cache/`,
`*-discord-bot/data/`, `bgl-discord-bot/config/config.json`. **This repo is public** — Discord
IDs, hostnames and anything identifying count as leaks, not only credentials.