# MicroK8s 1.36 upgrade compatibility review

> **Status:** historical (2026-11-07). The cluster was upgraded to 1.37.4 on 2026-12-22, so these findings no longer describe the live stack.

Review date: **2026-11-07**.

**Recommendation: hold off on upgrading this stack as-is.** MicroK8s 1.36 is a reasonable target, but the supporting components and recovery plan need preparation first. The biggest risks are gateway/certificate compatibility, the container runtime transition, and service interruptions during node maintenance.

This review covered [component_inventory.md](component_inventory.md), repository configuration, and live cluster state. All four nodes were Ready on **1.33.13**, Helm versions matched the inventory, and no pods were Pending or Failed. No files or cluster resources were changed during the assessment; this document was saved afterward at the user's request.

## Priority findings

| Priority | Finding | Impact |
| --- | --- | --- |
| High | **Upgrade through 1.34 → 1.35 → 1.36.** MicroK8s does not test skipped minor versions; existing add-ons and Calico are not automatically upgraded. | A direct channel jump leaves old infrastructure components running against a substantially newer API server. Complete each minor across the cluster before proceeding. [Canonical upgrade guidance](https://canonical.com/microk8s/docs/upgrading) |
| High | **Envoy Gateway 1.5.0 is outside its supported range.** Its published Kubernetes range ends at 1.33, and it is end-of-life. | All public and LAN routes depend on it. Plan an Envoy/Gateway API upgrade together; the current matrix lists **Envoy Gateway 1.9** across Kubernetes 1.33–1.36. This is a compatibility gap, not proof that 1.5 immediately fails. [Compatibility matrix](https://gateway.envoyproxy.io/news/releases/matrix/) |
| High | **cert-manager 1.17.1 is also outside its supported range.** Upstream support ended, and its compatibility range ends at 1.33. | Certificate renewal and admission webhooks need a supported version. **cert-manager 1.21** lists Kubernetes 1.33–1.36, providing a potential preparation target subject to its upgrade instructions. [Supported releases](https://cert-manager.io/docs/releases/) |
| High | **The backup helper does not match the live datastore.** [backup-cluster.sh](../bin/backup-cluster.sh) stops etcd before copying the backend, while this cluster runs dqlite. | It does not quiesce the actual datastore and even tolerates files changing during the copy. Do not rely on it as the upgrade recovery plan. Canonical provides `microk8s dbctl` for dqlite backup/restore; application data needs separate backups. [Command reference](https://canonical.com/microk8s/docs/command-reference#microk8s-dbctl) |
| High | **Expect application outages during rolling maintenance.** Both gateway proxies, DNS deployments, databases, and almost every application have one replica. The only PodDisruptionBudget is for Calico’s controller. | Cluster control-plane HA does not make these applications highly available. The registry is additionally tied by its hostpath PV to **ubuntu-mini**, so it cannot relocate while that node is unavailable. |

## Other compatibility and operational risks

- **Container runtime and KWASM:** the live nodes run containerd **1.7.29**. MicroK8s 1.35 introduces containerd 2.1, and 1.36 release notes list 2.2.3. The local runtime configuration contains KWASM-added handlers, so configuration migration and shim compatibility need testing. No current workload uses `wasmtime-spin`, limiting direct application exposure. Cgroup v2 is confirmed on the inspected host; the other nodes still need confirmation because Kubernetes 1.35 changes the cgroup-v1 failure default. [MicroK8s release notes](https://canonical.com/microk8s/docs/release-notes), [Kubernetes 1.35 changelog](https://github.com/kubernetes/kubernetes/blob/master/CHANGELOG/CHANGELOG-1.35.md)

- **Calico 3.29.3 and MetalLB 0.14.9:** Kubernetes 1.36 compatibility was not established for these installed versions. Treat networking validation as a prerequisite. MetalLB also has live privilege, seccomp, and AppArmor customizations that must survive any add-on update. Simply disabling/re-enabling add-ons is not an adequate migration plan here.

- **AWS automation carries an old Kubernetes client:** both [awsecr.Dockerfile](../infrastruture/awsecr.Dockerfile) and [awsdns.Dockerfile](../infrastruture/awsdns.Dockerfile) use `alpine/k8s:1.29.4`. That recipe is outside kubectl’s supported ±1-minor skew for 1.36. The actual client inside the running images was not inspected. Both live workloads also use `imagePullPolicy: Never`, so their imported images must exist on every possible destination node. Failure could interrupt DNS automation or ECR credential refresh. [Version-skew policy](https://kubernetes.io/releases/version-skew-policy/)

- **Mutable image tags add restart risk:** rescheduled workloads using `latest`, `latest-slim`, or untagged `alpine/psql` may fetch different application builds. That can introduce application changes during what appears to be a platform-only upgrade.

- **Logging needs separate attention:** live Loki is **2.6.1**, despite the chart reporting 2.9.3. Promtail 2.9.3 is past Promtail’s March 2026 end-of-life. This is maintenance debt rather than a demonstrated 1.36 blocker, but log collection should be tested through the runtime transition. [Promtail lifecycle](https://grafana.com/docs/loki/latest/send-data/promtail/)

## What appears lower risk

| Area | Assessment |
| --- | --- |
| Application manifests | No obvious removed built-in API was found in the reviewed manifests. Deployments, StatefulSets, CronJobs, RBAC, and storage use stable APIs. No `gitRepo` volumes were found in live pods; that volume plugin is permanently disabled in 1.36. [Release notes](https://kubernetes.io/blog/2026/04/22/kubernetes-v1-36-release/) |
| NFS CSI 4.11.0 | The driver publishes Kubernetes **1.21+** compatibility. Its MicroK8s kubelet paths are configured correctly. This does not replace testing remounts, provisioning, and database recovery after rescheduling. [Driver compatibility](https://github.com/kubernetes-csi/csi-driver-nfs) |
| Metrics Server 0.7.2 | Its published range is Kubernetes **1.27+**; no specific 1.36 incompatibility was identified. [Compatibility matrix](https://github.com/kubernetes-sigs/metrics-server#compatibility-matrix) |
| Gateway `externalIPs` | Both live Envoy Services use this field. Kubernetes 1.36 **deprecates but does not remove it**. Expect warnings and plan a later cleanup around the existing MetalLB-assigned addresses. [Release notes](https://kubernetes.io/blog/2026/04/22/kubernetes-v1-36-release/) |
| Legacy Endpoints | The external `localapp` and `boxhook` backends use Endpoints resources. These are deprecated, but this is not a confirmed 1.36 removal blocker. The API-server deprecated-use metric currently reports Endpoints. |
| Disabled features | Dashboard removal, GPU runtime-default changes, and the MicroK8s ingress-controller transition do not directly affect the enabled stack. [MicroK8s release notes](https://canonical.com/microk8s/docs/release-notes) |

The NFS shutdown **dry run** discovered nine active workloads plus the retired PostgreSQL 14 StatefulSet at zero replicas. No shutdown occurred. The registry remains outside this NFS maintenance mechanism.

## Recommended preparation order

1. Establish tested dqlite and application-data recovery.
2. Choose supported gateway, certificate, and networking versions.
3. Validate containerd/KWASM and image availability.
4. Schedule three sequential minor upgrades with service checks after each node. Include HTTPS, certificate issuance, LAN DNS, external backends, ECR pulls, NFS mounts, database recovery, and logging.

At review time, the Snap Store advertised **1.36/stable as 1.36.2, revision 9092** on this host. Validate that exact target rather than assuming “1.36” means the newest upstream patch. Recheck channel availability before execution.

Preserve the inventory’s existing `boxmcp` missing-backend issue as a baseline—it is not an upgrade regression.

## Assessment limits

This review identifies preparation requirements; it does **not** certify the stack on 1.36, since no upgrade or disruptive compatibility test was performed. Compatibility matrices and release channels can change after the review date.
