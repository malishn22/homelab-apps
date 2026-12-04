# spotify-archiver

Archives the Spotify library (playlists, tracks, artists, albums) into PostgreSQL every night
and exports it to `spotify_export.xlsx`. There's a web UI and API over the archive. Images are
built by CI in `malishn22/spotify-archiver` (sync) and `malishn22/spotify-archiver-web` (backend,
frontend), and they're **private** on GHCR.

**Runs on Kubernetes since 2026-12-04** (`k8s/`), namespace `spotify-archiver`:

| URL | What |
|---|---|
| `http://192.168.1.242:3001` | Web UI. Its nginx proxies `/api` and `/callback` to the backend |
| `http://192.168.1.242:8001` | API directly (`/openapi.json`, `/health`). `:8889` is the same backend |
| `10.96.100.11:8000/metrics` | Pinned ClusterIP, scraped by the Docker Prometheus |

The two Compose projects (`spotify-archiver-scheduler/`, `spotify-archiver-web/`) are kept
**stopped** as a rollback. Their `postgres` volume holds the pre-migration database. **Don't start
them alongside the cluster:** that would be two databases and two token refreshers.

## Pieces (`k8s/`)

| File | Replaces | Notes |
|---|---|---|
| `postgres.yaml` | Compose `postgres` | StatefulSet `postgres-0` and its PVC `data-postgres-0` (5 Gi). Headless Service named `postgres`, so both `DATABASE_URL`s (`@postgres:5432`) work unchanged. Runs as uid 70 from the start |
| `backend.yaml` | Compose `backend` | Service **named `backend`**, because the frontend image's nginx has `proxy_pass http://backend:8000` baked in. An initContainer waits for Postgres (Compose's `depends_on: service_healthy`) |
| `frontend.yaml` | Compose `frontend` | Stock nginx starts as root, so the namespace is Pod Security `baseline`. Everything else meets `restricted` |
| `cronjob.yaml` | `spotify-export` + **Ofelia** | A fresh pod at 06:00 UTC: `migrate`, then `run`, then exit. `concurrencyPolicy: Forbid` = Ofelia's `no-overlap`. No Docker socket any more |
| `storage.yaml` | the two bind mounts | PVC `token-cache` (mounted by backend **and** sync job) and PVC `exports` |
| `configmap.yaml` | non-secret `.env` lines | |

Both LoadBalancer Services share `192.168.1.242` (`metallb.io/allow-shared-ip`). That forces
`externalTrafficPolicy: Cluster`: MetalLB shares an IP under `Local` only between Services that
select the same pods.

## Secrets (created by hand, never committed)

```bash
cd ~/homelab/apps/spotify-archiver
kubectl -n spotify-archiver create secret generic spotify-postgres \
  --from-env-file=<(grep -E '^POSTGRES_PASSWORD=' spotify-archiver-scheduler/.env)
kubectl -n spotify-archiver create secret generic spotify-sync-env \
  --from-env-file=<(grep -E '^(SPOTIFY_CLIENT_ID|SPOTIFY_CLIENT_SECRET|DATABASE_URL)=' spotify-archiver-scheduler/.env)
kubectl -n spotify-archiver create secret generic spotify-backend-env \
  --from-env-file=<(grep -E '^(SPOTIFY_CLIENT_ID|SPOTIFY_CLIENT_SECRET|DATABASE_URL)=' spotify-archiver-web/.env)
# ghcr-pull: copy of the read:packages pull Secret from the discord-bot namespace
```

## Day to day

```bash
kubectl -n spotify-archiver get pods,cronjob,jobs
kubectl -n spotify-archiver create job --from=cronjob/spotify-sync sync-manual   # sync now
kubectl -n spotify-archiver logs job/sync-manual
kubectl -n spotify-archiver exec postgres-0 -- psql -U spotify_app -d spotify_export \
  -c 'select * from sync_runs order by id desc limit 3'
```

A failed sync fires **`KubeJobFailed`** to Discord. Delete the failed Job once handled.

**Re-login to Spotify** (token revoked or expired): run the headless flow in the backend pod.
Open the printed URL, then paste back the `http://127.0.0.1:8889/callback?...` URL the browser
lands on (it doesn't need to load):

```bash
kubectl -n spotify-archiver exec -it deploy/backend -- python -m src.main login
```

**Get the export:**
`kubectl -n spotify-archiver cp <backend-or-job-pod>:/app/exports/spotify_export.xlsx ./spotify_export.xlsx`,
from a pod that mounts the `exports` PVC: a running sync Job, or a throwaway pod like the
migration seed.

**Deploy a new build:** replace the image digest in the manifest, then `kubectl apply -k k8s/`.
CI only builds and pushes, and nothing deploys automatically.

**Backup:**
`kubectl -n spotify-archiver exec postgres-0 -- pg_dump -U spotify_app -d spotify_export | gzip > spotify-$(date +%F).sql.gz`.

## How it was migrated

1. Postgres StatefulSet, plus a seed pod running the sync image. That pre-pulled the image and
   held both PVCs.
2. Restored a live `pg_dump` (row counts compared across all 11 tables), copied the token and
   exports, then started backend, frontend and CronJob. `/api/stats` was identical to Compose's.
3. Cutover: stopped the Compose writers, scaled the backend to 0, dropped and recreated the
   database, restored a final dump, compared counts again, then stopped Compose Postgres.
4. Proof: a manual Job from the CronJob, sync run #38, succeeded in 2 min.
