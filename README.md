# Homelab Apps

Deployment manifests for the applications running on my homelab host.

> ⚠️ **This repository contains no application source code.**
> Every image here is pulled from `ghcr.io/malishn22/*` and built in its own upstream repository.
> This repo holds only the Compose files, env templates, and runtime data layout that decide how
> those images run on the host.

Infrastructure — reverse proxy, monitoring, media, bookmarks — lives in the companion repo.

[![Infra Repo](https://img.shields.io/badge/Repo-homelab--infra-blue?style=for-the-badge)](https://github.com/malishn22/homelab-infra)

---

## 🧭 Where the source lives

| Stack | Image | Source repository |
|---|---|---|
| ghms | `ghcr.io/malishn22/minecraft-backend`, `minecraft-frontend` | `malishn22/ghms-dev` |
| discord-bot | `ghcr.io/malishn22/discord-bot` | `malishn22/discord-bot` |
| bgl-discord-bot | `ghcr.io/malishn22/bgl-discord-bot` | `malishn22/bgl-discord-bot` |
| spotify-archiver (scheduler) | `ghcr.io/malishn22/spotify-archiver` | `malishn22/spotify-archiver` |
| spotify-archiver (web) | `ghcr.io/malishn22/spotify-archiver-backend`, `-frontend` | `malishn22/spotify-archiver-web` |

Game servers (Satisfactory, Minecraft, Hytale) are **not stacks** — GHMS spawns them from
third-party or vendored images through the Docker socket. See the GHMS section below.

Each source repo builds and pushes its own image with a self-hosted runner on this host. Deploying
here is `docker compose pull && docker compose up -d` — never a build.

The `Dockerfile`s under `ghms/` are the exception that proves the rule: they declare
`context: ../..` and `COPY apps/minecraft/...`, which only resolves inside the **upstream** repo's
checkout. They are unbuildable from this repository by design.

> The `apps/minecraft/` in that `COPY` is the **upstream** repo's own layout and is correct as
> written — it is unrelated to this repo's directory, which was renamed `minecraft/` → `ghms/` in
> July 2026. Do not "fix" it.

---

## 🗂️ Repository structure

```text
apps/
├─ bgl-discord-bot/                     # Discord server bot — runs on Kubernetes
│  ├─ kustomization.yaml + k8s/         # deployment, PVC; images ConfigMap from config/images/
│  ├─ docker-compose.yml                # stopped rollback
│  ├─ .env.example
│  ├─ README.md
│  └─ config/                           # config.example.json + images; real config.json gitignored
│
├─ discord-bot/                         # Discord music bot — runs on Kubernetes (k8s/)
│  ├─ k8s/                              # namespace, configmap, deployment, kustomization
│  ├─ .env.example
│  └─ README.md
│
├─ ghms/                                # GHMS — game server manager (FastAPI + Vite)
│  ├─ docker-compose.yml                # deploy: pulls GHCR images
│  ├─ docker-compose.dev.yml            # dev: builds from the upstream checkout
│  ├─ .env.example
│  ├─ README.md
│  ├─ backend/{Dockerfile, data/}       # data/ is runtime state — gitignored
│  └─ frontend/{Dockerfile, docker-entrypoint.sh}
│
└─ spotify-archiver/                  # runs on Kubernetes (k8s/) — compose projects below are a stopped rollback
   ├─ k8s/
   ├─ README.md
   ├─ spotify-archiver-scheduler/       # Python exporter + PostgreSQL + ofelia cron
   │  ├─ docker-compose.yml
   │  └─ .env.example
   └─ spotify-archiver-web/             # Web UI over the archived data
      ├─ docker-compose.yml
      └─ .env.example
```

---

## 🚀 Running a stack

Every stack joins the **external** Docker bridge network `homelab`, which is created once by hand
and shared with the infra stacks. That shared bridge is what lets Prometheus reach each container
by name — it scrapes `ghms-backend:8000` with no IP anywhere. (There is no reverse proxy at the
moment; services are reached on their host ports.)

```bash
docker network create homelab      # once per host, if it doesn't exist
cd <stack>
cp .env.example .env               # then fill in the values
docker compose pull
docker compose up -d
```

### `HOMELAB_ROOT`

`ghms/` bind-mounts its runtime data using `${HOMELAB_ROOT}`, which must be an **absolute host
path** to the homelab root (`~/homelab`). Set it in `ghms/.env`.

It cannot be a relative path: the value is also passed to the backend as `HOST_SERVERS_ROOT` so
that, when the backend asks Docker to create a game server container, it can specify a bind mount.
Those paths are resolved by the Docker **daemon** on the host, not inside the backend container —
so a path relative to the container's working directory would point at nothing.

---

## 📦 Stack notes

### calimali — retired

ASP.NET Core API against PostgreSQL 16 (`malishn22/calimali-backend`). Retired 2026-12-04 as
unused, and its directory removed from this repo; the data was kept as a restore-tested
`pg_dumpall` outside the repo. Its compose file remains in git history if it is ever needed again.

### discord-bot, bgl-discord-bot — no ports

Outbound-only Discord bots: nothing listens, so neither publishes a port. Both carry
`dns: [8.8.8.8, 8.8.4.4]` because the ISP DNS-blocks `discord.com`. **Run exactly one instance of
each** — Discord delivers every event to every session using the same token, so a second copy
answers every command twice. **Both bots run on Kubernetes since 2026-12-04**: see
`discord-bot/README.md` and `bgl-discord-bot/README.md`. Its SQLite database now lives on a PVC; `bgl-discord-bot/data/` is the
pre-migration copy, and `config/config.json` (channel IDs) became a hand-made Secret. Both stay
gitignored, because this repo is public.

### ghms — API `:8000`, web `:3010`

GHMS manages **all** game servers on this host — Minecraft, Hytale and Satisfactory. The directory
was called `minecraft/` until July 2026, when it stopped being accurate; the `minecraft-*` image
names still carry the old scope.

Two networks on purpose:

- `homelab` — how Prometheus and the frontend reach the backend.
- `minecraft_instances` — the network the backend *creates game server containers on*, keeping
  per-instance servers isolated from the rest of the homelab.

The backend mounts `/var/run/docker.sock` because it is a container orchestrator: it starts, stops,
and configures game server containers on demand. Mounting the socket grants full control of the
Docker daemon, which is effectively host root — it is deliberate here, and it is the reason this
stack is not exposed outside the LAN.

`docker-compose.dev.yml` builds both images from an upstream checkout instead of pulling; use it
from the `ghms-dev` repo, not from here.

See `ghms/README.md` for instance management and the `instances.json` path trap.

### spotify-archiver — runs on Kubernetes (`192.168.1.242:3001` / `:8001`)

Moved to the cluster on 2026-12-04; see `spotify-archiver/README.md`. Postgres is a StatefulSet,
the web backend and frontend are Deployments, and **Ofelia is gone**: the nightly sync is a
CronJob (06:00 UTC daily). The token cache is one PVC that both the backend and the sync job
mount. The two compose projects stay, stopped, as a rollback.

### game servers — managed by GHMS, not by Compose

Satisfactory (`:7777` tcp/udp + `:8888`), Minecraft (`:25565`) and Hytale (`:5520`) run as **GHMS
instances**. There is no compose file for them and there should not be one — start and stop them
from the GHMS UI.

Satisfactory previously ran from its own `apps/satisfactory/` stack and was migrated into GHMS on
2026-07-04. The old compose file was left behind, and on 2026-07-22 running it took ports
7777/8888 and knocked the live server offline. It has been deleted;
`apps/satisfactory/satisfactory-server/` is kept only as a frozen pre-migration copy of the world
until backups are in place.

---

## ⚠️ Host constraints worth knowing

- **Never commit a `.env`.** Every stack ships a `.env.example`; the real file is gitignored and
  holds live credentials.
- Images are `:latest` and pulled continuously by CI, so old layers accumulate. A weekly prune
  (`infra/scripts/docker-cleanup.sh`) keeps `/var` from filling.
