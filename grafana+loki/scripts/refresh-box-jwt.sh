#!/bin/bash
#
# Refresh the grafana/box-jwt secret from secrets/sandbox.json and restart every
# Deployment/StatefulSet in the namespace whose pod template references that secret
# (volume, envFrom, env valueFrom, or projected volume).
#
# Usage: refresh-box-jwt.sh [--dry-run]
#
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
secrets_dir=$SCRIPT_DIR/../secrets
NAMESPACE=grafana
SECRET_NAME=box-jwt
SECRET_FILE=$secrets_dir/sandbox.json

DRY_RUN=0
case "${1:-}" in
  "") ;;
  --dry-run) DRY_RUN=1 ;;
  *) echo "Usage: $0 [--dry-run]" >&2; exit 2 ;;
esac

[[ -f "$SECRET_FILE" ]] || { echo "Missing $SECRET_FILE" >&2; exit 1; }
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$SECRET_FILE" \
  || { echo "$SECRET_FILE is not valid JSON" >&2; exit 1; }

# Find workloads (before changing anything) that consume the secret.
workloads="$(
  {
    microk8s kubectl -n "$NAMESPACE" get deployments -o json
    echo '@@SPLIT@@'
    microk8s kubectl -n "$NAMESPACE" get statefulsets -o json
  } | python3 -c '
import json, sys
secret = sys.argv[1]
d_raw, s_raw = sys.stdin.read().split("@@SPLIT@@")
def uses(spec):
    for v in spec.get("volumes", []) or []:
        if (v.get("secret") or {}).get("secretName") == secret:
            return True
        for src in (v.get("projected") or {}).get("sources", []) or []:
            if (src.get("secret") or {}).get("name") == secret:
                return True
    for c in (spec.get("containers", []) or []) + (spec.get("initContainers", []) or []):
        for ef in c.get("envFrom", []) or []:
            if (ef.get("secretRef") or {}).get("name") == secret:
                return True
        for e in c.get("env", []) or []:
            if ((e.get("valueFrom") or {}).get("secretKeyRef") or {}).get("name") == secret:
                return True
    return False
for kind, raw in (("deployment", d_raw), ("statefulset", s_raw)):
    for item in json.loads(raw).get("items", []):
        if uses(item["spec"]["template"]["spec"]):
            print(kind + "/" + item["metadata"]["name"])
' "$SECRET_NAME"
)"

echo "Workloads using secret $NAMESPACE/$SECRET_NAME:"
if [[ -n "$workloads" ]]; then sed 's/^/  /' <<< "$workloads"; else echo "  (none)"; fi

if (( DRY_RUN )); then
  echo "Dry run: secret not updated, nothing restarted."
  exit 0
fi

# 1) Update the secret (same method as deploy.sh).
microk8s kubectl -n "$NAMESPACE" create secret generic "$SECRET_NAME" \
  --from-file=box-config.json="$SECRET_FILE" \
  --dry-run=client -o yaml | microk8s kubectl apply -f -

# 2) Restart consumers. Needed even for volume mounts: subPath mounts never see secret updates.
[[ -n "$workloads" ]] || { echo "No consumers to restart."; exit 0; }
while read -r w; do
  microk8s kubectl -n "$NAMESPACE" rollout restart "$w"
done <<< "$workloads"
while read -r w; do
  microk8s kubectl -n "$NAMESPACE" rollout status "$w" --timeout=300s
done <<< "$workloads"
echo "box-jwt refreshed and consumers restarted."
