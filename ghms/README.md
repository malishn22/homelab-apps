# GHMS — game server manager

A web app that runs my game servers (Minecraft, Satisfactory, Hytale) on demand. The backend
creates one Kubernetes pod per server; the frontend is the control panel at `https://ghms.internal`.
Source: [`malishn22/ghms-dev`](https://github.com/malishn22/ghms-dev).

| | |
|---|---|
| Web | `https://ghms.internal` |
| Game servers | pods in namespace `ghms-servers`, reachable on the host's address by port |
| Deploy | `../scripts/apply.sh ghms` (guarded `kubectl apply --server-side -k k8s/`) |

Game servers are started and stopped from the web UI, not from manifests.

Operating notes (Secrets, rollback, caveats): [`../docs/ghms.md`](../docs/ghms.md).
