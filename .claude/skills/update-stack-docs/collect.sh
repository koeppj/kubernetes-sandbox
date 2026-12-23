#!/usr/bin/env bash
# Read-only snapshot of the live cluster for the update-stack-docs skill.
# Never reads Secrets, ConfigMaps, or .env files.
set -uo pipefail
K="microk8s kubectl"
section() { printf '\n## %s\n' "$1"; }

section date;     date -u +%F
section nodes;    $K get nodes -o wide
section snap;     snap list microk8s
section addons;   microk8s status
section helm;     microk8s helm3 list -A
section workloads
$K get deploy,statefulset,daemonset -A -o custom-columns='KIND:.kind,NS:.metadata.namespace,NAME:.metadata.name,DESIRED:.spec.replicas,READY:.status.readyReplicas,DS_DESIRED:.status.desiredNumberScheduled,DS_READY:.status.numberReady,IMAGES:..image'
section cronjobs
$K get cronjob -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,SCHEDULE:.spec.schedule,IMAGES:..image'
section running-image-ids
$K get pods -A -o jsonpath='{range .items[*]}{.metadata.namespace}{"/"}{.metadata.name}{" "}{.status.initContainerStatuses[*].imageID}{" "}{.status.containerStatuses[*].imageID}{"\n"}{end}'
section routes
$K get httproute -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,HOSTS:.spec.hostnames,GATEWAY:.spec.parentRefs[*].name,BACKEND:.spec.rules[*].backendRefs[*].name'
$K get tcproute -A
section gateways; $K get gateway -A
section storage;  $K get storageclass,pvc -A
section storageclass-targets
$K get storageclass -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.parameters.server}{" "}{.parameters.share}{"\n"}{end}'
section certificates; $K get certificate,clusterissuer -A
section runtimeclasses; $K get runtimeclass
section gateway-api
$K get crd gateways.gateway.networking.k8s.io -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version}{" "}{.metadata.annotations.gateway\.networking\.k8s\.io/channel}{"\n"}'
section namespaces; $K get ns --show-labels
section unhealthy-pods; $K get pods -A --no-headers | grep -vE 'Running|Completed' || echo none
