# Design notes: Prometheus alert rules, collectors and dashboards

Why the rules, collectors and dashboards in this repository look the way they do: the findings of the review of
the original rule files, the bugs fixed, design decisions, and the later changes. Hosts, layout and the open
to-dos are in [../README.md](../README.md); setup steps are in the other documents in `docs/`.

The `host` label is set per target in the scrape config. Alerts inherit it from the series; only `absent()`
alerts (no source series) set it statically.

Validation: all rule files parse as YAML, no alert name is defined twice, and `pihole-health.sh` was run
against a local resolver (DNS checks OK). 2026-11-25: rechecked after the SnapRAID/MergerFS changes (YAML, no
duplicate names); `mergerfs-health.sh` tested with a fake and the real `findmnt` under `dash`; the SnapRAID exporters
tested on the real `.out` files from vividy. 2026-11-26: `alertmanager.example.yml` and `monitoring.yml` parse as
YAML (routes and the reused Telegram anchor checked). 2026-11-27: the Grafana dashboard is valid JSON, panels don't
overlap, and every query uses metric/label names the exporters write; not loaded in a real Grafana. **Not run:** `promtool check rules` and `amtool check-config`
(not installed where the files were written); `make validate` runs them (README, Development).

## Rule files

Files are split by scope: what applies to every host, to SSD hosts, or to one host's role.

| File (`prometheus/rules/`) | Groups (alerts) | Applies to |
|---|---|---|
| `host.yml` | host-availability (4), raspberry-pi (3), filesystem-capacity (6), memory (2), systemd (1), textfile-collector (2) | every host |
| `ssd.yml` | ssd-health (12) | every host with SSDs (both) |
| `mergerfs-snapraid.yml` | nas-storage (16, incl. `NASMetricsMissing`; rewritten 2026-11-25, parity alerts added 2026-11-27) | NAS (vividy) |
| `pihole.yml` | pihole (4) | quincy |
| `monitoring.yml` | prometheus-self (8), monitoring-services (1) | quincy (monitoring stack) |
| `test.yml.disabled` | test-alerts (1) | |
| `watchdog.yml.disabled` | watchdog (1); enable it only after the Alertmanager route exists | quincy outage |

Renames/moves (rules unchanged, only moved):

| Old file | Now in |
|---|---|
| `nas.yml` (nothing in it was NAS-specific) | `host.yml` |
| `nas2.yml` | `mergerfs-snapraid.yml` |
| `services.yml`: memory/swap, `SystemdUnitFailed` | `host.yml` |
| `services.yml`: `MonitoringServiceNotRunning` | `monitoring.yml` |
| `services.yml`: pihole group | `pihole.yml` |
| `prometheus-rules.yml` (vague name, sounds like the config file) | `monitoring.yml` |
| `mergerfs-snapraid.yml`: `TextfileMetricsStale`, `TextfileMetricsScrapeError` (also watch `pihole.prom` on quincy) | `host.yml` |

Deleted: `nas-storage.yml`, `storage.yml` (duplicates), before this repository existed.

## Duplicates removed

| Duplicate | Resolution |
|---|---|
| `nas-storage.yml` (host: vividy) was an older copy of `nas2.yml` (host: alice): 5 identical MergerFS/SnapRAID alerts; SnapRAIDSyncStale was critical in one file and warning in the other | file deleted; critical kept |
| `HostDown` (`nas-storage.yml`) = `HostScrapeTargetDown` (now `host.yml`), both `up == 0` | `HostDown` removed |
| `SmartHealthFailed` in both `ssd.yml` and `nas-storage.yml` | kept in `ssd.yml` |
| `PrometheusDataDirectoryLarge` (`storage.yml`) = `PrometheusTSDBHighUsage` (now `monitoring.yml`) | `storage.yml` deleted |
| `PrometheusStorageAlmostFull` (`storage.yml`), a subset of `FilesystemAlmostFull` | `storage.yml` deleted |
| `PiHoleDNSServiceDown` overlapped with `CriticalServiceFailed` (same units) | both replaced: generic `SystemdUnitFailed` + Docker-aware Pi-hole group |

## Bugs fixed

1. **The static `host:` labels didn't filter anything.** Labels in a rule's `labels:` block are only added to the alert;
   the expressions matched every host and then labelled the result as alice/vividy/bob, overwriting the
   real `host` label. All removed; the alerts now inherit `host` from the series, and summaries use `{{ $labels.host }}`.
2. **SMART temperature** matched every `temperature_type` (e.g. `drive_trip`, often 80+ °C), so it could fire permanently.
   Now `{temperature_type="current"}`.
3. **SmartMediaErrors** used a lifetime counter with `> 0`, so it never cleared. Removed (NVMe only, see below).
   The new SATA counter alerts use `increase(...[24h]) > 0`.
4. **SmartSelfTestFailed** used `smartctl_device_ata_smart_self_test_log_status`, which smartctl_exporter most likely
   doesn't have, so the alert would never fire. Replaced with `SmartSelfTestErrors`, which fires on a new error in `smartctl_device_self_test_log_error_count`.
5. **Service names**: `pihole.service` / `dnsmasq.service` don't exist, and Pi-hole runs in Docker, which systemd can't see.
   `mergerfs.service` / `snapraid.service` are usually not the real unit names. Replaced with:
   - `SystemdUnitFailed` (warning): any failed unit (catches SnapRAID oneshot jobs whatever they're called).
     Units of type mount/automount/device/scope/slice are excluded by the node_exporter systemd collector by default.
     Note (2026-12-01): `--collector.systemd.unit-include` in `exporters/node-exporter.*.service` limits this to
     the listed units (open item in the README).
   - `MonitoringServiceNotRunning` (critical, quincy): grafana-server / alertmanager / docker stopped (`inactive`).
   - Pi-hole group based on `pihole-health.sh` (see below).
6. `PrometheusScrapeFailures` was renamed to `PrometheusScrapeBodySizeExceeded`: it only counts the body-size limit.
7. `HostScrapeTargetDown` description said "Alice" must reach the exporters, but Prometheus runs on quincy.
8. The `FilesystemAlmostFull` description used `humanizePercentage` on a value already multiplied by 100 (12 % would show as 1200 %);
   it now shows `12.0%`.
9. **`HostHardwareTemperatureHigh` (hwmon ≥ sensor max) never fires on a Pi**: the Pi CPU sensor has no max value.
   Replaced with `RaspberryPiCPUTemperatureHigh/Critical` on `node_thermal_zone_temp{type="cpu-thermal"}` (> 70 / > 80 °C).
10. **`SmartDeviceMissing` matched disks by device name**; USB disks can come back as another `sdX`. Now matched by `serial_number`.

## SSD rules rewritten for SATA (`ssd.yml`)

Removed (NVMe-only metrics, never exported for SATA): `SmartCriticalWarning`, `SmartMediaErrors`, `SmartSpareLow`.

| Alert | Expression basis | Severity |
|---|---|---|
| SmartHealthFailed | `smartctl_device_smart_status != 1` | critical |
| SmartPrefailAttributeBelowThreshold | smartctl exit status bit 4 | critical |
| SmartctlReadFailed | smartctl exit status bits 0-2 | warning |
| SmartDeviceMissing | serial number seen in the last 1 d but not now | critical |
| SmartReallocatedSectorsIncreasing | attr 5 raw, increase 24 h | warning |
| SmartPendingSectors | attr 197 raw > 0 | warning |
| SmartUncorrectableErrorsIncreasing | attr 187 raw, increase 24 h | critical |
| SmartCRCErrorsIncreasing | attr 199 raw, increase 24 h (cable / USB bridge) | warning |
| SSDWearHigh | ATA statistic "Percentage Used Endurance Indicator" ≥ 80, otherwise 100 − normalized attr 177/202/231/233 | warning |
| SmartSelfTestErrors | new errors in self-test log within 1 d | warning |
| SmartTemperatureHigh / Critical | current temp > 60 / > 70 °C | warning / critical |

## Two-host setup

- **Host availability**: `HostUnreachable` (critical) fires when *all* targets of a host are down
  (`max by (host) (up) == 0`). `HostScrapeTargetDown` (now warning) fires only when a single exporter is down
  while the host still answers, so a vividy outage gives one alert instead of one per exporter.
  No job names are needed for this.
- **quincy outage**: quincy runs Prometheus and Alertmanager, so no rule can report it. Only the external
  **Watchdog heartbeat** reports it, which makes the heartbeat essential.
- **`absent()` alerts** (`NASMetricsMissing`, `PiHoleMetricsMissing`) carry a static `host` (vividy / quincy), because
  `absent()` has no source series. This is the only correct use of a static host label here.
- **Raspberry Pi group** (`host.yml`): CPU temperature (> 70 °C warning, > 80 °C critical = firmware throttling) and
  `RaspberryPiUndervoltage` (`node_hwmon_in_lcrit_alarm_volts == 1`, from the `rpi_volt` hwmon driver; sticky until
  reboot). Undervoltage is the usual cause of USB SSDs disconnecting on a Pi.
- **Pi-hole in Docker** (`pihole.yml`): node_exporter cannot see containers, so `pihole-health.sh` writes
  `pihole.prom` every minute: container running (`PiHoleContainerDown`), any DNS reply to `pi.hole`
  (`PiHoleDNSDown`, suppressed while the container is down), and a unique uncached name, where NOERROR/NXDOMAIN
  means the upstream servers answered and SERVFAIL/timeout means they didn't (`PiHoleUpstreamDNSDown`).
  Metrics and install: [textfile-collectors.md](textfile-collectors.md#pihole-health-quincy).

## Other new alerts

- `host.yml` / textfile-collector: `TextfileMetricsStale` (`.prom` file older than 1 h; the daily
  SnapRAID files are excluded with `file!~".*snapraid.*"`, `SnapRAIDMetricsStale` > 26 h covers them),
  `TextfileMetricsScrapeError`. `mergerfs-snapraid.yml`: `NASMetricsMissing`.
  Reason: if the script that writes the `.prom` files stops, node_exporter keeps serving the last values, so the
  MergerFS/SnapRAID/Pi-hole alerts would never fire.
- `host.yml`: `HostClockNotSynchronised` (a Pi has no hardware clock; the SnapRAID age checks depend on `time()`),
  `FilesystemInodesAlmostExhausted`, `FilesystemDeviceError` (statfs failed: hung MergerFS/FUSE mount or a
  disconnected disk). `FilesystemReadOnly` now uses the same fstype exclusion as the other filesystem alerts.
- `monitoring.yml`: `PrometheusConfigReloadFailed`, `PrometheusNotificationsFailing` (critical),
  `AlertmanagerConfigReloadFailed` (only evaluates if Alertmanager itself is scraped).

## Open items

Moved to [../README.md, Open items](../README.md#open-items) (2026-12-01). Resolved earlier:
- `.prom` update interval: the SnapRAID files (`snapraid_{diff,status,smart,jobs}.prom`) are written daily, so
  `TextfileMetricsStale` (1 h) excludes them; `mergerfs.prom` (every minute) is covered by the 1 h check.
- `nas_snapraid_sync_timestamp_seconds` "only after a successful sync": no such metric existed (no exporter wrote
  `nas_snapraid_*`/`nas_mergerfs_*`). Since 2026-11-25 `snapraid_sync_timestamp_seconds` is only set after a
  successful sync (or a run with no changes), and the error metric is `snapraid_status{type="errors_detected"}`.
- `host` label on every target and the `alertmanager` scrape job: both in `prometheus/prometheus.yml`.

## Update 2026-11-25: SnapRAID exporters and MergerFS collector

The NAS rules in `mergerfs-snapraid.yml` used metrics that nothing exported: no script wrote `nas_snapraid_*` or
`nas_mergerfs_*`, so the MergerFS/SnapRAID alerts could never fire and `NASMetricsMissing` would fire all the time.

### SnapRAID (`scripts/snapraid-sync.sh`, `scripts/*_exporter.py`)

Details and install steps: [snapraid-exporters.md](snapraid-exporters.md).

- `snapraid-sync.sh` (snapraid-aio-script, in `/usr/local/sbin/` on vividy) now saves the raw output of the
  commands it already runs in `SNAPRAID_METRICS_DIR=/var/lib/snapraid-metrics`: `snapraid_diff.out` (before the
  sync), `snapraid_status.out` and `snapraid_smart.out` (after sync and scrub). The after hook runs the exporters on
  these files (`SNAPRAID_INPUT_FILE`), so no `snapraid` command runs twice. Output: `/var/lib/node_exporter/snapraid_*.prom`.
- It also saves the time (and duration) of each successful sync/scrub (`snapraid_{sync,scrub}.{timestamp,duration}`,
  kept between runs). "Successful" uses the script's own `SYNC -`/`SCRUB -` "Everything OK" marker. A run with
  no changes to sync updates the sync timestamp (parity is up to date); a failed or threshold-blocked sync does not.
- New `jobs_exporter.py` → `snapraid_jobs.prom`: `snapraid_{sync,scrub}_timestamp_seconds`,
  `snapraid_{sync,scrub}_duration_seconds`. The age is computed in Prometheus (`time() - ...`).
- Exporter fixes:
  - `smart_exporter.py`: missing `import os`; SnapRAID 13+ prints a 9-column table ("Wear Level") and `SSD` in the
    FP column, so on vividy no disk was parsed. Now parses both layouts and leaves out unknown values (`-`, `SSD`)
    instead of reporting 0. New `snapraid_disk_wear_level_percent`. For SSDs there is no failure probability, so
    `snapraid_array_failure_probability_percent` is always 0 on vividy.
  - `status_exporter.py`: the divider line starts with a space and the totals line has 7 columns, so per-disk and
    array metrics were missing/0. Fixed.
  - `diff_exporter.py`: new `state="relocated"` (SnapRAID 14).

### MergerFS (`scripts/mergerfs-health.sh`)

Runs every minute (systemd timer) on vividy, writes `mergerfs.prom`; metrics in
[textfile-collectors.md](textfile-collectors.md#mergerfs-health-vividy). Metric prefix `mergerfs_` (renamed from
`nas_mergerfs_` on 2026-11-26, to match `snapraid_*`).

- A branch is checked to be on its own filesystem, not on `/`: a missing USB disk leaves an empty directory on the
  SD card, which MergerFS keeps writing to.
- Branch writability catches `errors=remount-ro` after an ext4 error, while the pool still looks mounted.
- No test writes to the pool. A USB disk that disappears while still mounted can look mounted; `SmartDeviceMissing`
  covers it.

### `mergerfs-snapraid.yml` now

| Alert | Severity | Expression basis |
|---|---|---|
| MergerFSNotMounted | critical | `mergerfs_mounted == 0` (unchanged) |
| MergerFSMemberMissing | critical | `mergerfs_branch_mounted == 0` (was: count != expected; now names the branch) |
| MergerFSMemberReadOnly | critical | new: branch mounted but not writable |
| SnapRAIDSyncFailed | critical | was `nas_snapraid_sync_success == 0`; now the run ended (mtime of `snapraid_jobs.prom`) > 12 h after the last successful sync: failed or blocked by `DEL_THRESHOLD`/`UP_THRESHOLD` |
| SnapRAIDSyncStale | critical | `time() - snapraid_sync_timestamp_seconds > 26 h` (was 25 h: the timestamp is set when the sync ends, a longer sync could trip 25 h) |
| SnapRAIDScrubFailed | critical | same as SyncFailed, for scrub (assumes `SCRUB_DELAYED_RUN=0`) |
| SnapRAIDScrubStale | warning | `time() - snapraid_scrub_timestamp_seconds > 7 d` |
| SnapRAIDScrubBehind | warning | new: `snapraid_scrub_age_days{type="oldest"} > 30` (5 %/day, blocks > 10 days → full cycle ≈ 20 days) |
| SnapRAIDErrors | critical | `snapraid_status{type="errors_detected"} == 1` |
| SnapRAIDSyncInterrupted | critical | new: `snapraid_status{type="sync_in_progress"} == 1` (status is taken after the job) |
| SnapRAIDManyFilesRemoved | warning | new: `snapraid_diff_files_total{state="removed"} >= 100` (= `DEL_THRESHOLD`; unmounted disk or accidental deletion) |
| SnapRAIDMetricsStale | warning | new: a `snapraid_*.prom` file older than 26 h (also catches one failing exporter) |
| NASMetricsMissing | warning | `absent(mergerfs_mounted) or absent(snapraid_status)` |

Not added on purpose: SnapRAID SMART temperature/wear/failure alerts (`ssd.yml` covers SSD health from
smartctl_exporter), sync/scrub duration alerts (better as a Grafana panel).

`host.yml`: only the comment above `TextfileMetricsStale` changed (SnapRAID files now covered by `SnapRAIDMetricsStale`).

## Update 2026-11-26: Notifications (Alertmanager)

Setup steps, routing table and troubleshooting: [prometheus-rules-notifications.md](prometheus-rules-notifications.md),
Part 2. Configuration: `prometheus/alertmanager.example.yml`.

- Routing: `Watchdog` (first route) -> healthchecks.io webhook; `critical` -> Telegram + email (repeat 4 h);
  everything else -> Telegram (12 h).
- Telegram (`telegram_configs`, built in): main channel, free, push on the phone. Email: second, independent path for
  critical alerts, so one broken channel (revoked token, changed SMTP password) does not silence them.
  Pushover/Discord/Slack/Teams are listed in the setup guide as alternatives.
- Secrets are read from files (`bot_token_file`, `smtp_auth_password_file`, `url_file`) in
  `/etc/alertmanager/secrets/` (root:prometheus, 640); the setup guide gives the inline fallback for an older Alertmanager.
- Telegram message uses `parse_mode: HTML` with only `alertname`, `severity`, `host` and the `summary`s; none of the
  current summaries contain `<`, `>` or `&`, which would make Telegram reject the message.
- Quiet hours for warnings (`time_intervals` / `mute_time_intervals`) are in the file, commented out.
- Inhibition rules: see [Alertmanager design](#alertmanager-design) below.

New rules in `monitoring.yml` (both need the `alertmanager` scrape job):

| Alert | Severity | Expression basis |
|---|---|---|
| AlertmanagerNotificationsFailing | critical | `increase(alertmanager_notifications_failed_total{integration!="webhook"}[15m]) > 0`; delivered through the other channel |
| AlertmanagerHeartbeatFailing | warning | same for `integration="webhook"` (the healthchecks.io ping); healthchecks.io itself reports missed pings too |

## Update 2026-11-27: Grafana dashboard (SnapRAID and MergerFS)

`grafana/dashboards/snapraid-mergerfs.json`, "NAS storage: SnapRAID and MergerFS" (uid `nas-snapraid-mergerfs`,
Grafana 10+). Contents, install and empty-panel causes:
[grafana-dashboards.md](grafana-dashboards.md#nas-storage-snapraid-and-mergerfs).

- Thresholds and OK/FAIL expressions are the alert conditions (26 h sync, 7 d scrub, 30 d oldest block,
  `SnapRAIDSyncFailed`/`SnapRAIDScrubFailed` via `node_textfile_mtime_seconds` of `snapraid_jobs.prom`); each panel
  description names its alert. This is the Grafana panel for sync/scrub durations mentioned above instead of an alert.
- Variables: `datasource`, `host` (`label_values({__name__=~"snapraid_status|mergerfs_mounted"}, host)`),
  `mounts` (textbox, default `/mnt/.*`).
- Annotation "SnapRAID run finished": `changes(node_textfile_mtime_seconds{file=~".*snapraid_jobs.prom"}[2m]) > 0`.
- SnapRAID SMART columns SnapRAID can't read on the SSDs (errors, failure probability, maybe wear level) are empty;
  SSD health stays with smartctl_exporter (`ssd.yml`).
- The JSON was generated by a script that is not kept in the repo (applies to all dashboards): edit the
  dashboard in Grafana, export it, and copy the JSON back.

## Update 2026-11-27: parity disk monitoring

The SnapRAID parity disk is not a MergerFS branch (adding it would let MergerFS put data files on it), so
`mergerfs-health.sh` had no check for it: an unmounted parity disk was only noticed when the next daily sync failed
(`SnapRAIDSyncFailed`), and a read-only one by the generic `FilesystemReadOnly`.

- New optional variable `SNAPRAID_PARITY` in `mergerfs-health.service`: parity **file** paths from the
  `parity`/`2-parity` lines of `/etc/snapraid.conf`, space-separated. Empty = no parity metrics (old behaviour).
- New metrics in `mergerfs.prom` (every minute): `snapraid_parity_{mounted,writable,file_present}{parity}`,
  `snapraid_` prefix because the disk belongs to SnapRAID.
  The mount check uses the file's directory: `findmnt --target` fails for a path that does not exist, so checking
  the file itself would report a deleted parity file as a missing disk.
- New alerts in `mergerfs-snapraid.yml` (all critical, `for: 5m`): `SnapRAIDParityMissing` (`mounted == 0`),
  `SnapRAIDParityReadOnly` (`mounted == 1 and writable == 0`), `SnapRAIDParityFileMissing`
  (`mounted == 1 and file_present == 0`).
- `SnapRAIDParityReadOnly` overlaps with `FilesystemReadOnly` (same as `MergerFSMemberReadOnly` for the branches):
  a read-only parity disk sends two critical notifications. They can't be inhibited by label (`parity` vs
  `mountpoint`); accepted for consistency with the branch alerts.
- Dashboard: the parity rows were added to the "Pool, member and parity disks" state timeline (was "Pool and member
  disks"); JSON regenerated.
- Tested with `dash`: fake `findmnt` (parity OK, disk unmounted, read-only, file missing, variable not set) and the real
  `findmnt` (a missing file on a mounted filesystem gives mounted 1, file present 0). Not run on vividy.

## Update 2026-11-27: Pi-hole dashboard and response times

`pihole-health.sh` only exported three 0/1 values, too little for a dashboard. It now also records the response
time of the two `dig` queries it already makes (no extra queries), from dig's ";; Query time: N msec":
`pihole_dns_response_seconds` (local `pi.hole`) and `pihole_upstream_dns_response_seconds` (never-cached name).
Both are left out (no value, not 0) when the query gets no answer, like the SnapRAID exporters do for unknown values.
Tested with `dash`, a fake `docker` and real DNS (answering resolver: both times present; no resolver: both left out).
No new alert rule: slow upstream DNS is visible on the dashboard; an alert can be added later if it turns out useful.

Dashboard `grafana/dashboards/pihole.json`, "Pi-hole" (uid `pihole-health`):
[grafana-dashboards.md](grafana-dashboards.md#pi-hole). Query statistics (queries, blocked %, clients) are not
included: they would need Pi-hole's API and a token.

## Update 2026-11-27: Raspberry Pi dashboard (node_exporter + smartctl_exporter)

`grafana/dashboards/raspberry-pi.json`, "Raspberry Pi: system and SSDs" (uid `rpi-node-smart`), one host at a
time (`host` variable from `node_uname_info`): [grafana-dashboards.md](grafana-dashboards.md#raspberry-pi-system-and-ssds).

- Thresholds, label filters and expressions are taken from `host.yml` and `ssd.yml` (same `fstype` exclusion, same
  wear expression as `SSDWearHigh`, same attribute IDs), so the dashboard shows the alert conditions.
- smartctl_exporter metric names are those of the prometheus-community exporter, not checked against the
  installed version (open item in the README); checked on 2026-12-02, see below).

## Update 2026-12-01: repository `syswatch`

All files moved into this repository: rules and configs to `prometheus/`, scripts to `scripts/`, collector units
to `systemd/`, exporter units to `exporters/`, dashboards to `grafana/dashboards/`, documents to `docs/`. The
documents were reorganised to remove duplicates: the to-do list moved to the README (Open items), the dashboard
guide (Parts 3-5 of the notification guide) to `grafana-dashboards.md`, the MergerFS collector description lives
only in `textfile-collectors.md`, and this note keeps the reasoning only (scrape jobs and Alertmanager YAML are
now real files). New findings from the exporter units: the systemd unit filter (above), vividy's exporters behind
TLS and basic auth, and `/var/lib/node_exporter` as textfile directory on both hosts.

## Update 2026-12-02: checked against the real hosts

`tools/metrics-inventory.py` listed every metric Prometheus collects (Prometheus 3.16.0, node_exporter 1.12.1,
smartctl_exporter with smartctl 7.4). Findings and fixes:

- **`statistics_name` was wrong**: smartctl_exporter labels device statistics with `statistic_name` (its
  `metrics.go`). `SSDWearHigh` and the dashboard's wear queries could never match; fixed.
- **Device statistics and self-test log were never exported**: smartctl_exporter runs smartctl with only
  `--attributes --log=error` and has no flag for extra arguments. The wrapper `scripts/smartctl-logs.sh`, set as
  `--smartctl.path`, adds `--log=devstat --log=selftest` to the per-device calls. This matters for vividy: its
  Goodram CX400 G2 and Kioxia Exceria report no wear attribute, only devstat "Percentage Used Endurance Indicator".
  A wrapper was chosen over a textfile script because the metrics keep the exporter's names and labels.
- **No `node_timex_*`**: the timex collector failed (`node_scrape_collector_success{collector="timex"} 0`) because
  `ProtectClock=yes` blocks `adjtimex()` even for reading. `ProtectClock=no` in the node_exporter units;
  `HostClockNotSynchronised` had no data before.
- **systemd filters** now list the real units (quincy: docker, prometheus, grafana-server, alertmanager,
  smartctl-exporter, pihole-health; vividy: smartctl-exporter, mergerfs-health). `[.]` instead of `\.`, which
  systemd would treat as an unknown escape in `ExecStart`. The SnapRAID job runs from cron, so it has no unit.
- **Alertmanager** is not set up yet (on purpose), so `PrometheusNotificationsFailing` fires. A missing unit has no
  `node_systemd_unit_state` series, so `MonitoringServiceNotRunning` stays silent about it; no `absent()` rule
  was added because it would fire until Alertmanager is installed.

- **Monitoring stack dashboard** (`monitoring-stack.json`): built from the inventory's Prometheus metric names.
  It selects by `job` instead of a `Host` variable (one Prometheus, one Alertmanager). Alerts come from the
  `ALERTS` series rather than Grafana's Alertmanager data source, so it works without Alertmanager and needs no
  plugin. The heartbeat panel counts `webhook` notifications, because Alertmanager has no per-receiver
  "last success" timestamp.

## Alertmanager design

The configuration is `prometheus/alertmanager.example.yml`; these are the reasons behind it.

- **Grouping** by `alertname` and `host`: one message per alert type and host.
- **Inhibition**: while `HostUnreachable` fires, all other alerts of the same host are muted (target down, NAS
  metrics missing, ...), so a host outage sends one alert. A critical alert mutes its warning counterpart for the
  same object: `FilesystemCritical` -> `FilesystemAlmostFull` (`host`, `mountpoint`), `SmartTemperatureCritical` ->
  `SmartTemperatureHigh` (`host`, `device`), `RaspberryPiCPUTemperatureCritical` -> `RaspberryPiCPUTemperatureHigh`.
- **Watchdog heartbeat**: `Watchdog` (`vector(1)`) fires all the time; Alertmanager sends it as an HTTP POST
  (`webhook_configs`) to an external service (healthchecks.io; Uptime Kuma push or Better Stack heartbeat work
  too). If the pings stop (Prometheus, Alertmanager, quincy or the network down), *that* service notifies you.
  Its route must be the first child route with `continue: false`, so Watchdog never reaches the normal receivers.
  With `group_interval` 1m and `repeat_interval` 5m it pings about every 5-6 min, hence period 5 min and grace
  10 min on the check. A GET-only service needs the timer alternative in
  [prometheus-rules-notifications.md](prometheus-rules-notifications.md#heartbeat-without-post).
