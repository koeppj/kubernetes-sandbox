# MicroK8S setups for Koeppster's Lab

## Overview

This project memorializes the setups performed to create my [MicroK8s](https://microk8s.io/) environment.  It can used create/recreate the environment at will and as a model or other learnig, prototype and personal developent environments.

## Deployment and maintenance prerequisites

See the [dependency inventory](docs/dependencies.md) for OS package/tool mappings,
requirements for each stack and maintenance script, container-provided utilities,
and read-only prerequisite checks. Start with Bash/GNU utilities, MicroK8s, and
`envsubst` (`gettext-base`); infrastructure also needs both MicroK8s Helm wrappers,
Docker, and `curl`. Jenkins deployment additionally calls the AWS CLI locally.

Local cluster backup/restore needs `sudo`, systemd, `tar`, and `gzip`, plus the
specific MicroK8s service layout described in the inventory. NFS workload
shutdown/restore needs Bash 4+ and the saved replica-state file for restoration.

## TO-DO list

- [ ] Update [Notes on Use](#notes-on-use) section.
- [ ] Update [AWS Account Permissions](#aws-account-permissions) section.
- [x] Update [Infrastructure README](/README.md) to include [SpinKube](https://www.spinkube.dev/) install
- [x] Update for using k8s_gateway


## Documentation

See [docs/](docs/README.md) for the architecture overview, live component inventory, and dependencies. The `update-stack-docs` project skill (`/update-stack-docs`) refreshes them from the cluster.

## Items Included

- [Multus](https://github.com/k8snetworkplumbingwg/multus-cni) plug-in for multiple network support (for stuff like macvlans); currently disabled.
- [Envoy Gateway](https://gateway.envoyproxy.io/) used to provide [Gateway API Support](https://kubernetes.io/docs/concepts/services-networking/gateway/).
- AWS Secrets
- AWS ECR Token Refesh Job Setup to support pulling images from an [AWS Elastic Container Registry](https://aws.amazon.com/ecr/)
- TLS Certificate Generation using [cert-manager](https://microk8s.io/docs/addon-cert-manager) and [Let's Encrypt](https://letsencrypt.org/)
- Automatic creaation of [AWS Route53](https://aws.amazon.com/route53/) A Records base on [Certificate](https://cert-manager.io/v1.8-docs/reference/api-docs/#cert-manager.io/v1.Certificate) resoures.
- NFS based [StorageClass](https://kubernetes.io/docs/concepts/storage/storage-classes/) 
- [SpinKube](https://www.spinkube.dev/) for WebAssembly runtime support (KWasm is installed; the Spin operator is not deployed).
- [k8s_gateway](https://github.com/k8s-gateway/k8s_gateway) for providing DNS Service for externally exposed [Gateway](https://gateway-api.sigs.k8s.io/) routes.
- [n8n Community Edition](https://docs.n8n.io/) as an optional install.
- [Grafana+Loki](https://grafana.com/docs/loki/latest/) as an optional install.

## Notes on use

### Automated TLS Certificate Generation

Notes:
- Two ClusterIssuers created.  Use cert-issuer-prod for production and cert-issuer-state for test.

### Automated Refresh of AWS ECR Access Tokens.

Notes
- Scoped to namespaces with the label `koeppster.net/aws_enabled=true`.
- Run an immediate refresh with `./infrastruture/scripts/run-secrets-job.sh`; the script waits for completion and reports the updater logs.

### Automated Generation of AWS Route33 A Records

Creates A records for Certificate and HTTPRoute resources.
- Scoped to resources with the label `koeppster.net/aws_status=waiting`
- Will use FQDN in label `koeppster.net/aws_common_name` when creating A record.

### Using k8s_gateway to connect to local lab DNS server

### NFS server maintenance

Prerequisites: Bash 4+, `microk8s kubectl`, the GNU utilities listed under
[maintenance host tools](docs/dependencies.md#maintenance-host-tools), cluster-wide
workload/storage read permissions, scale permissions, and a writable state-file
location. Restore requires the state file produced by shutdown.

Before restarting or patching the backing NFS server, stop every running
Deployment and StatefulSet that mounts an NFS-backed PVC:

```bash
./bin/shutdown-nfs-workloads.sh --dry-run
./bin/shutdown-nfs-workloads.sh
```

The shutdown script discovers StorageClasses whose provisioner contains `nfs`,
finds the live workloads that use PVCs from those classes, and saves each
workload's current replica count in `bin/.nfs-workload-replicas.tsv`. It scales
Deployments down first and waits for them to terminate before scaling down
StatefulSets, so application processes stop before data services such as
Postgres. Do not begin NFS maintenance unless the script completes successfully.

After the NFS server is available again, restore the saved replica counts:

```bash
./bin/restore-nfs-workloads.sh --dry-run
./bin/restore-nfs-workloads.sh
```

The restore script starts and waits for StatefulSets before starting
Deployments. It removes the replica state file only after every workload is
successfully restored. Both scripts accept `--state-file PATH` and
`--timeout DURATION`; their help output documents the corresponding
environment-variable overrides.

The scripts intentionally cover Deployments and StatefulSets. Confirm that no
one-off Job or unmanaged Pod is using an NFS-backed PVC before taking the NFS
server offline.

When adding a stack or changing a workload, PVC, NFS StorageClass, or Helm
values, deploy the change and rerun the shutdown dry run. Keep both scripts and
this maintenance procedure updated if the new workload pattern is not detected.

### Gateaways created

Two general purpose HTTP/s gateways creeated.
- johnkoepp-com-gateway - For use with public facing services.
- koeppster-lan-gateway - For use with lan faceing servies.

## Assumptions and Requirements

- Developed and tested on [Ubuntu 23.10.1 (Mantic Minitaur)](https://aws.amazon.com/ecr/) Server.
- An NFS Server should be exposed and acessible.  See [create-storage-class.yaml](./infrastruture/create-storage-class.yaml) for details.
- I have a private [Amazon Web Services](https://aws.amazon.com/) account, making use of both [AWS Elastic Container Registry](https://aws.amazon.com/ecr/) and [AWS Route53](https://aws.amazon.com/route53//)

### AWS Account Permissions

Whatever AWS account is used to access AWS should have the following policies attached.
