# discord-bot

Discord music bot (`/play` from YouTube, Spotify links resolved to YouTube). The image is
`ghcr.io/malishn22/discord-bot`, built by CI in the upstream `malishn22/discord-bot` repo. It is
**private** on GHCR. Nothing listens: the bot only makes outbound connections to Discord, YouTube
and Spotify.

**Runs on Kubernetes since 2026-12-04** (`k8s/`); the Compose stack was removed the same day.
`.env` stays on the box (gitignored) as the source the Secret is created from. **Never run two
copies:** Discord delivers every event to every session logged in with the same token, so two
copies answer every command twice.

## Kubernetes (`k8s/`)

| File | What it is | The Compose equivalent |
|---|---|---|
| `namespace.yaml` | Namespace `discord-bot`, Pod Security `restricted` enforced | — |
| `configmap.yaml` | The non-secret settings | the harmless half of `.env` |
| `deployment.yaml` | One pod, `strategy: Recreate`, image pinned by digest | the `bot:` service |
| `deployer.yaml` | ServiceAccount `discord-bot-deployer` for CD: may only set the image of `discord-bot` and watch the rollout | — |
| `kustomization.yaml` | Lets `kubectl apply -k k8s/` apply all of it | — |

Two Secrets are **created by hand on the box and never committed**:

```bash
# 1. Pull credential: a classic GitHub PAT with ONLY read:packages
#    (GHCR does not accept fine-grained tokens). read -s keeps it out of history.
read -rsp 'GHCR token: ' T && echo && kubectl -n discord-bot create secret docker-registry ghcr-pull \
  --docker-server=ghcr.io --docker-username=malishn22 --docker-password="$T"; unset T

# 2. App secrets: only the four secret keys from .env
kubectl -n discord-bot create secret generic discord-bot-env --from-env-file=<(grep -E \
  '^(DISCORD_TOKEN|DISCORD_APP_ID|SPOTIFY_CLIENT_ID|SPOTIFY_CLIENT_SECRET)=' .env)
```

To change a secret, delete and recreate it, then restart the pod with
`kubectl -n discord-bot rollout restart deploy/discord-bot`. Env vars are read once, at container
start.

### Deploys

A push to `malishn22/discord-bot` builds the image, then its **deploy** job runs on that repo's
self-hosted runner (`~/runners/discord-bot`, see `infra/ci/README.md`): `kubectl set image` with
the new digest, then `kubectl rollout status --timeout=10m`. The job summary prints the digest:
**copy it into `deployment.yaml`**, or the next `kubectl apply -k` rolls the bot back to the old
build. Same pattern as GHMS (`docs/ghms.md`). Flux image automation is the planned end of the
hand copy.

The job logs in as the ServiceAccount `discord-bot-deployer` (`k8s/deployer.yaml`): get, patch and watch
`deployment/discord-bot`, nothing else. The runner runs as the same user as the admin kubeconfig, which
is why it gets its own: `~/.kube/discord-bot-deployer.conf` (mode 600), built from a token Secret:

```bash
kubectl -n discord-bot apply -f - <<'EOF'
apiVersion: v1
kind: Secret
metadata:
  name: discord-bot-deployer-token
  annotations: {kubernetes.io/service-account.name: discord-bot-deployer}
type: kubernetes.io/service-account-token
EOF
F=~/.kube/discord-bot-deployer.conf; CA=$(mktemp); umask 077
kubectl config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > $CA
kubectl --kubeconfig=$F config set-cluster k8s --embed-certs --certificate-authority=$CA \
  --server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
kubectl --kubeconfig=$F config set-credentials discord-bot-deployer \
  --token=$(kubectl -n discord-bot get secret discord-bot-deployer-token -o jsonpath='{.data.token}' | base64 -d)
kubectl --kubeconfig=$F config set-context discord-bot --cluster=k8s --user=discord-bot-deployer --namespace=discord-bot
kubectl --kubeconfig=$F config use-context discord-bot; rm $CA
kubectl --kubeconfig=$F auth can-i patch deployment/discord-bot   # yes
kubectl --kubeconfig=$F auth can-i get secrets                     # no
```

To revoke it, delete the Secret `discord-bot-deployer-token`: the token stops working at once.

By hand (CI down, or a rollback): replace the digest in `deployment.yaml`, then

```bash
docker buildx imagetools inspect ghcr.io/malishn22/discord-bot:latest --format '{{.Manifest.Digest}}'
~/homelab/apps/scripts/apply.sh discord-bot
kubectl -n discord-bot rollout status deploy/discord-bot
```

`Recreate` stops the old pod **before** starting the new one, so there is a short gap and never
two bots. CRI-O keeps its own image store, separate from Docker's: the first pull of a new
digest downloads the whole image (~780 MB), which took about 4 minutes here.

### Check it

```bash
kubectl -n discord-bot get pods                    # 1/1 Running, RESTARTS 0
kubectl -n discord-bot logs deploy/discord-bot     # "Logged in to Discord", "Registered slash commands"
```

`ImagePullBackOff` with `401` in `kubectl -n discord-bot describe pod` means the `ghcr-pull`
token expired or was revoked. Create a new one and recreate the Secret.

### Design notes

- **DNS:** `dnsPolicy: None` with `8.8.8.8` and `8.8.4.4`, because the ISP DNS-blocks
  `discord.com`. This is the same workaround as Compose's `dns:` line. The pod therefore can't
  resolve cluster Service names. It doesn't need to. `options single-request-reopen` is
  **required**: without it every lookup stalls 5 s (glibc sends A and AAAA in parallel over one
  socket, and one reply is lost in the node's conntrack NAT). That is longer than Discord's 3 s
  deadline to acknowledge a slash command, so they fail with `Unknown interaction` (10062), while
  `.`-prefix text commands still work, just slowly.
- **Memory:** about 50 MiB idle. yt-dlp and ffmpeg run inside the container during playback, so
  the limit is 512 Mi. An OOM kill fires the `KubePodOOMKilled` alert to Discord.
- **No probes and no Service:** nothing listens. If the process exits, kubelet restarts it.
- **No PVC:** the bot keeps no state on disk. `data/` from the Compose era was always empty.
- **Unset on purpose:** `YTDLP_COOKIES_FILE` and `YTDLP_EXTRA_ARGS`. If YouTube starts answering
  sign-in or 403 errors, add the cookies file as a Secret mounted as a file, and set the path in
  the ConfigMap.

## Variables

`.env.example` documents every variable. Secret keys go in the Secret `discord-bot-env`; the rest
go in `k8s/configmap.yaml`.
