# Apps repo: operating notes

The detail behind the README: how deploys work, the traps, and the history behind odd-looking
choices. Per-app runbooks live next to each app (`<app>/README.md`); GHMS's is [`ghms.md`](ghms.md).

## Images and builds

Each source repo builds and pushes its own image with a self-hosted runner on this host. Deploying
here is never a build: each app's manifests pin an image digest, and a deploy is a new digest plus
`scripts/apply.sh <app>`, which finds the kustomization (`<app>/k8s/`, or the app root for those
that embed files) and applies it server-side.

**Never a bare `kubectl apply -k`.** CI deploys (`kubectl set image` from the self-hosted runners)
put the cluster ahead of git until someone copies the digest back; a bare apply quietly rolls the
app back to git's older image (bgl-discord-bot, 2026-12-09). `scripts/apply.sh` compares every
container image first and refuses on a mismatch, printing the live digest to copy. `--rollback`
overrides it when git's older image really is wanted; extra args such as `--dry-run=server` pass
through.

The `Dockerfile`s under `ghms/` are the exception that proves the rule: they declare
`context: ../..` and `COPY apps/minecraft/...`, which only resolves inside the **upstream** repo's
checkout. They are unbuildable from this repository by design.

> The `apps/minecraft/` in that `COPY` is the **upstream** repo's own layout and is correct as
> written — it is unrelated to this repo's directory, which was renamed `minecraft/` → `ghms/` in
> July 2026. Do not "fix" it.

## Running a Compose stack (the stopped rollback copies)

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

## Stack notes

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

### ghms — on Kubernetes since 2026-12-07 (`https://ghms.internal`)

GHMS manages **all** game servers on this host — Minecraft, Hytale and Satisfactory. The directory
was called `minecraft/` until July 2026; the `minecraft-*` image names still carry the old scope.

The backend creates one pod per game server in namespace `ghms-servers` through the Kubernetes
API, with a Role scoped to that namespace and a ValidatingAdmissionPolicy limiting what those pods
may be (world directories, game ports, nothing privileged). That replaced the Docker socket mount,
which was effectively host root. Game ports stay on `192.168.1.15` through `hostPort`.

`docker-compose.yml` is the stopped rollback copy; `docker-compose.dev.yml` builds both images from
an upstream checkout (use it from `ghms-dev`). See `ghms.md` for deploys, Secrets, rollback
and the `instances.json` path trap.

### spotify-archiver — runs on Kubernetes (`192.168.1.242:3001` / `:8001`)

Moved to the cluster on 2026-12-04; see `spotify-archiver/README.md`. Postgres is a StatefulSet,
the web backend and frontend are Deployments, and **Ofelia is gone**: the nightly sync is a
CronJob (06:00 UTC daily). The token cache is one PVC that both the backend and the sync job
mount. The two compose projects stay, stopped, as a rollback.

### game servers — managed by GHMS, not by Compose

Satisfactory (`:7777` tcp/udp + `:8888`), Minecraft (`:25565`, `:25566`) and Hytale (`:5520`) run as
**GHMS instances** (pods since 2026-12-07). There is no compose file or manifest for them and there
should not be one — start and stop them from the GHMS UI.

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
