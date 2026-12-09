# GHMS on Kubernetes: operating notes

Self-hosted control plane for game servers. A FastAPI backend creates one **pod** per game
instance through the Kubernetes API; a Vite frontend drives it. **On Kubernetes since 2026-12-07**
(Phase 7); before that it spawned Docker containers through the Docker socket.

Source lives in [`malishn22/ghms-dev`](https://github.com/malishn22/ghms-dev) (design:
`docs/kubernetes-runtime.md` there). The deploy lives in `ghms/` in this repo —
**never build from there.**

| | |
|---|---|
| Web | **`https://ghms.internal`** (Gateway + home CA; needs AdGuard as DNS) |
| API | Service `ghms-backend.ghms:8000` (in-cluster; the frontend proxies `/api`) |
| Game servers | pods in namespace `ghms-servers`, ports on `192.168.1.15` via `hostPort` |
| Images | `ghcr.io/malishn22/minecraft-backend`, `minecraft-frontend`, pinned by digest |

> The directory was called `minecraft/` until July 2026, when GHMS grew past Minecraft. The
> `minecraft-*` image names still carry the old scope.

## How it fits together

```
ghms namespace                         ghms-servers namespace
  ghms-frontend ──/api──▶ ghms-backend ──(API: create/delete pods)──▶ mc-srv-..., satisfactory-srv-...
                          ServiceAccount + Role (k8s/rbac.yaml)        checked by the admission policy
                          hostPath backend/data → /data                hostPath world dir, hostPort 25565...
```

- **Permissions** (`ghms/k8s/rbac.yaml`): the backend may create/delete/exec pods and read their logs,
  events and metrics, **only in `ghms-servers`**. This replaced the Docker socket mount (host root).
- **The bouncer** (`ghms/k8s/admission-policy.yaml`): every pod in `ghms-servers` must use only world
  directories (`hostPath` type `Directory`) and game port ranges, with nothing privileged and no
  API token. Tested by dry-running bad pods as the backend; see the file's header.
- **Memory**: each server's request = limit = its RAM setting. If the node can't fit it, the
  start is refused with "not enough memory" (allocatable is ~22.7 GiB; the 12 G + 8 G pair doesn't fit).
- **Players** reach `192.168.1.15:<port>` as before. `hostPort` DNATs to the pod without SNAT, so
  servers see real player IPs, and the router forwards are unchanged.

## Deploy

```bash
~/homelab/apps/scripts/apply.sh ghms   # guarded kubectl apply --server-side -k ghms/k8s/
```

### Deploys

A push to ghms-dev `main` builds both images, then its **Deploy to Mini PC** job (self-hosted
runner on this box) runs `kubectl set image` with the new digests and waits for the rollout. Its
job summary lists the digests: **copy them into `ghms/k8s/workloads.yaml`**, or the next
`kubectl apply -k` rolls GHMS back to the old build.

The job logs in as the ServiceAccount `ghms-deployer` (`ghms/k8s/deployer.yaml`): get, patch and
watch the two GHMS Deployments, nothing else. The runner runs as the same user as the admin
kubeconfig, which is why it gets its own. Its kubeconfig, `~/.kube/ghms-deployer.conf` (mode 600),
is built from a token Secret:

```bash
kubectl -n ghms apply -f - <<'EOF'
apiVersion: v1
kind: Secret
metadata:
  name: ghms-deployer-token
  annotations: {kubernetes.io/service-account.name: ghms-deployer}
type: kubernetes.io/service-account-token
EOF
F=~/.kube/ghms-deployer.conf; CA=$(mktemp); umask 077
kubectl config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > $CA
kubectl --kubeconfig=$F config set-cluster k8s --embed-certs --certificate-authority=$CA \
  --server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
kubectl --kubeconfig=$F config set-credentials ghms-deployer \
  --token=$(kubectl -n ghms get secret ghms-deployer-token -o jsonpath='{.data.token}' | base64 -d)
kubectl --kubeconfig=$F config set-context ghms --cluster=k8s --user=ghms-deployer --namespace=ghms
kubectl --kubeconfig=$F config use-context ghms; rm $CA
kubectl --kubeconfig=$F auth can-i patch deployment/ghms-backend   # yes
kubectl --kubeconfig=$F auth can-i get secrets                     # no
```

To revoke it, delete the Secret `ghms-deployer-token`: the token stops working at once.

### Secrets

Secrets, created by hand, never committed:

```bash
# GHCR read token: the same one as the other apps (copied, so the value is never printed)
kubectl -n discord-bot get secret ghcr-pull -o json | python3 -c "import json,sys;s=json.load(sys.stdin);print(json.dumps({'apiVersion':'v1','kind':'Secret','type':s['type'],'metadata':{'name':'ghcr-pull','namespace':'ghms'},'data':s['data']}))" | kubectl apply -f -

# App settings from .env. Strip surrounding quotes: Compose does, kubectl does NOT, and a quoted
# CurseForge key gives 403 on every mod lookup.
cd ~/homelab/apps/ghms && grep -E '^(CURSEFORGE_API_KEY|CURSEFORGE_BASE_URL|MODRINTH_BASE_URL|MODRINTH_USER_AGENT)=' .env \
  | sed -E "s/=([\"'])(.*)\1$/=\2/" \
  | kubectl -n ghms create secret generic ghms-env --from-env-file=/dev/stdin --dry-run=client -o yaml | kubectl apply -f -
```

### Rollback to Docker

The Compose stack is **stopped, not removed** (`docker-compose.yml`, same data directory):

```bash
kubectl -n ghms scale deploy/ghms-backend --replicas=0    # never two backends on instances.json
docker compose -f ~/homelab/apps/ghms/docker-compose.yml start
```

Game servers then run as Docker containers again (GHMS's default runtime).

## Instances

Game servers are **not** stacks or manifests. GHMS creates them on demand and records them in
`backend/data/instances/instances.json`. Start and stop them from the GHMS UI.

| Instance | Game | Port | RAM |
|---|---|---|---|
| Craftoria Server 5 | minecraft | 25565 | 12 G |
| My Modpack | minecraft | 25566 | 7 G |
| YYO Server | satisfactory | 7777 tcp+udp, 8888 | 8 G |
| My Hytale Server | hytale | 5520 udp | 8 G |

## Caveats

### Stop waits up to 120 s for the save

Stop sends Minecraft its own `stop` command and waits up to **120 s** for it to save and exit,
then removes the pod (other games: SIGTERM, same 120 s). It used to be 20 s, and on 2026-12-07 a
modpack lost its `playerdata` and `level.dat` to it. A `[WARN] ... save may be incomplete` line
means the 120 s ran out. Pods also carry `terminationGracePeriodSeconds: 120`, so a pod deleted
by hand gets the same time.

### `instances.json` stores absolute host paths

`instance_dir` and `extract_dir` are written as full host paths like
`~/homelab/apps/ghms/backend/data/servers/...`. **Renaming any directory above
`backend/data/servers/` breaks instances until this file is edited to match**, and the admission
policy's world root (`ghms/k8s/admission-policy.yaml`) and `HOST_SERVERS_ROOT` (`ghms/k8s/workloads.yaml`)
must follow. The Minecraft entries store a *container-side* path (`/data/servers/...`) while
Hytale and Satisfactory store host paths.

On Kubernetes a wrong path **fails loudly**: the pod's world volume is `hostPath` type
`Directory`, so a missing directory is a FailedMount that GHMS shows as an error. Under Docker,
the daemon created the missing directory and booted an **empty world** reporting ONLINE.

### Ports: the scheduler only knows pods

Two game servers on the same port: the second stays Pending and GHMS says "port in use". But a
host process or Docker container holding that port is invisible to the scheduler. Check
`~/homelab/PORTS.md`. The admission policy only allows the game port ranges listed in its file.

## Files (`ghms/`)

```
ghms/
├─ k8s/                          the deployment (namespaces, RBAC, policy, workloads)
├─ docker-compose.yml            Docker rollback copy (stopped)
├─ docker-compose.dev.yml        dev — builds from the upstream checkout (run from ghms-dev)
├─ .env.example                  .env feeds the ghms-env Secret (and the Compose rollback)
├─ backend/{Dockerfile, data/}   data/ is runtime state — gitignored
└─ frontend/{Dockerfile, docker-entrypoint.sh}
```

`backend/data/` holds `instances/` (instance registry + backup settings), `servers/` (per-instance
game data, ~33 G), `backups/`, and the `*-defaults` templates applied to new servers.
