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
| `cronjob-feeds.yaml` | the IFTTT applets | **Saturday 10:00 Istanbul**: `migrate`, then `feeds run`, which copies new tracks from each source playlist on the web UI's Feeds page into its target. Same image as `cronjob.yaml`: bump both digests together |
| `deployer.yaml` | the Compose `deploy.yml` workflows | ServiceAccount `spotify-deployer` for CD: may only set the image of `backend`, `frontend`, `spotify-sync`, `spotify-feeds` and watch the rollout. See **Deploys** |
| `feeds-login-pod.yaml` | | **Not in the kustomization.** One-time librespot login for the feeds job; see below |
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

**Playlist feeds.** Reading Discover Weekly, Release Radar and other Spotify-owned playlists goes
through librespot, because the Web API returns 404 for them. librespot keeps its own stored login,
`librespot_credentials.json`, on the `token-cache` PVC, and the nightly backup covers that PVC.
To log it in once, or again if Spotify revokes it:

```bash
kubectl apply -f k8s/feeds-login-pod.yaml
kubectl -n spotify-archiver wait --for=condition=Ready pod/feeds-login
kubectl -n spotify-archiver attach -it feeds-login   # open the URL, paste back the 127.0.0.1:5588 URL
kubectl -n spotify-archiver delete pod feeds-login
```

Run it now, check it, and look at a pair's result:

```bash
kubectl -n spotify-archiver create job --from=cronjob/spotify-feeds feeds-manual
kubectl -n spotify-archiver logs -f job/feeds-manual
kubectl -n spotify-archiver exec postgres-0 -- psql -U spotify_app -d spotify_export   -c 'select * from feed_runs order by id desc limit 3'   -c 'select id, label, enabled, last_run_at, last_added_count, last_error from feed_pairs'
```

A run where any pair fails exits 1, which fires **`KubeJobFailed`**. A run that never happened
fires **`KubeWeeklyCronJobMissed`** after 8 days. If every pair fails with a librespot error after a
Spotify change, update `librespot` in the archiver repo; a login problem needs the login pod again.

**Get the export:**
`kubectl -n spotify-archiver cp <backend-or-job-pod>:/app/exports/spotify_export.xlsx ./spotify_export.xlsx`,
from a pod that mounts the `exports` PVC: a running sync Job, or a throwaway pod like the
migration seed.

### Deploys

Each app repo runs three workflows back to back: **CI** (tests), then **Build & Push**, then
**Deploy**, which runs on that repo's self-hosted runner and does `kubectl set image` with the new
digests:
- the archiver sets `cronjob/spotify-sync` and `cronjob/spotify-feeds`; the next Job uses it
- the web sets `deployment/backend` and `deployment/frontend` and waits for the rollout

The job summary lists the digests: **copy them into the manifests here**, or the next
`kubectl apply -k` rolls back to the old build. Same pattern as GHMS (`docs/ghms.md`). The login
pod (`feeds-login-pod.yaml`) is not touched by CD; bump its digest with `cronjob-feeds.yaml`.

The jobs log in as the ServiceAccount `spotify-deployer` (`k8s/deployer.yaml`). The runners run as
the same user as the admin kubeconfig, which is why they get their own. One kubeconfig serves both
runners, `~/.kube/spotify-deployer.conf` (mode 600), built from a token Secret:

```bash
kubectl -n spotify-archiver apply -f - <<'EOF'
apiVersion: v1
kind: Secret
metadata:
  name: spotify-deployer-token
  annotations: {kubernetes.io/service-account.name: spotify-deployer}
type: kubernetes.io/service-account-token
EOF
F=~/.kube/spotify-deployer.conf; CA=$(mktemp); umask 077
kubectl config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > $CA
kubectl --kubeconfig=$F config set-cluster k8s --embed-certs --certificate-authority=$CA \
  --server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
kubectl --kubeconfig=$F config set-credentials spotify-deployer \
  --token=$(kubectl -n spotify-archiver get secret spotify-deployer-token -o jsonpath='{.data.token}' | base64 -d)
kubectl --kubeconfig=$F config set-context spotify --cluster=k8s --user=spotify-deployer --namespace=spotify-archiver
kubectl --kubeconfig=$F config use-context spotify; rm $CA
kubectl --kubeconfig=$F auth can-i patch deployment/backend      # yes
kubectl --kubeconfig=$F auth can-i patch cronjob/spotify-feeds   # yes
kubectl --kubeconfig=$F auth can-i get secrets                   # no
```

To revoke it, delete the Secret `spotify-deployer-token`: the token stops working at once.

Until 2026-12-08 both app repos' `deploy.yml` ran `docker compose up -d` in the stopped Compose
directories; after the move that would have restarted the retired stacks next to the cluster.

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
