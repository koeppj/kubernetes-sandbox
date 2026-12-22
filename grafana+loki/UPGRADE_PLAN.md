# Grafana and Loki upgrade plan

Reviewed 2026-11-21. This is a demo and development deployment.

## Execution status

Executed 2026-11-21 via `scripts/deploy.sh`: Grafana chart 14.5.0 (Grafana 13.3.1, `grafana-community/grafana`), Loki chart 21.4.3 (Loki 3.7.10, `grafana-community/loki`, replacing the `loki-stack` release), Alloy chart 1.16.0 (replacing Promtail). Existing logs were retained: the old `boltdb-shipper`/v11 schema entry is kept and a `tsdb`/v13 entry starts 2026-11-23; structured metadata stays disabled until v11 ages out. Retention was later set to 1 year (8760h) for all logs. Box collector compatibility testing was skipped by request. The Loki index backup was deleted after verification; a Grafana DB copy remains at `grafana-pv-claim:/grafana.db.pre-13-20261121`. The Loki PVC is mounted at `/loki-data` with `subPath: loki`.

## Current versions and targets (before upgrade)

- Grafana runs **12.1.1**, installed with chart **9.4.5**. The 12.1 line is [out of support](https://grafana.com/docs/grafana/latest/upgrade-guide/when-to-upgrade/). The community chart **14.5.0** packages Grafana **13.3.1**; review [Grafana 13 upgrade changes](https://grafana.com/docs/grafana/latest/whatsnew/whats-new-in-v13/whats-new-in-v13-3/).
- The `loki-stack` chart is **2.10.2**, but the live Loki image is **2.6.1**, despite Helm reporting app version 2.9.3. The chart is [deprecated](https://github.com/grafana/helm-charts/blob/main/charts/loki-stack/Chart.yaml). Loki **3.7.10** and community Loki chart **21.4.3** were available during review.
- Promtail **2.9.3** is [end of life](https://grafana.com/docs/loki/latest/send-data/promtail/). Plan to replace it with Grafana Alloy or another supported collector.

## Grafana

1. Review chart values and release changes from 12.1 to 13.3, especially authentication, plugins, dashboards and provisioning. Check the actual community chart version and app version again before deployment. The chart repository has [moved](https://github.com/grafana/helm-charts/blob/main/charts/grafana/README.md).
2. Update the repository URL and Grafana chart version in `scripts/deploy.sh`; reconcile `values/grafana-values.yaml` with the target chart and retain the existing Grafana PVC and service/route behavior. Render and inspect the target chart before deploying.
3. Run `./grafana+loki/scripts/deploy.sh` after checking its Loki invocation remains appropriate for this phase. Check the Grafana rollout, logs, login, dashboards, Loki data source and public/LAN routes.

## Loki and log collection

1. Inspect the **live rendered Loki configuration and storage schema**, not just `values/loki-values.yaml`; the current image and chart metadata differ. Decide whether existing demo logs need to be retained. If retaining them, follow the [Loki 2.x](https://grafana.com/docs/loki/latest/setup/upgrade/upgrade-2.x/) and [Loki 3 upgrade guides](https://grafana.com/docs/loki/latest/setup/upgrade/), preserving old schema entries and introducing future-dated schema entries as required. Loki 3 structured metadata requires TSDB and schema v13. Verify the candidate configuration with the target Loki binary.
2. Plan the move from `loki-stack` to the community Loki chart as a chart migration, including release ownership, StatefulSet/PVC names, filesystem paths, service name and values. Render the chart and inspect resource changes before applying. Use the current filesystem/NFS storage only after validating compatibility with the target configuration.
3. Configure Alloy to collect the same pod logs and labels, using the [Promtail migration guide](https://grafana.com/docs/grafana-cloud/send-data/alloy/set-up/migrate/from-promtail/). Update the component deploy script and local values to manage the chosen charts and collector.
4. Deploy through the updated component script. Check Loki readiness, historical queries if retained, new pod logs in Grafana, and Box collector delivery. Confirm that the Grafana data source and Loki HTTPRoute still point to the correct Service.
5. If this migration changes a Deployment, StatefulSet, PVC or storage class, run `./bin/shutdown-nfs-workloads.sh --dry-run` against the deployed result and check both NFS maintenance scripts for discovery and restore ordering; update them and the repository instructions if needed.

## Box event collector compatibility

The live `boxevents:1.1` collector posts JSON directly to `http://loki.grafana.svc.cluster.local:3100/loki/api/v1/push`; it is independent of Promtail and Alloy. Inspection of the running Python code shows six stream labels (`source`, `enterprise_id`, `stream`, `event_type`, `user_id`, and `user_login`), nanosecond timestamps encoded as strings, and a JSON event per log line. The [Loki push API](https://grafana.com/docs/loki/latest/reference/loki-http-api/) supports this format. Loki 3 defaults to 15 labels and a 256 KB line limit; a read-only query on 2026-11-21 sampled 1,000 recent stored events, with at most six labels and a largest line of 5,288 bytes. This sample does not establish that every event or backfill fits the limits. User IDs and logins in labels can also create many streams; watch the target's stream and label limits. See [Loki limits](https://grafana.com/docs/loki/latest/configure/loki-limits/).

Before cutover, test the actual collector payload against an isolated Loki 3.7.10 candidate using representative normal, large, delayed, and out-of-order events and the intended limits, including age and ordering restrictions. Verify accepted events can be queried by `{source="box-events"}` and retain their JSON and labels. Confirm the target retains the `loki.grafana.svc.cluster.local:3100` endpoint, or update `LOKI_URL` for the candidate's write endpoint; verify its tenant/authentication settings permit the collector's unauthenticated request. Never send production Box events to an unintended external endpoint.

Preserve `box-collector-pv-claim` and its `next_stream_position`, the `box-jwt` Secret, and the single-replica setup. The collector saves its cursor only after Loki accepts a page; a repeatable HTTP 400 retains the cursor and blocks progress, and other failures are retried. The log line `Fetched ...` alone does not confirm delivery. After cutover, generate or identify a new Box event, check collector logs for delivery errors, query that event in Loki, and confirm the cursor advances after successful delivery. Observe for at least one 300-second polling interval and account for Box event availability delay. If testing a rejection, use an isolated collector and state, not the live cursor. See [collector operations](RUNNING_BOX_COLLECTOR.md). The `reload-collector.sh` and `reload-events.sh` helpers delete the collector PVC and must not be used for this upgrade.
