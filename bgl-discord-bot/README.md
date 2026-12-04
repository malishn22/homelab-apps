# bgl-discord-bot

The server's community bot: `/lfg` posts, event requests and review, and invite tracking. The image
`ghcr.io/malishn22/bgl-discord-bot` is built by CI in `malishn22/bgl-discord-bot` and is
**private** on GHCR. Nothing listens: the bot only makes outbound connections to Discord.

**Runs on Kubernetes since 2026-12-04**, namespace `bgl-discord-bot`. `docker-compose.yml` and
`data/` are kept, stopped, as a rollback. `data/` is the cold copy the PVC was seeded from.
**Never run both:** two sessions on one token answer every interaction twice.

```bash
kubectl apply --server-side -k apps/bgl-discord-bot/
kubectl -n bgl-discord-bot logs deploy/bgl-discord-bot   # "[boot] logged in as ..."
```

`--server-side` is required: the images ConfigMap is about 370 KB once base64-encoded, and
client-side apply also stores a copy in an annotation capped at 256 KB ("metadata.annotations:
Too long").

## Pieces

| What | Where | In git? |
|---|---|---|
| Deployment, `replicas: 1`, `Recreate`, Pod Security `restricted` | `k8s/deployment.yaml` | yes |
| `bot.db` (SQLite, WAL) | PVC `bgl-data` → `/app/data` | no (data) |
| Game images | ConfigMap `bgl-images`, generated from `config/images/` | yes |
| `config.json` (channel IDs) | Secret `bgl-config` | **no**: identifying, and this repo is public |
| `DISCORD_TOKEN`, `CLIENT_ID`, `GUILD_ID` | Secret `bgl-discord-bot-env` | no |

`/app/config` is a **projected volume**: `config.json` from the Secret and `images/*` from the
ConfigMap, merged into the one directory `config.json` expects. A new image needs both the file in
`config/images/` and an `items` entry in `deployment.yaml`.

## Secrets (created by hand)

```bash
cd ~/homelab/apps/bgl-discord-bot
kubectl -n bgl-discord-bot create secret generic bgl-discord-bot-env \
  --from-env-file=<(grep -E '^(DISCORD_TOKEN|CLIENT_ID|GUILD_ID)=' .env)
kubectl -n bgl-discord-bot create secret generic bgl-config --from-file=config.json=config/config.json
# ghcr-pull: copy of the read:packages pull Secret from the discord-bot namespace
```

**To change `config.json`**, edit the local file, then recreate the Secret:
`kubectl -n bgl-discord-bot create secret generic bgl-config --from-file=config.json=config/config.json --dry-run=client -o yaml | kubectl apply -f -`.
The file in the pod updates within about a minute. The bot reads it at start, so then run
`kubectl -n bgl-discord-bot rollout restart deploy/bgl-discord-bot`.

## Data

- **Back up** with the bot stopped, copying all three files: `bot.db`, `bot.db-wal`, `bot.db-shm`.
  The bot doesn't checkpoint the WAL on shutdown, so recent writes can live only in `-wal`.
  Copying `bot.db` alone loses them.
- Migrated 2026-12-04: a seed pod running the bot image (pre-pulls it, holds the PVC), then
  Compose stopped, a cold tar copy, a checksum match, and the pod started. Invite codes found:
  57 of 58 members, before and after.

## Notes

- DNS: `dnsPolicy: None` → Google DNS (the ISP blocks `discord.com`), with
  `single-request-reopen` (without it, glibc lookups stall 5 s through the node's NAT; see
  `discord-bot`).
- `TZ=Europe/Istanbul`, as in Compose, so event times are local.
- Metrics and logs appear in Grafana as `bgl-discord-bot-bot` under stack `bgl-discord-bot`.
