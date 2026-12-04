# homelab-apps — working notes

Deployment manifests only. Read `README.md` first for the stack-by-stack detail; this file is the
short list of things that are easy to get wrong here.

## The one rule

**There is no application source in this repo.** Every image is `ghcr.io/malishn22/*`, built by CI
in its own upstream repo (`ghms-dev`, `discord-bot`, `bgl-discord-bot`, `spotify-archiver`,
`spotify-archiver-web`; `calimali-backend` is retired). Deploying is `docker compose pull && up -d` — never a build.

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
  Compose create its own, or Prometheus loses name resolution to the container. (GHMS-spawned game
  servers are the exception: they go on `minecraft_instances`, deliberately isolated.)

## Traps

- **`HOMELAB_ROOT` must be an absolute host path.** It is passed through to the GHMS backend as
  `HOST_SERVERS_ROOT` and used to build bind-mount paths for containers the backend spawns. Those
  are resolved by the Docker daemon on the host, so a relative path silently points at nothing.
- **`ghms` mounts `/var/run/docker.sock`.** That is full control of the Docker daemon, effectively
  host root. It is intentional (GHMS spawns server containers) but never add it to another service
  casually. (spotify's Ofelia also had it, until the sync became a Kubernetes CronJob.)
- **GHMS writes absolute host paths into `instances.json`.** Renaming any directory above
  `ghms/backend/data/servers/` silently breaks instances until that file is edited too. Worse, a
  container created *before* such a rename keeps the old path baked into its mount config, and
  Docker **auto-creates missing bind-mount sources** — so starting it yields an empty world with no
  error. After any path change, `docker rm` the instance containers so GHMS rebuilds them.
  Inconsistency to know about: the Minecraft instance stores a *container-side* path
  (`/data/servers/...`) in that same field while Hytale and Satisfactory store host paths.
- **Game servers are GHMS instances, not stacks.** Never write a compose file for one. A leftover
  `apps/satisfactory/docker-compose.yml` took ports 7777/8888 on 2026-07-22 and knocked the live
  server offline. Two systems allocate host ports here — Compose by hand, GHMS per instance — and
  neither knows about the other. Check `~/homelab/PORTS.md` first.
- **No Postgres on the host any more.** spotify-archiver's runs in Kubernetes (`postgres-0`, not
  exposed on the LAN); calimali's is retired. Reach it with `kubectl -n spotify-archiver exec postgres-0 -- psql ...`.
- **Exactly one instance of each Discord bot.** Same token on two sessions = every command
  answered twice. Both bots run on Kubernetes (`replicas: 1` plus `strategy: Recreate`); never
  `docker compose up` their old stacks alongside.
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