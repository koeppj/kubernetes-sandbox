# Planning note: upgrade hosts to Ubuntu 26.04.1 LTS

Reviewed 2026-12-27 (read-only; nothing tried on 26.04). No outright blocker found.
All four nodes run 24.04.5, kernel 6.8, cgroup v2 and MicroK8s 1.37.4, and are offered 26.04.1.

## Main risks
- **NFS quorum:** taking ubuntu-master2 or ubuntu-slave1 offline, even the standby, stops all NFS (`two_node: 0`, `no-quorum-policy=stop`). Upgrade both in one full application outage. No NFS handoff: it would not shorten the outage.
- **MicroK8s quorum:** ubuntu-mini, ubuntu-master2 and ubuntu-slave2 are the three datastore voters, with no standby. Upgrade one at a time, and only continue when all three are healthy.
- **Pacemaker 2.1.6 to 3.0.1:** keep the cluster stopped on both hosts until both are upgraded, so versions never mix. The current configuration passes `crm_verify`.

## Prerequisites
- Back up the datastore with `microk8s dbctl backup`. Do not run `bin/backup-cluster.sh`: it targets etcd, not dqlite, and would start the unused etcd service. Back up application data separately.
- Save the Pacemaker configuration (`pcs cluster cib <file>`) and `/etc/corosync/corosync.conf`.

## Order
1. Complete the prerequisites.
2. Boot a 26.04 live USB on ubuntu-slave1 (old Sempron CPU; support unconfirmed). This stops NFS, so do it in a short outage of its own.
3. Upgrade ubuntu-slave2 as the test node.
4. Upgrade ubuntu-mini (agent sessions drop; local registry is down).
5. Upgrade the NFS pair in one outage:
   1. Run `bin/shutdown-nfs-workloads.sh`, and confirm no Jobs or unmanaged Pods are using NFS.
   2. Stop Pacemaker and Corosync on both hosts and disable their autostart.
   3. Upgrade ubuntu-slave1. Check that it boots, the DRBD module loads and the cluster is still stopped.
   4. Upgrade ubuntu-master2 and make the same checks. If ubuntu-slave1 failed, stop here and leave ubuntu-master2 on 24.04.
   5. Start the cluster on both hosts. Check two-vote quorum, all four DRBD resources UpToDate, the mounts, exports and VIP on ubuntu-master2, then re-enable autostart.
   6. Run `bin/restore-nfs-workloads.sh`.

## Check after each node
- Pod networking (Calico 3.29.3 not confirmed on kernel 7.0). Repeat after more than 24 hours by starting a new pod on the node: the last MicroK8s upgrade broke this a day later.
- `nfs-server` still disabled or masked on the NFS pair.
- Repo scripts under `sudo-rs` and Rust coreutils.
- PostgreSQL performance ([reported kernel 7.0 regression without huge pages](https://computingforgeeks.com/ubuntu-2604-lts-features/)).
- Third-party repositories re-enabled for 26.04.
