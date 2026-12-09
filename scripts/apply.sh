#!/bin/bash
# Apply one app stack with kustomize — but refuse if CI has deployed an image git doesn't know about.
#
#   scripts/apply.sh <stack> [--rollback] [extra kubectl apply args]
#   scripts/apply.sh bgl-discord-bot
#
# Why: CI deploys (`kubectl set image` from the self-hosted runners) move the cluster ahead of git.
# A plain `kubectl apply -k` makes the cluster match git again, which silently rolls the app back
# to the last digest someone copied into the manifests. That happened to bgl-discord-bot on
# 2026-12-09. This script compares every container image git would set with what is running and
# stops, printing the live digest to copy into git, if they differ.
#
#   --rollback   apply anyway: you really do want git's (older) image back.
#
# It always applies --server-side (bgl's ConfigMap is too big for client-side apply) with
# --force-conflicts: git is the source of truth, and the only other writer of these fields is the
# CI deploy, which this guard has just checked for.
set -euo pipefail

APPS=$(cd "$(dirname "$0")/.." && pwd)
stack=${1:?usage: scripts/apply.sh <stack> [--rollback] [kubectl apply args]}; shift
rollback=0
args=()
for a in "$@"; do [ "$a" = --rollback ] && rollback=1 || args+=("$a"); done

# Kustomizations that embed files live at the stack root, the rest in k8s/ (apps/CLAUDE.md).
if   [ -f "$APPS/$stack/kustomization.yaml" ];     then dir=$APPS/$stack
elif [ -f "$APPS/$stack/k8s/kustomization.yaml" ]; then dir=$APPS/$stack/k8s
else echo "no kustomization for '$stack' in $APPS/$stack or $APPS/$stack/k8s" >&2; exit 2; fi

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
chmod 700 "$tmp"   # the render contains Secrets (bgl's generated config.json)

# kubectl prints several objects as back-to-back JSON documents, not one list: wrap them in one.
to_list() {
  python3 -I -c '
import json, sys
dec, s, i, out = json.JSONDecoder(), open(sys.argv[1]).read(), 0, []
while True:
    while i < len(s) and s[i].isspace(): i += 1
    if i >= len(s): break
    o, i = dec.raw_decode(s, i); out.extend(o["items"] if o.get("kind") == "List" else [o])
json.dump({"items": out}, open(sys.argv[2], "w"))' "$1" "$2"
}

# Render, then let kubectl turn it into JSON so plain python3 can read it (no PyYAML on the box).
kubectl kustomize "$dir" | kubectl create --dry-run=client -o json -f - > "$tmp/want.raw"
to_list "$tmp/want.raw" "$tmp/want.json"

# The live copies of every workload the render contains (missing ones are simply new).
python3 -I - "$tmp/want.json" > "$tmp/targets" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1]))
for o in d.get("items", [d]):
    if o["kind"] in ("Deployment", "StatefulSet", "DaemonSet", "CronJob"):
        print(o["metadata"].get("namespace", "default"), o["kind"].lower(), o["metadata"]["name"])
EOF
echo '{"items":[]}' > "$tmp/live.json"
if [ -s "$tmp/targets" ]; then
  while read -r ns kind name; do
    kubectl -n "$ns" get "$kind" "$name" -o json --ignore-not-found
  done < "$tmp/targets" > "$tmp/live.raw"
  to_list "$tmp/live.raw" "$tmp/live.json"
fi

# Compare image by image. Exit 3 = drift.
set +e
python3 -I - "$tmp/want.json" "$tmp/live.json" <<'EOF'
import json, sys
def images(doc):
    out = {}
    for o in doc.get("items", [doc]):
        k = o.get("kind")
        if k not in ("Deployment", "StatefulSet", "DaemonSet", "CronJob"): continue
        spec = o["spec"]["jobTemplate"]["spec"]["template"]["spec"] if k == "CronJob" else o["spec"]["template"]["spec"]
        for c in spec.get("initContainers", []) + spec.get("containers", []):
            out[(o["metadata"].get("namespace", "default"), k.lower(), o["metadata"]["name"], c["name"])] = c["image"]
    return out
want, live = images(json.load(open(sys.argv[1]))), images(json.load(open(sys.argv[2])))
drift = [(key, want[key], live[key]) for key in sorted(want) if key in live and live[key] != want[key]]
if not drift:
    print(f"guard: {len(want)} container image(s) match the cluster")
    sys.exit(0)
print("guard: the cluster runs images git doesn't know about (a CI deploy since the last digest copy):\n")
for (ns, kind, name, c), w, l in drift:
    print(f"  {ns}/{kind}/{name} [{c}]")
    print(f"    git : {w}")
    print(f"    live: {l}\n")
print("Copy each 'live' value into the manifest and run this again.")
print("Only if you really want git's older image back: add --rollback.")
sys.exit(3)
EOF
rc=$?
set -e
if [ $rc -eq 3 ] && [ $rollback -eq 0 ]; then exit 3; fi
if [ $rc -ne 0 ] && [ $rc -ne 3 ]; then echo "guard failed (exit $rc), nothing applied" >&2; exit $rc; fi
[ $rc -eq 3 ] && echo "--rollback given: applying git's images anyway."

kubectl apply --server-side --force-conflicts -k "$dir" ${args[@]+"${args[@]}"}
