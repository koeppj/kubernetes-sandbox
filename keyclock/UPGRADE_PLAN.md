# Keycloak upgrade plan

> **Status:** the live deployment runs Keycloak 26.8.2 with `-XX:-UseBASE64Intrinsics` (checked 2026-12-23). The text below is the pre-upgrade plan; this note does not confirm that each of its tests was run.

Reviewed 2026-11-21. This is a demo and development deployment; the directory name `keyclock` is intentional.

## Target and Java exposure

Upgrade **26.7.3** to **26.8.2 or a newer verified release**, including the [26.8.2 security fixes](https://www.keycloak.org/2026/11/keycloak-2682-released). Review the [upgrade guide](https://www.keycloak.org/docs/latest/upgrading/), including changes to preview features and database migration.

The live JVM is OpenJDK 21.0.12.1. For [CVE-2026-114938](https://www.keycloak.org/2026/11/java4shell-vulnerability-cve-2026-114938), the current node does not expose `avx512vbmi` and the live JVM reports `UseAVX=2`. Two other nodes also lacked the feature; `ubuntu-mini` could not be checked. Some 26.8.2 images also contain affected Java, so check the exact image and vendor guidance rather than assuming the application upgrade fixes Java.

## Steps

1. Check `avx512vbmi` on `ubuntu-mini` and any new eligible nodes. Add `-XX:-UseBASE64Intrinsics` to the existing `JAVA_OPTS_APPEND` in `manifests/keycloak-deployment.yaml`, preserving `-Xms256m -Xmx750m`. Retain it until the runtime vendor confirms a fixed build.
2. Select an available 26.8.2 or later image, confirm its architecture and bundled Java, and pin its version and digest in the Deployment. Check the current advisory for a vendor-confirmed Java fix. If no suitable updated image is available, deploy the interim flag with the existing image first.
3. Run `./keyclock/scripts/deploy.sh`, then verify the rollout, Java version and effective JVM flag:

   ```sh
   microk8s kubectl -n keycloak rollout status deployment/keycloak
   microk8s kubectl -n keycloak exec deploy/keycloak -c keycloak -- java -version
   microk8s kubectl -n keycloak exec deploy/keycloak -c keycloak -- jcmd 1 VM.flags -all | grep -F UseBASE64Intrinsics
   ```

   The last command should report `UseBASE64Intrinsics = false`. Inspect logs for migration or startup errors.
4. Test the public login, admin console, realm and token issuance, and MeshCentral OIDC login. Confirm PostgreSQL remains healthy. Address PostgreSQL and the untagged `alpine/psql` init image as separate updates.
