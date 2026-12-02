# Grafana dashboards

Four dashboards in `grafana/dashboards/`, all for Grafana 10 or newer with the Prometheus data source on quincy.
Overview of the setup: [../README.md](../README.md).

| File | Title (uid) | Data | Default range |
|---|---|---|---|
| `snapraid-mergerfs.json` | NAS storage: SnapRAID and MergerFS (`nas-snapraid-mergerfs`) | SnapRAID exporters, `mergerfs-health`, node_exporter filesystems (vividy) | 30 days |
| `pihole.json` | Pi-hole (`pihole-health`) | `pihole-health`, node_exporter (quincy) | 24 hours |
| `raspberry-pi.json` | Raspberry Pi: system and SSDs (`rpi-node-smart`) | node_exporter, smartctl_exporter (both Pis) | 24 hours |
| `monitoring-stack.json` | Monitoring stack: Prometheus and Alertmanager (`monitoring-stack`) | Prometheus and Alertmanager self-metrics, `ALERTS`, `up`, node_exporter systemd (quincy) | 24 hours |

Common to all four:
- Colors, thresholds and OK/FAIL expressions use the alert conditions of `prometheus/rules/*.yml`; each panel's
  description (the (i) icon) names its alert.
- Variables `Data source` (first Prometheus data source) and `Host` (hosts that export the dashboard's metrics;
  empty if the `host` label is missing on the scrape targets). The monitoring stack dashboard has no `Host`: it
  selects by scrape job (`job="prometheus"`, `job="alertmanager"`).
- Checked: valid JSON, no overlapping panels, every query uses metric and label names the exporters write.
  Not yet loaded in a real Grafana.

## Install

### Import (web UI)

1. Grafana (`http://quincy:3000`) -> **Dashboards** -> **New** -> **Import** -> **Upload dashboard JSON file**.
2. Choose a folder, keep the uid, click **Import**.
3. Set the variables at the top (see each dashboard below) and click **Save dashboard** to keep them as default.

To update a dashboard later, import the new file again and confirm overwriting (same uid). Changes made in the web
UI are lost then; export them first (**Share** -> **Export** -> **Save to file**) and copy the JSON back into
`grafana/dashboards/`.

### Alternative: provisioning (files on quincy)

Grafana loads the dashboards from disk at start and checks for changes every 30 s:
```bash
sudo install -d /var/lib/grafana/dashboards/syswatch
sudo install -m 644 grafana/dashboards/*.json /var/lib/grafana/dashboards/syswatch/
sudo tee /etc/grafana/provisioning/dashboards/syswatch.yaml >/dev/null <<'YAML'
apiVersion: 1
providers:
  - name: syswatch
    folder: syswatch
    type: file
    allowUiUpdates: false
    updateIntervalSeconds: 30
    options:
      path: /var/lib/grafana/dashboards/syswatch
YAML
sudo systemctl restart grafana-server
```
A provisioned dashboard can't be saved from the web UI (`allowUiUpdates: false`): change the JSON file instead.
The variables start at their defaults; e.g. set the `Mount points` default by changing `"/mnt/.*"` in
`snapraid-mergerfs.json`.

## NAS storage: SnapRAID and MergerFS

| Row | Panels |
|---|---|
| Overview | MergerFS pool OK/FAIL, member disks mounted/configured, SnapRAID errors, sync interrupted, last run sync/scrub OK/FAIL, time since last sync/scrub; oldest scrubbed block, scrub coverage, changes at last sync, array files/used/free, last sync/scrub duration, age of the SnapRAID `.prom` files |
| MergerFS | state timeline of the pool, every branch (mounted, writable) and every SnapRAID parity disk (mounted, writable, parity file present; only with `SNAPRAID_PARITY` set); filesystem usage of the mount points matching `Mount points` |
| SnapRAID sync and scrub | sync/scrub duration per day, files changed per day by state (added, removed, ...), scrub age (oldest/median/newest), status flags timeline |
| SnapRAID array | usage per data disk, files per disk, fragmentation |
| SnapRAID SMART | table per disk (temperature, power-on days, errors, wear level, failure probability, size), temperature and wear level over time |

- Examples of alert limits: "Since last sync" turns red after 26 h (`SnapRAIDSyncStale`), "Last run: sync" FAIL is
  the `SnapRAIDSyncFailed` condition, "Oldest scrubbed block" is yellow from 25 and red from 30 days
  (`SnapRAIDScrubBehind`). The sync/scrub duration panels replace a duration alert.
- The SnapRAID metrics change once a day (after the job), so most SnapRAID graphs are steps and the per-day panels
  show one bar per day (`last_over_time(...[$__interval])`, minimum interval 1 d). The MergerFS metrics update
  every minute.
- Annotation "SnapRAID run finished" marks every run (when `snapraid_jobs.prom` is rewritten).
- SMART columns SnapRAID can't read on SSDs (errors, failure probability, wear level if it shows `-`) are empty.
  SSD health comes from smartctl_exporter (Raspberry Pi dashboard, `ssd.yml`).

| Variable | Default | Meaning |
|---|---|---|
| Host | hosts that export `snapraid_status` or `mergerfs_mounted` (vividy) | |
| Mount points (regex) | `/mnt/.*` | filesystems in "Filesystem usage"; e.g. `/mnt/pool\|/mnt/d[AB]` |

| Panel without data | Cause |
|---|---|
| all SnapRAID panels | SnapRAID exporters not installed yet, or `NASMetricsMissing` fires ([snapraid-exporters.md](snapraid-exporters.md)) |
| Last run, Since last sync/scrub, durations | `snapraid_jobs.prom` exists only after the first run with `jobs_exporter.py` |
| all MergerFS panels | `mergerfs-health` not installed on vividy ([textfile-collectors.md](textfile-collectors.md)) |
| parity rows in "Pool, member and parity disks" | `SNAPRAID_PARITY` not set in `mergerfs-health.service` |
| Filesystem usage | `Mount points` regex does not match; check `node_filesystem_size_bytes` in vividy's metrics |

## Pi-hole

| Row | Panels |
|---|---|
| Status | container running/stopped, DNS OK/FAIL, upstream DNS OK/FAIL, DNS and upstream availability over the selected range, last local and upstream response time, age of `pihole.prom` |
| History | state timeline of container, DNS and upstream DNS; response times (local `pi.hole` and an uncached name through the upstream servers, with mean/max/last); minutes of downtime per hour |
| Host | CPU usage, memory used and CPU temperature of quincy |

- The OK/FAIL panels match `PiHoleContainerDown`, `PiHoleDNSDown`, `PiHoleUpstreamDNSDown`; "Metrics age" turns red
  after 1 h like `TextfileMetricsStale`.
- Local response time is Pi-hole answering by itself (a few ms). Upstream response time includes the upstream
  servers and the internet connection (tens of ms); a rise there with a normal local time points to the upstream
  servers or the connection, not to Pi-hole.
- Annotation "Host rebooted" marks quincy reboots.
- Only health is shown: queries, blocked share and clients would need Pi-hole's API and a token.
- The **Host** variable lists hosts that export `pihole_dns_up` (quincy).

| Panel without data | Cause |
|---|---|
| all Pi-hole panels | `pihole-health.timer` not running, or `TEXTFILE_DIR` is not node_exporter's textfile directory |
| response time panels only | an old `pihole-health.sh` without response times is installed, or DNS is down (the times are left out then) |
| CPU temperature | no `node_thermal_zone_temp{type="cpu-thermal"}` on quincy (`curl -s localhost:9100/metrics \| grep thermal`) |

## Raspberry Pi: system and SSDs

One Pi at a time, chosen with **Host** (hosts that export `node_uname_info`). For SSD wear choose a long range (months).

| Row | Panels |
|---|---|
| Overview | exporters up, uptime, CPU temperature, undervoltage, clock synchronised, CPU, memory and root filesystem usage; load, CPU cores, swap, failed systemd units, textfile collector errors, OS, kernel |
| CPU and temperature | CPU usage by mode (incl. iowait), CPU temperature with the 70/80 °C limits, load average vs. cores, CPU frequency vs. maximum (throttling) |
| Memory | used / cache / free (stacked = total), swap |
| Filesystems and disks | usage per filesystem (now and over time), throughput per disk (reads up, writes down), disk busy time |
| Network | traffic per interface (received up, sent down), errors and drops |
| System | table of failed systemd units, NTP clock offset and estimated error |
| SSD health (smartctl_exporter) | table per SSD (model, serial, firmware, SMART status, temperature, wear, power-on time, reallocated/pending/uncorrectable/CRC counters, self-test errors, smartctl exit status, capacity); temperature, wear, error counters and exit status over time |

- Limits from `host.yml` and `ssd.yml`: CPU 70/80 °C, filesystem < 15 % / < 5 % free, memory 90 %, SSD 60/70 °C,
  wear 80 % (same wear expression as `SSDWearHigh`).
- Same filesystems as the alerts (`fstype!~"tmpfs|ramfs|squashfs|overlay"`); network shows physical interfaces
  (no `lo`, `docker*`, `veth*`, `br-*`); disks leave out `ram*`, `loop*`, `zram*`.
- `mmcblk0` is the SD card: steady writes there wear it out (vividy boots from it).
- On USB SSDs, a rising CRC error counter (199) means the cable or USB-SATA bridge, not the SSD.
- Annotation "Host rebooted" marks reboots of the selected host.
- smartctl_exporter metric and label names were checked against the installed exporter (2026-12-01).
  `smartctl_device_statistics` (wear) and `_self_test_log_error_count` exist only with the `smartctl-logs`
  wrapper (`--smartctl.path`, see `scripts/smartctl-logs.sh`); without it, wear is shown only for drives with a
  wear attribute (177/202/231/233), and the self-test column is empty.

| Panel without data | Cause |
|---|---|
| Undervoltage | kernel without the `rpi_volt` hwmon driver (`grep lcrit` in the host's metrics) |
| CPU temperature | no `node_thermal_zone_temp{type="cpu-thermal"}` (`grep thermal` in the metrics) |
| Failed systemd units (stat and table) | node_exporter without `--collector.systemd`, or the unit is not in `--collector.systemd.unit-include` (the stat shows 0 then) |
| Operating system | node_exporter older than the `os` collector |
| CPU frequency | `cpufreq` collector disabled, or no cpufreq driver |
| Whole SSD row | smartctl_exporter not scraped, or SMART not passed through by the USB bridge (`smartctl -a -d sat /dev/sdX`) |
| Single SSD columns (wear, counters) | the drive does not report that attribute (vividy's SSDs: no 187/197, the Kioxia also no 5/199); wear uses devstat, else attributes 177/202/231/233 |

## Monitoring stack: Prometheus and Alertmanager

Is the monitoring itself working: what fires, which targets are down, and can an alert reach you.

| Row | Panels |
|---|---|
| Overview | critical/warning/pending alerts, targets down, Alertmanager reachable, Prometheus -> Alertmanager errors (15 min), config reload OK (Prometheus, Alertmanager), Prometheus uptime |
| Alerts | table of pending and firing alerts (from `ALERTS`, Watchdog excluded); timeline of firing alerts per alert and host (red critical, orange warning) |
| Scrape targets | up/down timeline per job; scrape duration (10 s timeout line), samples per scrape, new series per scrape (churn) |
| Prometheus | version, head series, storage (1.2/1.6 GB like `PrometheusTSDBHighUsage`), data retained, rule failures and TSDB errors (24 h); storage size with retention limit, ingestion; rule group duration, rule failures and missed iterations, query duration p90; notifications to Alertmanager (sent, errors, dropped, queue); memory and CPU of Prometheus, Alertmanager and the exporters (per job); HTTP API 4xx/5xx |
| Alertmanager | version, active/suppressed alerts, active silences, failed notifications (24 h), heartbeats (15 min); notifications sent and failed per integration, latency p90; alerts by state, alerts received |
| Services on quincy | systemd state of prometheus, alertmanager, grafana-server, docker, smartctl-exporter |

- OK/FAIL panels and limits follow `monitoring.yml` (`PrometheusNotificationsFailing`, `PrometheusConfigReloadFailed`,
  `PrometheusRuleEvaluationFailures`, `PrometheusTSDBHighUsage`, `Alertmanager*`) and `HostScrapeTargetDown`.
- "Heartbeats (15 min)" counts Watchdog notifications to the `webhook` integration; it should be 2-3.
- Annotations: "Critical alert firing" (on), "Prometheus restarted" (on), "Config reloaded" (off).
- Checked: valid JSON, no overlapping panels, all 54 queries parse (`promtool`), every Prometheus metric exists in
  the 2026-12-01 inventory. The `alertmanager_*` names are the standard Alertmanager metrics, not yet checked
  against a running instance.

| Panel without data | Cause |
|---|---|
| whole Alertmanager row, "Alertmanager" Down, "Notifications to AM" errors | Alertmanager not running (not configured yet on purpose) |
| Heartbeats (15 min) | Watchdog rule not enabled, or no `webhook` receiver ([prometheus-rules-notifications.md](prometheus-rules-notifications.md)) |
| Storage size: retention limit line | `--storage.tsdb.retention.size` not set |
| Services: missing line | unit not installed, or not in `--collector.systemd.unit-include` on quincy |
| Alert table and timeline empty | nothing is firing (good) |
