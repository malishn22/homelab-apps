# Homelab Apps

Deployment manifests for the applications running on my homelab: a single-node Kubernetes
cluster (kubeadm) on a mini PC at home.

> **No application source code here.** Every image is built in its own repository and pulled
> from `ghcr.io/malishn22/*`. This repo decides how those images run.

Cluster, monitoring and networking live in the companion repo.

[![Infra Repo](https://img.shields.io/badge/Repo-homelab--infra-blue?style=for-the-badge)](https://github.com/malishn22/homelab-infra)

---

## 🧩 What runs here

| App | What it is | Source |
|---|---|---|
| **GHMS** | Game server manager: starts Minecraft, Satisfactory and Hytale servers as pods on demand | `malishn22/ghms-dev` |
| **spotify-archiver** | Nightly archive of my Spotify listening, with a web UI (Postgres + CronJob) | `malishn22/spotify-archiver`, `spotify-archiver-web` |
| **discord-bot** | Discord music bot | `malishn22/discord-bot` |
| **bgl-discord-bot** | Bot for a Discord community server | `malishn22/bgl-discord-bot` |

## ⚙️ How it works

- **Kubernetes manifests, applied with kustomize.** Each app has its own namespace, and its
  images are pinned by digest.
- **Secrets stay out of git.** They're created by hand on the host from gitignored `.env` files;
  every app ships a `.env.example`.
- **Least privilege by default:** non-root pods where possible, explicit memory limits, and no
  API tokens where an app doesn't need one. GHMS creates game servers through a namespaced Role
  plus an admission policy, instead of the Docker socket.
- **CI** builds and pushes images from each source repo on a self-hosted runner.

## 🗂️ Repository structure

```text
apps/
├─ ghms/               # game server manager: k8s/ manifests, Compose rollback, runtime data (gitignored)
├─ spotify-archiver/   # k8s/ manifests + the two Compose projects kept as rollback
├─ discord-bot/        # k8s/ manifests
├─ bgl-discord-bot/    # kustomization + k8s/, config examples
└─ docs/               # operating notes: deploys, Secrets, rollbacks, traps, history
```

## 📚 Docs

- [`docs/ghms.md`](docs/ghms.md): GHMS on Kubernetes (deploy, Secrets, rollback, caveats)
- [`docs/notes.md`](docs/notes.md): images and builds, Compose rollbacks, per-stack notes and traps
- Each app's own `README.md`: how to run it
