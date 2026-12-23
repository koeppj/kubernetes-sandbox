# n8n upgrade plan

> **Status:** the live deployment runs n8n 2.48.7 (checked 2026-12-23). The text below is the pre-upgrade plan; this note does not confirm that each of its tests was run.

Reviewed 2026-11-21. This is a demo and development deployment.

## Target

Upgrade n8n from **2.37.10** to **2.48.7 or a newer verified stable release**. The current image is pinned by digest in both the Deployment and Dockerfile. Its Node.js runtime is 26.5.1; [Node 26.13.1](https://nodejs.org/en/blog/vulnerability/november-2026-security-releases) contains the November security fixes. The [n8n release](https://github.com/n8n-io/n8n/releases/tag/n8n%402.48.7) alone does not establish the Node version bundled in its image.

## Steps

1. Review n8n release notes and breaking changes between the current and candidate versions, especially workflow nodes, task execution, environment variables, and database migrations. Verify the candidate image exists for the cluster architecture, inspect its Node version, and resolve its digest. Prefer Node 26.13.1 or later, or a supported runtime with the relevant fixes; if the image is older, identify a vendor update or a compatible rebuild.
2. Change the image and digest in `manifests/n8n-deployment.yaml` and `Dockerfile` together. Check the Jenkins build configuration for any additional image references. Keep PostgreSQL 17 and the current encryption key unchanged during this application update.
3. Run `./n8n/scripts/deploy-n8n.sh`; it validates existing claims, applies the manifests and waits for the database and deployments. Check the rollout and logs:

   ```sh
   microk8s kubectl -n n8n rollout status deployment/n8n
   microk8s kubectl -n n8n logs deployment/n8n --tail=100
   microk8s kubectl -n n8n exec deploy/n8n -- node --version
   microk8s kubectl -n n8n exec deploy/n8n -- n8n --version
   ```

4. Open the editor and run a representative workflow, a webhook, a credential-dependent integration, and the Box MCP integration if used. Confirm scheduled workflows resume and the database migration completed without errors.

The Box MCP image is independently pinned; inventory its runtime and update it separately if affected. PostgreSQL patch updates are separate from the n8n runtime change.
