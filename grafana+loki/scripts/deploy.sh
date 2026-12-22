#!/bin/bash
set -euo pipefail
# First check if aliases are used
if [ -f ~/.bash_aliases ]; then
    shopt -s expand_aliases
    source ~/.bash_aliases
fi
#
# Get project root.
#
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
#
# Environment Variable Setups.  
#
# .env may hold unquoted values containing "$" (e.g. grafana_password); tolerate unset refs.
set +u
source $SCRIPT_DIR/../.env
set -u
export manifests_dir=$SCRIPT_DIR/../manifests
export values_dir=$SCRIPT_DIR/../values
export secrets_dir=$SCRIPT_DIR/../secrets

[[ "${nfs_server_ip:-}" == "192.168.1.240" ]] || {
  echo 'nfs_server_ip must be 192.168.1.240 before Grafana/Loki deployment.' >&2
  exit 1
}
pvc_states="$(python3 "$SCRIPT_DIR/../../nfs-ha/scripts/verify-migrated-claims.py" grafana \
  grafana-pv-claim loki-pv-claim box-collector-pv-claim)"

GRAFANA_CHART_VERSION=14.5.0
LOKI_CHART_VERSION=21.4.3
ALLOY_CHART_VERSION=1.16.0

microk8s helm repo add grafana https://grafana.github.io/helm-charts
microk8s helm repo add grafana-community https://grafana-community.github.io/helm-charts
microk8s helm repo update grafana grafana-community
envsubst < $manifests_dir/grafana-storage-class.yaml | microk8s kubectl apply -f -
microk8s kubectl apply -f $manifests_dir/grafana-namespace.yaml
if grep -qx 'loki-pv-claim NEW' <<< "$pvc_states"; then
  microk8s kubectl apply -f "$manifests_dir/loki-pvc.yaml"
else
  echo 'Preserving verified grafana/loki-pv-claim binding.'
fi
if grep -qx 'grafana-pv-claim NEW' <<< "$pvc_states"; then
  microk8s kubectl apply -f "$manifests_dir/grafana-pvc.yaml"
else
  echo 'Preserving verified grafana/grafana-pv-claim binding.'
fi
# One-time migration: the legacy loki-stack release (Loki 2.x + Promtail) owns a StatefulSet
# whose selector differs from the community chart, so it must be uninstalled first.
# loki-pv-claim is created outside Helm and is retained; the Loki data stays on it.
if microk8s helm -n grafana list -q --filter '^loki$' | grep -qx loki \
   && microk8s helm -n grafana list --filter '^loki$' | grep -q 'loki-stack'; then
  echo 'Replacing legacy loki-stack release with grafana-community/loki (PVC retained).'
  microk8s helm -n grafana uninstall loki
fi
microk8s helm upgrade --install loki grafana-community/loki --version $LOKI_CHART_VERSION -n grafana -f $values_dir/loki-values.yaml
microk8s kubectl -n grafana rollout status statefulset/loki --timeout=300s
microk8s helm upgrade --install alloy grafana/alloy --version $ALLOY_CHART_VERSION -n grafana -f $values_dir/alloy-values.yaml
microk8s helm upgrade --install grafana grafana-community/grafana --version $GRAFANA_CHART_VERSION -n grafana -f $values_dir/grafana-values.yaml
microk8s kubectl apply -f $manifests_dir/grafana-httproute.yaml
microk8s kubectl apply -f $manifests_dir/loki-httproute.yaml
microk8s kubectl -n grafana create secret generic box-jwt \
  --from-file=box-config.json=$secrets_dir/sandbox.json \
  --dry-run=client -o yaml | microk8s kubectl apply -f -
if grep -qx 'box-collector-pv-claim NEW' <<< "$pvc_states"; then
  microk8s kubectl apply -f "$manifests_dir/box-collector-pv-claim.yaml"
else
  echo 'Preserving verified grafana/box-collector-pv-claim binding.'
fi
microk8s kubectl apply -f $manifests_dir/box-collector-deployment.yaml
