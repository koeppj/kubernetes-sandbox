# Sandbox upgrade to MicroK8s 1.37.4

> **Status:** executed 2026-12-22; all four nodes reached 1.37.4. Kept as a record; see the [component inventory](./component_inventory.md) for current versions.

**One operator, one maintenance session, brief outages expected.** Save work and
pause demos. The [November review](update_compatability_review.md) identified
risks worth monitoring during the upgrade. The host’s `snap info microk8s` shows
**1.37/stable** as the highest numbered classic stable track. The alias `latest/stable` still offers
1.36.2 (9044). Use numbered channels and keep classic confinement. On
December 21 all nodes tracked 1.33/stable at 1.33.13 (9067), with
cert-manager 1.17.1, Envoy Gateway 1.5.0 and Calico 3.29.3.

| Pass | Channel | Observed version (revision) | Additional acceptance test |
| --- | --- | --- | --- |
| A | 1.34/stable | 1.34.9 (9063) | Validate admission, routing and storage after rescheduling |
| B | 1.35/stable | 1.35.6 (9072) | Exercise containerd 2.1, cgroup v2, local images and runtime handlers |
| C | 1.36/stable | 1.36.2 (9092) | Repeat runtime tests on containerd 2.2, verify external IPs and legacy backends |
| D | 1.37/stable | 1.37.4 (9767) | Verify kubelet arguments and final controller compatibility |

**Execution order** — prepare, hold auto-refresh and back up → controller
round 1 on 1.33 → A → smoke test → controller round 2 on 1.34 → B → C → D.
Smoke-test and back up after each pass before moving on. Both controller
rounds are part of the same session. Each pass takes four serial
refreshes. Finish all four nodes on a minor before starting the next.
A completed pass is a safe stopping point. Stopping after A, B or C is
acceptable. Do not start D late in the session.
Follow [Canonical's rolling procedure](https://canonical.com/microk8s/docs/upgrading)
and check the [release notes](https://canonical.com/microk8s/docs/release-notes)
if the offered versions have changed.

## Run everything from herdr on ubuntu-mini

The agents run under herdr on **ubuntu-mini**. `herdr-core` runs there as
a user process, and the operator connects to it remotely. herdr keeps the
agents running if the operator's connection drops. Backups are taken on
ubuntu-mini, so each one is also copied to ubuntu-slave1 in case
ubuntu-mini itself is lost (see step 1).

Every cluster command goes over SSH to a node, including ubuntu-mini
itself, so all command blocks look the same. Helm, backups and repo
scripts run on ubuntu-mini (`$mini`). kubectl runs on the current
control-plane host (`$ctl`). Snap commands run on the node being upgraded.
The handoff file lives on ubuntu-mini.

Refreshing the snap on ubuntu-mini restarts only MicroK8s services, not
herdr or sshd, so the agents keep running during mini's turn. If
ubuntu-mini itself goes down or herdr stops, restart herdr on ubuntu-mini
and resume from the handoff file. Use another control-plane host for
cluster checks until it returns.

### SSH access

Add this to `~/.ssh/config` on ubuntu-mini so every `ssh` and `scp` call
fails fast instead of prompting:

```
Host *.koeppster.lan
  BatchMode yes
  StrictHostKeyChecking yes
  ConnectTimeout 5
```

On December 21, batch SSH and `sudo -n true` worked from ubuntu-mini to
all four nodes, including ubuntu-mini itself. Recheck access to **all four** nodes before draining anything:

```bash
for h in ubuntu-slave2 ubuntu-master2 ubuntu-mini ubuntu-slave1; do
  ssh "$h.koeppster.lan" 'hostname -f && sudo -n true && snap list microk8s'
done
```

### Handoff file

Shell variables do not persist between agent commands, SSH sessions or
agents. All session state lives in one append-only file on ubuntu-mini,
`~/microk8s-upgrade/handoff.env`, shared by every herdr agent. It holds `key=value` lines and `#`
comment lines, so sourcing it loads the current state.

- **Start every command block** with
  `H=~/microk8s-upgrade/handoff.env; source "$H"`.
- **Record state by appending**, never by editing:
  `echo "key=value" >> "$H"`. The last assignment wins, so the file also
  keeps the history.
- **Record progress as comments** after every step that changes something:
  `echo "# $(date -Is) A ubuntu-slave2 drained" >> "$H"`.
- **Values must be plain tokens** (hostnames, versions, paths without spaces
  or quotes) because they are expanded locally and then re-parsed by the
  remote shell. Never put secrets in the file.
- **One agent changes the cluster at a time.** The agent in control is
  recorded in `owner`. Another agent takes over only after the current
  owner has stopped or appended a `# handoff to <agent>` line. The new
  agent then appends its own `owner=`. Other agents may run read-only
  commands.
- **When resuming**, read the end of the file, then check it against the
  cluster: `snap list microk8s` on each node, `get nodes` for cordons and
  versions, and `helm3 list -A`. If the file and the cluster disagree,
  trust the cluster, append a comment describing the mismatch and stop
  for the operator.

Create the file once:

```bash
umask 077
mkdir -p ~/microk8s-upgrade
H=~/microk8s-upgrade/handoff.env
cat >> "$H" <<EOF
# $(date -Is) session start
owner=${AGENT_NAME:?set AGENT_NAME}
mini=ubuntu-mini.koeppster.lan
ctl=ubuntu-mini.koeppster.lan
repo=projects/kubernetes-sandbox
ownership=
backup_host=ubuntu-slave1.koeppster.lan
backup_copy_dir=microk8s-backup
EOF
```

`repo` is relative to the home directory on ubuntu-mini. `backup_copy_dir`
is relative to the home directory on `backup_host`. It holds the second
copy of each dqlite backup, outside the NFS exports. The keys added
later are `backup_dir`, `cm_version`, `eg_version`, `crds`, `ownership`,
`pass`, `channel`, `rev`, `node` and `completed`.

## 1. Prepare once

1. Finish active workflows and pause deployments. Run the checks below and
   the HTTP probes in step 4 to establish what works today.

   ```bash
   H=~/microk8s-upgrade/handoff.env; source "$H"
   ssh "$ctl" microk8s status
   ssh "$ctl" microk8s kubectl get nodes -o wide
   ssh "$ctl" microk8s kubectl get pods -A -o wide
   ssh "$ctl" microk8s kubectl get gateway,certificate,pvc -A
   ssh "$mini" "cd $repo && ./bin/shutdown-nfs-workloads.sh --dry-run"
   ```

   Expect four Ready nodes, three healthy dqlite voters, bound app PVCs and
   working NFS. Leave NFS running. The empty boxmcp backend is a known issue.
2. Hold snap auto-refresh on every node for the whole session. The refresh
   timer runs around the clock, so without a hold snapd can install a new
   patch on a node that has not been drained. A hold blocks only automatic
   refreshes. An explicit `snap refresh microk8s --channel=…` still works.
   The same loop checks snap retention. Rollback needs the previous
   revision kept, so do not lower `refresh.retain`.

   ```bash
   H=~/microk8s-upgrade/handoff.env; source "$H"
   for h in ubuntu-slave2 ubuntu-master2 ubuntu-mini ubuntu-slave1; do
     ssh "$h.koeppster.lan" 'hostname -f && sudo -n snap refresh --hold microk8s &&
       { sudo -n snap get system refresh.retain 2>/dev/null || echo "refresh.retain: default"; }'
   done
   echo "# $(date -Is) auto-refresh held on all nodes" >> "$H"
   ```

3. Back up dqlite on ubuntu-mini (a voter) and copy it to ubuntu-slave1,
   so losing ubuntu-mini does not also lose the backup. The archive
   contains every cluster Secret, so both copies stay in private
   directories readable only by the operator account.
   Stop if any command fails. Check for a recent usable snapshot
   or backup of the NFS data and databases you care about. Save any
   irreplaceable registry images from ubuntu-mini. Skip backing up
   rebuildable demo artifacts.

   ```bash
   set -o pipefail
   H=~/microk8s-upgrade/handoff.env; source "$H"
   backup_dir=$(ssh "$mini" 'umask 077 && d=$(mktemp -d "$HOME/microk8s-backup.XXXXXXXX") &&
     microk8s dbctl backup -o "$d/dqlite-1.33.tar.gz" &&
     tar -tzf "$d/dqlite-1.33.tar.gz" >/dev/null && echo "$d"')
   : "${backup_dir:?Backup failed}"
   echo "backup_dir=$backup_dir" >> "$H"
   : "${backup_host:?backup_host missing from handoff file}"
   ssh "$backup_host" "umask 077 && mkdir -p $backup_copy_dir && chmod 700 $backup_copy_dir"
   scp "$mini:$backup_dir/dqlite-1.33.tar.gz" "$backup_host:$backup_copy_dir/"
   echo "# $(date -Is) dqlite backup 1.33 taken and copied to $backup_host" >> "$H"
   ```

   `backup_dir` is a path on ubuntu-mini. This checks archive readability
   only. A full restore rehearsal is optional for this sandbox. The repo's
   etcd backup helper misses dqlite, and
   [dbctl](https://canonical.com/microk8s/docs/command-reference#microk8s-dbctl)
   excludes volume data. A dqlite backup only matches the version it was
   taken on, which is why step 4 takes a new one after each pass.
4. On each host check `snap list microk8s`, `df -h` and
   `stat -fc %T /sys/fs/cgroup` (expect cgroup2fs before B). Confirm
   `microk8s ctr images ls | grep -E 'awsdns|awsecr'` shows both local
   images. If missing, use the matching `infrastruture/scripts/build-import-awsdns.sh`
   or `infrastruture/scripts/build-import-awsecr.sh` from the build host.
   They use pull policy Never. Check for any active KWASM users before B
   with `ssh "$ctl" microk8s kubectl get pods -A -o custom-columns=NAME:.metadata.name,RUNTIME:.spec.runtimeClassName`.
   If unused, leave the handlers alone unless containerd fails to start.

## 2. Upgrade controllers in two rounds

Run **round 1 now**, then return for **round 2 only after all four nodes
pass A**. Use the latest stable patch in each listed minor, one minor at
a time, left to right. Finish cert-manager first, then Envoy. Keep the
existing Helm releases. Do not rerun infrastructure setup. All Helm and
kubectl commands here run on ubuntu-mini, with every node up.

| When | cert-manager (starts at 1.17.1) | Envoy Gateway (starts at 1.5.0) |
| --- | --- | --- |
| 1. Before A, on 1.33 | 1.18 → 1.19 → 1.20 → 1.21 | 1.6 → 1.7 → 1.8 → 1.9 |
| 2. After A, before B, on 1.34 | 1.22 | 1.10 with Gateway API 1.6.1 |

The first pair covers Kubernetes 1.33–1.36. The second pair supports
1.34–1.37 and needs 1.34 at minimum. Check the
[Envoy matrix](https://gateway.envoyproxy.io/news/releases/matrix/) and
[cert-manager matrix](https://cert-manager.io/docs/releases/) and read each
minor's migration notes. Stop on a failed command before changing anything else.

### cert-manager

The live release owns its CRDs with `crds.enabled=true`, its only
user-supplied value. Follow the
[Helm upgrade guide](https://cert-manager.io/docs/installation/upgrade/).
Repeat the example for each minor in the current round. Resolve the stable
patch once, record it and upgrade to that exact version. The cluster's Helm
(3.17.2) supports `--reset-then-reuse-values`.

```bash
set -o pipefail
H=~/microk8s-upgrade/handoff.env; source "$H"
cm_minor=1.18
cm_chart=oci://quay.io/jetstack/charts/cert-manager
cm_version=$(ssh "$mini" microk8s helm3 show chart "$cm_chart" --version "$cm_minor.x" | awk '/^version:/{print $2}')
: "${cm_version:?Chart lookup failed}"
echo "cm_version=$cm_version" >> "$H"
ssh "$mini" microk8s helm3 upgrade cert-manager "$cm_chart" -n cert-manager \
  --version "$cm_version" --reset-then-reuse-values --set crds.enabled=true \
  --wait --timeout 5m
ssh "$mini" microk8s kubectl -n cert-manager get deploy
ssh "$mini" microk8s kubectl -n infrastructure get certificate johnkoepp-com-tls
echo "# $(date -Is) cert-manager $cm_version done" >> "$H"
```

Require ready controller, webhook and cainjector replicas and a Ready
certificate. At the end of each round run `cmctl check api` if available
or server-side dry-run a test Certificate through admission. Check renewal
time. Avoid forcing production ACME renewal during the upgrade. In 1.18 the
default `privateKey.rotationPolicy` changes to `Always`, so the next renewal
creates a new private key. That is expected unless something pins the
current key.

### Envoy Gateway

The live Gateway API CRDs use the experimental channel. Helm installed
them initially, but the eg release manifest contains no CRDs. Upgrade both sets of CRDs first using the matching
[CRD chart](https://gateway.envoyproxy.io/v1.10/install/install-helm/).
Repeat for each Envoy minor in the current round. Use the same exact tag
for both charts. Review server dry-run errors before the live apply. The
rendered CRDs are saved in `backup_dir` on ubuntu-mini.

```bash
set -o pipefail
H=~/microk8s-upgrade/handoff.env; source "$H"
: "${backup_dir:?backup_dir missing from handoff file}"
eg_minor=1.6
eg_chart=oci://docker.io/envoyproxy/gateway-helm
eg_version=$(ssh "$mini" microk8s helm3 show chart "$eg_chart" --version "$eg_minor.x" | awk '/^version:/{print $2}')
: "${eg_version:?Chart lookup failed}"
crds=$backup_dir/eg-$eg_version.yaml
printf 'eg_version=%s\ncrds=%s\n' "$eg_version" "$crds" >> "$H"
ssh "$mini" "microk8s helm3 template eg oci://docker.io/envoyproxy/gateway-crds-helm \
  --version $eg_version --set crds.gatewayAPI.enabled=true \
  --set crds.gatewayAPI.channel=experimental --set crds.envoyGateway.enabled=true \
  > $crds"
ssh "$mini" microk8s kubectl apply --server-side --dry-run=server -f "$crds"
```

For the first hop (1.6.7), the plain dry run reported field conflicts
with Helm. The scoped dry run below passed for all 20 CRDs. Review the
file and conflicts first. Only take ownership for the expected Helm fields
on these Gateway API and Envoy CRDs. Stop for other managers or unexpected
changes. Leave `ownership` empty on later hops when the plain dry run passes.

```bash
H=~/microk8s-upgrade/handoff.env; source "$H"
# First hop only, after reviewing the Helm conflicts:
# echo "ownership=--force-conflicts" >> "$H"; source "$H"
# $ownership is unquoted on purpose so an empty value adds no argument.
ssh "$mini" microk8s kubectl apply --server-side $ownership --dry-run=server -f "$crds"
```

Continue only after the selected dry run succeeds. The block clears
`ownership` after the live apply so a later hop never inherits it.

```bash
H=~/microk8s-upgrade/handoff.env; source "$H"
ssh "$mini" microk8s kubectl apply --server-side $ownership -f "$crds"
echo "ownership=" >> "$H"
ssh "$mini" microk8s helm3 upgrade eg oci://docker.io/envoyproxy/gateway-helm \
  -n envoy-gateway-system --version "$eg_version" --skip-crds \
  --set crds.enabled=false --wait --timeout 5m
ssh "$mini" microk8s kubectl get gateway,httproute -A
echo "# $(date -Is) envoy gateway $eg_version done" >> "$H"
```

The eg release has no user-supplied values, so this upgrade loses no
settings. Recheck with `helm3 get values eg -n envoy-gateway-system` if
the release has been changed since December 21.

If the dry run reports obsolete stored versions or unexpected conflicts,
stop and follow the [Gateway API migration notes](https://gateway-api.sigs.k8s.io/guides/getting-started/).
Check affected objects again before migrating. BackendTLSPolicy and TLSRoute
were empty at preflight. Do not delete CRDs.
Helm rollback alone cannot undo a CRD migration.

Require both gateways Programmed, routes accepted and the HTTP probes in
step 4 passing before the next minor. After round 1 start A. After round 2
start B. Record final versions with `ssh "$mini" microk8s helm3 list -A`.

## 3. Upgrade one node at a time

For each pass use **ubuntu-slave2 → ubuntu-master2 → ubuntu-mini →
ubuntu-slave1**. The first three are control-plane voters. Kubelite on
ubuntu-slave1 has `--start-control-plane=false`, so refresh it last.
Keep two voters available throughout. Leave the NFS hosts
ubuntu-master2 and ubuntu-slave1 up and avoid simultaneous OS maintenance.

Start each pass by recording it. Leave `rev` empty until the first node
lands on a revision. The example starts with A.

```bash
H=~/microk8s-upgrade/handoff.env; source "$H"
ssh "$mini" snap info microk8s | grep -E '^ +1\.3[4-7]/stable'
printf 'pass=A\nchannel=1.34/stable\nrev=\n' >> "$H"
echo "# $(date -Is) pass A start" >> "$H"
```

1. Choose the node and the control-plane host. Use ubuntu-mini as `ctl`
   except on ubuntu-mini's turn, when `ctl` is ubuntu-slave2. Check the
   node's local data before draining. Before ubuntu-mini's turn, also list
   pods that pull from the hostpath registry. The registry stays Pending
   while mini is cordoned. Any pod moved off mini whose `localhost:32000`
   image isn't already cached on its new node will be in ImagePullBackOff
   until mini returns.

   ```bash
   H=~/microk8s-upgrade/handoff.env; source "$H"
   node=ubuntu-slave2.koeppster.lan
   ctl=ubuntu-mini.koeppster.lan   # ubuntu-slave2.koeppster.lan when node is ubuntu-mini
   printf 'node=%s\nctl=%s\n' "$node" "$ctl" >> "$H"
   ssh "$ctl" microk8s kubectl get pods -A -o wide --field-selector=spec.nodeName="$node"
   # Before ubuntu-mini's turn only:
   # ssh "$ctl" "microk8s kubectl get pods -A -o 'custom-columns=NODE:.spec.nodeName,NS:.metadata.namespace,POD:.metadata.name,IMAGES:.spec.containers[*].image'" | grep -E 'IMAGES|localhost:32000'
   ssh "$ctl" microk8s kubectl drain "$node" --ignore-daemonsets --timeout=10m
   echo "# $(date -Is) $pass $node drained" >> "$H"
   ```

   If blocked by disposable emptyDir volumes, rerun with
   `--delete-emptydir-data` after checking their mounts. Loki mounts an
   emptyDir at /var/loki and its PVC at /loki-data. Confirm the active
   data and WAL paths still use the PVC. Wait out active Jobs and respect
   disruption budgets. Proceed only after the drain succeeds.
2. Refresh the drained node over SSH. Every node in a pass must land on the
   same revision. The first node records the revision it gets, and later
   nodes must match it. A mismatch means the store changed mid-pass. Stop
   and decide whether to bring the earlier nodes up to the new revision.

   ```bash
   set -o pipefail
   H=~/microk8s-upgrade/handoff.env; source "$H"
   ssh "$node" hostname -f
   ssh "$node" sudo -n snap refresh microk8s --channel="$channel"
   got=$(ssh "$node" snap list microk8s | awk 'NR==2{print $3}')
   echo "# $(date -Is) $pass $node refreshed to $got" >> "$H"
   if [ -z "$rev" ]; then echo "rev=$got" >> "$H"
   elif [ "$got" != "$rev" ]; then echo "Revision mismatch: $got vs $rev"; exit 1; fi
   ssh "$node" timeout 600 microk8s status --wait-ready
   ```

3. Back on `$ctl`, confirm the expected new version,
   Ready status, working API and recovered voter membership before
   uncordoning. Stop on any failure.

   ```bash
   H=~/microk8s-upgrade/handoff.env; source "$H"
   ssh "$ctl" microk8s kubectl wait --for=condition=Ready "node/$node" --timeout=10m
   ssh "$ctl" microk8s kubectl get node "$node" -o wide
   ssh "$ctl" microk8s kubectl get --raw=/readyz
   ssh "$ctl" microk8s status
   ```

   ```bash
   H=~/microk8s-upgrade/handoff.env; source "$H"
   ssh "$ctl" microk8s kubectl uncordon "$node"
   ssh "$ctl" microk8s kubectl get pods -A -o wide
   echo "# $(date -Is) $pass $node uncordoned" >> "$H"
   ```

   Check that Calico, CSI and MetalLB recover on the node and that moved
   pods start. Allow normal rollout delays. Check the registry when mini
   returns. Continue to the next node once healthy.

## 4. Smoke-test and back up once per minor

Confirm all four nodes report the pass revision, then run the probes from
ubuntu-mini.

```bash
H=~/microk8s-upgrade/handoff.env; source "$H"
for h in ubuntu-slave2 ubuntu-master2 ubuntu-mini ubuntu-slave1; do
  ssh "$h.koeppster.lan" snap list microk8s | awk -v h="$h" -v r="$rev" 'NR==2{print h, $2, $3, ($3==r ? "ok" : "MISMATCH")}'
done
ssh "$mini" microk8s kubectl get nodes -o wide
ssh "$mini" microk8s kubectl get deploy,sts,ds -A
ssh "$mini" microk8s kubectl get gateway,certificate,pvc -A
ssh "$mini" "microk8s kubectl get ds calico-node -n kube-system -o jsonpath='{.spec.template.spec.containers[0].image}'; echo"
ssh "$mini" dig +short @192.168.1.245 httpbin.k8s.koeppster.lan
ssh "$mini" curl -fsS --max-time 10 http://httpbin.k8s.koeppster.lan/get
ssh "$mini" curl -sSI --max-time 10 http://httpbin.johnkoepp.com/get
ssh "$mini" curl -fsS --max-time 10 --resolve httpbin.johnkoepp.com:443:192.168.1.246 https://httpbin.johnkoepp.com/get
```

Expect four Ready nodes on the new minor, normal replica counts, LAN .244,
HTTP 301 and successful GETs with valid public TLS. Open a saved n8n workflow
to check database access. Then take a new dqlite backup for this version
and record the completed pass:

```bash
H=~/microk8s-upgrade/handoff.env; source "$H"
ssh "$mini" "microk8s dbctl backup -o $backup_dir/dqlite-$pass.tar.gz && tar -tzf $backup_dir/dqlite-$pass.tar.gz >/dev/null"
scp "$mini:$backup_dir/dqlite-$pass.tar.gz" "$backup_host:$backup_copy_dir/"
printf 'completed=%s\n# %s pass %s complete, backup taken\n' "$pass" "$(date -Is)" "$pass" >> "$H"
```

After A, return to step 2 for round 2. After B and C, continue to the next pass if healthy.

**Before C**, check the Calico image recorded above against
[Calico's supported Kubernetes versions](https://docs.tigera.io/calico/latest/getting-started/kubernetes/requirements)
for 1.36 and 1.37. Note whether the snap refreshes updated Calico or left
it at 3.29.3. If the installed Calico does not support 1.37, stop after C
and upgrade Calico as separate work before D.
Before D check that custom kubelet configuration won't reintroduce the
removed `--containerd` flag. The snap removes it from default arguments.

**After D**, check the public URL externally, Keycloak login, fresh Alloy
logs in Loki, registry pulls and AWS DNS/ECR job results. If a fresh ECR
test is needed, run `ssh "$mini" "cd $repo && ./infrastruture/scripts/run-secrets-job.sh"`
once and check the Job and labeled namespaces. Confirm all hosts track
1.37/stable and update the [inventory](component_inventory.md).

Decide the snap hold before closing the session. Keeping
`snap refresh --hold microk8s` and applying patches with this rolling
procedure avoids unplanned patch refreshes on undrained HA nodes.
`sudo snap refresh --unhold microk8s` on every node restores automatic
refreshes. Record the decision in the handoff file. Resume demos.

## If something breaks

- **Stop the rollout** for lost quorum, a node that fails to return, broken
  networking, failed storage mounts, database errors or a blocked admission
  webhook. If only the drain failed, uncordon the healthy unchanged host.
  Otherwise keep it cordoned and leave the other nodes alone. Append what
  happened to the handoff file before doing anything else.
- Check `snap changes`, `microk8s kubectl get events -A --sort-by=.lastTimestamp`
  and `sudo journalctl -u snap.microk8s.daemon-kubelite -u snap.microk8s.daemon-containerd -n 100`
  on the affected node over SSH.
  For B/C inspect containerd templates and KWASM overrides. For D check
  kubelet flags. Fix the affected host and repeat step 3, item 3.
- **Rollback for one node.** If the node just refreshed will not recover
  and no other voter has moved to the new minor yet, run
  `ssh "$node" sudo -n snap revert microk8s` to return it to the previous
  revision, then repeat step 3, item 3. Once a second voter is on the new
  minor, do not revert. Fix forward instead. Avoid a blind downgrade or
  restoring one voter into a live quorum. The per-pass dqlite backups are
  for whole-cluster recovery only.
- A broken optional demo, stale logs or an existing boxmcp error can wait.
  Record the issue and continue if core services and persistent data are healthy.

## Optional follow-up

- Review Calico and MetalLB separately. Preserve address pools, wired
  advertisements and speaker security patches. Avoid replaying infrastructure
  setup or disabling working add-ons. Modernize the AWS images' old kubectl
  client and pin mutable application images as follow-up work.
