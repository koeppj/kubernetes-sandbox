# MeshCentral upgrade plan

> **Status (2026-12-25):** the live deployment runs MeshCentral 1.3.3-slim with Node.js v24.22.1. The rollout preserved the existing PVC. From inside the cluster, the HTTPS route returned 200 and the HTTP route redirected to HTTPS. The historical plan below also calls for interactive Keycloak and agent checks, which are pending.

Reviewed 2026-11-21. This is a demo and development deployment.

## Target and priority

Upgrade the live **1.2.5** server to **1.3.1 or a newer verified release** urgently. Upstream reports active attacks and calls 1.3.1 a security update: [release notes](https://github.com/Ylianst/MeshCentral/releases/tag/1.3.1). The deployment uses `latest-slim` with `IfNotPresent`, so a restart can reuse the old cached image. The running image has Node.js 24.18.1, older than the [24.22.3 security release](https://nodejs.org/en/blog/vulnerability/november-2026-security-releases).

## Steps

1. Check upstream release notes and the container registry for an actual versioned image tag and digest containing at least 1.3.1. Inspect that exact candidate image's MeshCentral and Node versions; prefer Node 24.22.3 or newer on the 24.x line, or a supported line with the November fixes. If the published image lacks a patched runtime, choose a verified rebuilt image before calling the runtime issue resolved.
2. Set `MESH_IMAGE` in the local `.env` to the verified versioned image and digest. Update `.env.sample` to an appropriate non-secret example. Check the image supports the current architecture and configuration.
3. Deploy using `./meshcentral/scripts/deploy.sh`. The script preserves the existing claim and creates the configuration Secret from the local file.
4. Run `./meshcentral/scripts/check-deploy.sh` and `microk8s kubectl -n meshcentral rollout status deployment/meshcentral`. Confirm the running package and runtime:

   ```sh
   microk8s kubectl -n meshcentral exec deploy/meshcentral -- node -p 'require("/opt/meshcentral/meshcentral/package.json").version'
   microk8s kubectl -n meshcentral exec deploy/meshcentral -- node --version
   ```

5. Test the public route, Keycloak login, a connected agent, and a remote session. Review startup logs and agent update behavior. If evidence suggests prior compromise, investigate server and managed device activity separately.
