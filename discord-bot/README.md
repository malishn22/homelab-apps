# discord-bot

Discord music bot (`/play` from YouTube, Spotify links resolved to YouTube). The image is
`ghcr.io/malishn22/discord-bot`, built by CI in the upstream `malishn22/discord-bot` repo. It is
**private** on GHCR. Nothing listens: the bot only makes outbound connections to Discord, YouTube
and Spotify.

**Runs on Kubernetes since 2026-12-04** (`k8s/`). The Compose stack is kept, stopped, as a
rollback for a few days and is then removed. **Never run both:** Discord delivers every event to
every session logged in with the same token, so two copies answer every command twice.

## Kubernetes (`k8s/`)

| File | What it is | The Compose equivalent |
|---|---|---|
| `namespace.yaml` | Namespace `discord-bot`, Pod Security `restricted` enforced | — |
| `configmap.yaml` | The non-secret settings | the harmless half of `.env` |
| `deployment.yaml` | One pod, `strategy: Recreate`, image pinned by digest | the `bot:` service |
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

### Deploy a new build

There is no CI deploy for this bot. Get the new image's digest and replace it in
`deployment.yaml`:

```bash
docker buildx imagetools inspect ghcr.io/malishn22/discord-bot:latest --format '{{.Manifest.Digest}}'
kubectl apply -k k8s/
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

## Compose (rollback only)

```bash
kubectl -n discord-bot scale deploy/discord-bot --replicas=0   # first, or two bots answer
docker compose up -d
```

`.env.example` documents every variable. `BOT_TAG` is used only by Compose.
