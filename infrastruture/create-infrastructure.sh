#!/bin/bash
#
# Pull AWS region, key id and key from ~/.aws files and
# put into current k8s namespace
#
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
source $SCRIPT_DIR/../.env
[[ "${nfs_server_ip:-}" == "192.168.1.240" ]] || {
  echo 'nfs_server_ip must be 192.168.1.240 before infrastructure deployment.' >&2
  exit 1
}
export aws_access_key_id_encoded=$(echo ${aws_access_key_id} | tr -d '[:space:]' | base64)
export aws_secret_access_key_encoded=$(echo ${aws_secret_access_key} | tr -d '[:space:]' | base64)
export aws_default_region_encoded=$(echo ${aws_default_region} | tr -d '[:space:]' | base64)
#
# Enable plugins
#
microk8s enable community
microk8s enable rbac
microk8s enable cert-manager
microk8s enable metallb:192.168.1.243-192.168.1.254
#  Patch metallb to only advertise on wired interfaces
microk8s kubectl -n metallb-system patch l2advertisement default-advertise-all-pools \
  --type merge \
  -p '{
    "spec": {
      "nodeSelectors": [
        {
          "matchLabels": {
            "net": "wired"
          }
        }
      ]
    }
  }'
# Patch to address denial issues on ARP requests - see https://chatgpt.com/share/68ed89cc-4738-800c-aa12-1174005ad05f
microk8s kubectl -n metallb-system patch ds speaker --type='json' -p='[
 {"op":"replace","path":"/spec/template/spec/containers/0/securityContext/allowPrivilegeEscalation","value":true},
 {"op":"add","path":"/spec/template/spec/containers/0/securityContext/privileged","value":true},
 {"op":"add","path":"/spec/template/spec/containers/0/securityContext/capabilities/add/-","value":"NET_ADMIN"},
 {"op":"add","path":"/spec/template/spec/containers/0/securityContext/seccompProfile","value":{"type":"Unconfined"}},
 {"op":"add","path":"/spec/template/metadata/annotations","value":{"container.apparmor.security.beta.kubernetes.io/speaker":"unconfined"}}
]'
microk8s kubectl -n metallb-system rollout restart ds/speaker

microk8s enable registry
microk8s enable metrics-server
microk8s enable kwasm
#
# Install Envoy for Gateway API support
#
eg_version=v1.10.1
# Gateway API (experimental channel) and Envoy Gateway CRDs
(set -o pipefail
 microk8s helm3 template eg oci://docker.io/envoyproxy/gateway-crds-helm \
   --version "$eg_version" \
   --set crds.gatewayAPI.enabled=true \
   --set crds.gatewayAPI.channel=experimental \
   --set crds.envoyGateway.enabled=true \
 | microk8s kubectl apply --server-side -f -) || exit $?
# Controller only; CRDs were applied above
microk8s helm3 install eg oci://docker.io/envoyproxy/gateway-helm \
  --version "$eg_version" -n envoy-gateway-system --create-namespace \
  --skip-crds --set crds.enabled=false || exit $?
microk8s kubectl wait --timeout=5m -n envoy-gateway-system deployment/envoy-gateway --for=condition=Available
#
# Install the CSI Driver so we can use NFS Storage
#
microk8s helm3 repo add csi-driver-nfs https://raw.githubusercontent.com/kubernetes-csi/csi-driver-nfs/master/charts
microk8s helm3 repo update
microk8s helm3 install csi-driver-nfs csi-driver-nfs/csi-driver-nfs \
    --namespace kube-system \
    --set kubeletDir=/var/snap/microk8s/common/var/lib/kubelet
# Wait for it to be ready
microk8s kubectl wait pod --selector app.kubernetes.io/name=csi-driver-nfs --for condition=ready --namespace kube-system
#
# Annotate all nodes so they get the SpinKube operator
# 
microk8s kubectl annotate node --all kwasm.sh/kwasm-node=true
#
# Addition cluster role for Gateway and HTTPRoute support
#
microk8s kubectl apply -f exdns-role-bindings.yaml
#
# Create/Update namespace
#
cat <<EOF | microk8s kubectl apply -f -
apiVersion: v1
kind: Namespace
metadata: 
    name: infrastructure
EOF
#
# Install k83_gateway for external DNS, setting the domain and IP Port
#
microk8s helm repo add k8s_gateway https://k8s-gateway.github.io/k8s_gateway
microk8s helm install exdns --namespace infrastructure \
  --set domain=k8s.koeppster.lan,service.type=LoadBalancer,service.loadBalancerIP=192.168.1.245 \
  --set "watchedResources={Ingress,Service,HTTPRoute,Gateway}" \
  k8s_gateway/k8s-gateway
#
# Create the docker images used
#
"$SCRIPT_DIR/scripts/build-import-awsecr.sh" || exit $?
"$SCRIPT_DIR/scripts/build-import-awsdns.sh" || exit $?
#
# Create WASM Runtime Classes for SpinKube
#
cat <<EOF | microk8s kubectl apply -f -
apiVersion: node.k8s.io/v1
kind: RuntimeClass
metadata:
    name: wasmtime-spin
handler: spin
EOF
#
# Label namespaces so they get the aws ecr secrets 
#
kubectl label namespace --overwrite default koeppster.net\/aws_enabled=true
kubectl label namespace --overwrite infrastructure koeppster.net\/aws_enabled=true
#
# Create other resources 
#
(set -o pipefail; envsubst < "$SCRIPT_DIR/create-aws-credentials.yaml" | microk8s kubectl apply -f -) || exit $?
"$SCRIPT_DIR/scripts/deploy-awsdns.sh" || exit $?
export ecrtoken_issuer_schedule
envsubst '${ecrtoken_issuer_schedule}' < "$SCRIPT_DIR/aws-ecr-role-and-cron.yaml" | microk8s kubectl apply -f -
envsubst < create-storage-class.yaml | kubectl apply -f -
envsubst < postgres-storage-class.yaml | kubectl apply -f -
envsubst < create-cert-issuer.yaml | kubectl apply -f -
envsubst < create-gateway-cert.yaml | kubectl apply -f -
#
# Patch to ensure fixed IP address for Envoy Gateway LoadBalancer
#
kubectl apply -f envoy-proxy-patch.yaml
kubectl apply -f create-gateways.yaml
