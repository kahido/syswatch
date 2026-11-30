# Prometheus alert rules review (2026-11-12, updated 2026-11-27)

Scope: `prometheus-rules/` for a setup with two Raspberry Pis:

| Host (`host` label) | Role | Exporters / services |
|---|---|---|
| **quincy** | monitoring Pi, boots from SSD | node_exporter, smartctl_exporter, Prometheus, Alertmanager, Grafana (all systemd), Pi-hole (Docker) |
| **vividy** | NAS Pi | node_exporter (incl. textfile collector for `mergerfs_*` from `mergerfs-health.sh`, also `snapraid_parity_*` since 2026-11-27, and `snapraid_*` from the SnapRAID job exporters), smartctl_exporter, MergerFS, SnapRAID v14.4; SATA SSDs over USB |

The `host` label is set per target in the scrape config. Alerts inherit it from the series; only `absent()`
alerts (no source series) set it statically.

Validation: all rule files parse as YAML, no alert name is defined twice, and `pihole-health.sh` was run
against a local resolver (DNS checks OK). 2026-11-25: rechecked after the SnapRAID/MergerFS changes (YAML, no
duplicate names); `mergerfs-health.sh` tested with a fake and the real `findmnt` under `dash`; the SnapRAID exporters
tested on the real `.out` files from vividy. 2026-11-26: `alertmanager.example.yml` and `monitoring.yml` parse as
YAML (routes and the reused Telegram anchor checked). 2026-11-27: the Grafana dashboard is valid JSON, panels don't
overlap, and every query uses metric/label names the exporters write; not loaded in a real Grafana. **Not run:** `promtool check rules` and `amtool check-config`
(not installed here). Run them before reloading.

## Resulting files

Files are split by scope: what applies to every host, to SSD hosts, or to one host's role.

| File | Groups (alerts) | Applies to |
|---|---|---|
| `host.yml` | host-availability (4), raspberry-pi (3), filesystem-capacity (6), memory (2), systemd (1), textfile-collector (2) | every host |
| `ssd.yml` | ssd-health (12) | every host with SSDs (both) |
| `mergerfs-snapraid.yml` | nas-storage (16, incl. `NASMetricsMissing`; rewritten 2026-11-25, parity alerts added 2026-11-27, see below) | NAS (vividy) |
| `pihole.yml` | pihole (4) | quincy |
| `monitoring.yml` | prometheus-self (8, incl. `AlertmanagerNotificationsFailing`/`AlertmanagerHeartbeatFailing` added 2026-11-26), monitoring-services (1) | quincy (monitoring stack) |
| `test.yml.disabled` | test-alerts (1), unchanged | |
| `watchdog.yml.disabled` | watchdog (1); enable it only after the Alertmanager route exists | quincy outage |
| `alertmanager.example.yml` | Alertmanager config: Telegram + email + heartbeat routes, inhibition (added 2026-11-26) | quincy |
| `README.md` | deploying the rules, step-by-step notification setup (added 2026-11-26), Grafana dashboard install (Parts 3-5, 2026-11-27) | |
| `grafana/snapraid-mergerfs.json` | Grafana dashboard for the SnapRAID and MergerFS metrics (added 2026-11-27) | quincy (Grafana) |
| `grafana/pihole.json` | Grafana dashboard for the Pi-hole health metrics (added 2026-11-27) | quincy (Grafana) |
| `grafana/raspberry-pi.json` | Grafana dashboard for node_exporter + smartctl_exporter on both Pis (added 2026-11-27) | quincy (Grafana) |
| `textfile-collector/pihole-health.{sh,service,timer}` | script that writes `pihole.prom` on quincy (not a rule file) | quincy |
| `textfile-collector/mergerfs-health.{sh,service,timer}` | script that writes `mergerfs.prom` on vividy (added 2026-11-25) | vividy |
| `textfile-collector/README.md` | metrics, configuration, install and troubleshooting of both collectors (added 2026-11-25) | |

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

Deleted: `nas-storage.yml`, `storage.yml` (duplicates). There's no git history, so they can't be restored.
If `rule_files` in `prometheus.yml` lists files by name instead of a glob (`*.yml`), update it to the new names.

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
- **Pi-hole in Docker** (`pihole.yml`): node_exporter cannot see containers, so
  `textfile-collector/pihole-health.sh` writes `pihole.prom` every minute:

  | Metric | Check | Alert |
  |---|---|---|
  | `pihole_container_running` | `docker inspect` | PiHoleContainerDown (critical) |
  | `pihole_dns_up` | any DNS reply to `pi.hole` from 127.0.0.1 | PiHoleDNSDown (critical, suppressed while the container is down) |
  | `pihole_upstream_dns_up` | unique uncached name → NOERROR/NXDOMAIN = upstream OK, SERVFAIL/timeout = down | PiHoleUpstreamDNSDown (warning) |
  | (file missing) | `absent(pihole_dns_up)` | PiHoleMetricsMissing (warning) |
  | (file stale > 1 h) | `node_textfile_mtime_seconds` | TextfileMetricsStale |

  Install on quincy:
  ```sh
  sudo apt install bind9-dnsutils        # dig
  sudo install -m 755 textfile-collector/pihole-health.sh /usr/local/bin/
  sudo install -m 644 textfile-collector/pihole-health.{service,timer} /etc/systemd/system/
  # check TEXTFILE_DIR in the .service = node_exporter --collector.textfile.directory
  sudo systemctl daemon-reload && sudo systemctl enable --now pihole-health.timer
  cat /var/lib/prometheus/node-exporter/pihole.prom
  ```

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

## To check / consider

- [ ] Run `promtool check rules prometheus-rules/*.yml` and reload Prometheus. Check that `rule_files` in
      `prometheus.yml` still matches after the rename and the deletions (a glob like `rules/*.yml` is fine).
- [x] **`.prom` update interval**: the SnapRAID files are written daily, so `TextfileMetricsStale` (1 h) excludes them.
      Checked 2026-11-25: the SnapRAID files are `snapraid_{diff,status,smart,jobs}.prom`, the MergerFS file is
      `mergerfs.prom` (every minute, covered by the 1 h check).
- [ ] **`host` label on every target**, including the Prometheus self-scrape (`host="quincy"`). Without it,
      `HostUnreachable` groups unlabelled targets together and summaries show an empty host.
- [ ] **SMART over USB**: check `smartctl -a -d sat /dev/sdX` on both Pis. If the USB-SATA bridge doesn't pass SMART
      through, `SmartctlReadFailed` fires permanently and the other SMART alerts get no data; smartctl_exporter may need `-d sat`.
- [ ] **Check that these smartctl_exporter metric/label names exist** (if a name is wrong, the alert never fires):
      `curl -s vividy:9633/metrics | grep -E 'smartctl_device_statistics|self_test_log_error_count|smartctl_exit_status|serial_number|attribute_id="(5|187|197|199)"'`
- [ ] **Check that these Pi metrics exist** on both hosts:
      `curl -s <host>:9100/metrics | grep -E 'node_thermal_zone_temp|node_hwmon_in_lcrit_alarm_volts|node_timex_sync_status'`
      (if `node_hwmon_in_lcrit_alarm_volts` is missing, the kernel lacks the `rpi_volt` hwmon driver; alternative:
      a textfile script parsing `vcgencmd get_throttled`, which also reports throttling).
- [ ] **Wear attribute IDs** depend on the vendor: compare 177/202/231/233 with `smartctl -A /dev/sdX` on each drive;
      check that 187/197/199 report plain counts in their raw value on your models.
- [ ] **Parity disk**: the SnapRAID parity file grows as the data disks do, so the free-space alerts will fire on it.
      If that gets noisy, add `mountpoint!~"<parity path>"` to the filesystem alerts.
- [ ] **MergerFS pool and its member disks**: both trigger the free-space alerts (the pool is `fuse.mergerfs`). Decide whether
      to alert on the pool, on the members (depends on the create policy / `minfreespace`), or on both.
- [ ] **node_exporter flags** on both hosts: `--collector.systemd` (systemd group in `host.yml`, `monitoring.yml`) and `--collector.textfile.directory`.
- [ ] **Unit names on quincy**: `MonitoringServiceNotRunning` matches `grafana-server|alertmanager|prometheus-alertmanager|docker`.
      Check with `systemctl list-units --type=service | grep -E 'grafana|alertmanager|docker'`.
- [ ] **Pi-hole container name** is `pihole` in the script (`PIHOLE_CONTAINER` in the .service); check with `docker ps`.
- [ ] **Swap on a Pi**: Raspberry Pi OS uses a 100 MB swap file or zram, so `PersistentSwapUsage` (> 80 %) may fire often;
      raise the threshold or remove it if it's noisy.
- [ ] **TSDB limit**: `PrometheusTSDBHighUsage` assumes 2 GB; check `--storage.tsdb.retention.size` on quincy.
- [ ] **Scrape Alertmanager** (`quincy:9093`): no longer optional since 2026-11-26, `AlertmanagerNotificationsFailing`,
      `AlertmanagerHeartbeatFailing` and `AlertmanagerConfigReloadFailed` need it. Optional: Grafana
      (`quincy:3000/metrics`), so `HostScrapeTargetDown` covers it (see "Scrape jobs" below).
- [x] ~~Check that the SnapRAID script sets `nas_snapraid_sync_timestamp_seconds` only after a successful sync~~:
      no such metrics existed (no exporter wrote `nas_snapraid_*`/`nas_mergerfs_*`). Resolved 2026-11-25, see below:
      `snapraid_sync_timestamp_seconds` is only set after a successful sync (or a run with no changes), and the error
      metric is `snapraid_status{type="errors_detected"}`, a 0/1 flag of the current `snapraid status`.
- [ ] **Notifications** (2026-11-26): set up Alertmanager on quincy following `prometheus-rules/README.md`, Part 2:
      Telegram bot + chat ID, SMTP app password, healthchecks.io check, secrets in `/etc/alertmanager/secrets/`,
      `alertmanager.example.yml` with the placeholders filled in (merge with the current `alertmanager.yml`).
      Check `amtool check-config`: an older Alertmanager may reject the `*_file` secret fields.
- [ ] **DNS on quincy**: check that quincy does not resolve only through its own Pi-hole; otherwise a Pi-hole outage
      also blocks the notification about it (README step 6).
- [ ] **Test the routes** with `amtool alert add` (critical -> Telegram + email, warning -> Telegram only; README step 8).
- [ ] **Watchdog**: after the routes work, install it as `watchdog.yml` (README step 9) and test a missed heartbeat
      by stopping Alertmanager for > 15 min (step 10).
- [ ] **Import the Grafana dashboard** (2026-11-27) on quincy (`prometheus-rules/README.md`, Part 3). Check that every
      panel loads without query errors (it was never loaded in a real Grafana), set the `Mount points` variable to the
      real pool and disk mounts, and save. Most panels stay empty until the SnapRAID exporters and `mergerfs-health`
      are deployed on vividy (items below).
- [ ] **Pi-hole dashboard** (2026-11-27): install the updated `pihole-health.sh` on quincy (response times), then
      import `grafana/pihole.json` (`prometheus-rules/README.md`, Part 4) and check that every panel loads.
- [ ] **Raspberry Pi dashboard** (2026-11-27): import `grafana/raspberry-pi.json` (Part 5) and check both hosts. Empty
      panels show which of the open metric checks above fail (thermal, `lcrit`, systemd collector, smartctl names,
      wear attribute IDs), so this doubles as that check.
- [ ] **Deploy the SnapRAID changes on vividy** (2026-11-25): `snapraid-sync.sh`, `snapraid.conf` and the four
      exporters, following `snapraid-script/readme.md` ("Installation on vividy"). The run of 2026-11-25 02:30 still
      used the old hook (no `jobs_exporter.py`), so `snapraid_jobs.prom` does not exist yet and `SnapRAIDSyncFailed`,
      `SnapRAIDSyncStale` and `SnapRAIDScrub*` have no data until then.
- [ ] **Install `mergerfs-health` on vividy** and set `MERGERFS_POOL` and `MERGERFS_BRANCHES` from `/etc/fstab`
      (`/mnt/storage` in the .service is a placeholder; a wrong pool makes `MergerFSNotMounted` fire). Branches
      `/mnt/dA /mnt/dB` are taken from the SnapRAID content file paths.
      Also set `SNAPRAID_PARITY` to the parity file(s) from `/etc/snapraid.conf` (`grep -E '^[0-9-]*parity' /etc/snapraid.conf`);
      `/mnt/parity/snapraid.parity` in the .service is a placeholder, a wrong path makes `SnapRAIDParityMissing` or
      `SnapRAIDParityFileMissing` fire (2026-11-27).
- [ ] **`SnapRAIDScrubFailed` assumes a scrub in every run** (`SCRUB_DELAYED_RUN=0`, current setting). If delayed
      scrubs are enabled, remove it and keep `SnapRAIDScrubStale`.
- [ ] After the first full run with the new exporters, check `curl -s vividy:9100/metrics | grep -E '^(snapraid|mergerfs)_'`
      and that `node_textfile_mtime_seconds{file=~".*snapraid_jobs.prom"}` exists (used by `SnapRAIDSyncFailed`).
- [ ] Optional, not added: network interface down/errors (`node_network_up`, `node_network_receive_errs_total`),
      high iowait during sync/scrub.
- [ ] Temperature limits (SSD 60/70 °C, Pi CPU 70/80 °C) are generic values; adjust to the datasheets/cooling.

## Update 2026-11-25: SnapRAID exporters and MergerFS collector

The NAS rules in `mergerfs-snapraid.yml` used metrics that nothing exported: no script wrote `nas_snapraid_*` or
`nas_mergerfs_*`, so the MergerFS/SnapRAID alerts could never fire and `NASMetricsMissing` would fire all the time.

### SnapRAID (`snapraid-script/`)

Details and install steps: `snapraid-script/readme.md`.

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

### MergerFS (`textfile-collector/mergerfs-health.sh`)

Runs every minute (systemd timer) on vividy, writes `mergerfs.prom`. Details: `textfile-collector/README.md`.
Metric prefix `mergerfs_` (renamed from `nas_mergerfs_` on 2026-11-26, to match `snapraid_*`).

| Metric | Check |
|---|---|
| `mergerfs_mounted{pool}` | pool mounted as `fuse.mergerfs`, read-write, answers `stat -f` within 10 s |
| `mergerfs_member_count` / `mergerfs_expected_member_count` | mounted / configured branches |
| `mergerfs_branch_mounted{branch}` | branch is on its own filesystem, not on `/` (a missing USB disk leaves an empty directory on the SD card, which MergerFS keeps writing to) |
| `mergerfs_branch_writable{branch}` | branch filesystem is read-write (`errors=remount-ro` after an ext4 error) |

No test writes to the pool. A USB disk that disappears while still mounted can look mounted; `SmartDeviceMissing` covers it.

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

Setup steps, configuration and troubleshooting: `prometheus-rules/README.md` (Part 2).
Configuration: `prometheus-rules/alertmanager.example.yml`.

| Alerts | Receiver | Channels | `repeat_interval` |
|---|---|---|---|
| `alertname="Watchdog"` (first route) | `heartbeat` | webhook to healthchecks.io (period 5 min, grace 10 min) | 5m |
| `severity="critical"` | `critical` | Telegram + email | 4h |
| `severity="warning"` and anything else | `telegram` | Telegram | 12h |

- Telegram (`telegram_configs`, built in): main channel, free, push on the phone. Email: second, independent path for
  critical alerts, so one broken channel (revoked token, changed SMTP password) does not silence them.
  Pushover/Discord/Slack/Teams are listed in the README as alternatives.
- Secrets are read from files (`bot_token_file`, `smtp_auth_password_file`, `url_file`) in
  `/etc/alertmanager/secrets/` (root:prometheus, 640); the README gives the inline fallback for an older Alertmanager.
- Telegram message uses `parse_mode: HTML` with only `alertname`, `severity`, `host` and the `summary`s; none of the
  current summaries contain `<`, `>` or `&`, which would make Telegram reject the message.
- Quiet hours for warnings (`time_intervals` / `mute_time_intervals`) are in the file, commented out.
- Inhibition rules: unchanged from the "Alertmanager" section below.

New rules in `monitoring.yml` (both need the `alertmanager` scrape job):

| Alert | Severity | Expression basis |
|---|---|---|
| AlertmanagerNotificationsFailing | critical | `increase(alertmanager_notifications_failed_total{integration!="webhook"}[15m]) > 0`; delivered through the other channel |
| AlertmanagerHeartbeatFailing | warning | same for `integration="webhook"` (the healthchecks.io ping); healthchecks.io itself reports missed pings too |

## Update 2026-11-27: Grafana dashboard (SnapRAID and MergerFS)

`prometheus-rules/grafana/snapraid-mergerfs.json`, "NAS storage: SnapRAID and MergerFS" (uid `nas-snapraid-mergerfs`,
Grafana 10+). Install (web UI import or file provisioning), panel list and empty-panel causes:
`prometheus-rules/README.md`, Part 3.

| Row | Panels |
|---|---|
| Overview | pool OK/FAIL, members mounted/configured, SnapRAID errors, sync interrupted, last run sync/scrub OK/FAIL, time since last sync/scrub, oldest scrubbed block, scrub coverage, changes at last sync, array files/used/free, job durations, age of the `snapraid_*.prom` files |
| MergerFS | state timeline of the pool and each branch (mounted, writable); node_exporter filesystem usage for `$mounts` |
| SnapRAID sync and scrub | duration and changed files per day (bars, `last_over_time(...[$__interval])` with a 1d minimum interval), scrub age, status flags timeline |
| SnapRAID array | usage per data disk, files per disk, fragmentation |
| SnapRAID SMART | per-disk table (merged instant queries), temperature and wear level over time |

- Thresholds and OK/FAIL expressions are the alert conditions (26 h sync, 7 d scrub, 30 d oldest block,
  `SnapRAIDSyncFailed`/`SnapRAIDScrubFailed` via `node_textfile_mtime_seconds` of `snapraid_jobs.prom`); each panel
  description names its alert. This is the Grafana panel for sync/scrub durations mentioned above instead of an alert.
- Variables: `datasource`, `host` (`label_values({__name__=~"snapraid_status|mergerfs_mounted"}, host)`),
  `mounts` (textbox, default `/mnt/.*`).
- Annotation "SnapRAID run finished": `changes(node_textfile_mtime_seconds{file=~".*snapraid_jobs.prom"}[2m]) > 0`.
- SnapRAID SMART columns SnapRAID can't read on the SSDs (errors, failure probability, maybe wear level) are empty;
  SSD health stays with smartctl_exporter (`ssd.yml`).
- The JSON was generated by a script that is not kept in the repo: edit the dashboard in Grafana, export it, and
  copy the JSON back.

## Update 2026-11-27: parity disk monitoring

The SnapRAID parity disk is not a MergerFS branch (adding it would let MergerFS put data files on it), so
`mergerfs-health.sh` had no check for it: an unmounted parity disk was only noticed when the next daily sync failed
(`SnapRAIDSyncFailed`), and a read-only one by the generic `FilesystemReadOnly`.

- New optional variable `SNAPRAID_PARITY` in `mergerfs-health.service`: parity **file** paths from the
  `parity`/`2-parity` lines of `/etc/snapraid.conf`, space-separated. Empty = no parity metrics (old behaviour).
- New metrics in `mergerfs.prom` (every minute), `snapraid_` prefix because the disk belongs to SnapRAID:

  | Metric | Check |
  |---|---|
  | `snapraid_parity_mounted{parity}` | directory of the parity file is on its own filesystem, not on `/` |
  | `snapraid_parity_writable{parity}` | that filesystem is read-write |
  | `snapraid_parity_file_present{parity}` | the parity file exists |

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
- Docs: `textfile-collector/README.md`, `snapraid-script/readme.md` (MergerFS collector, alert table),
  `prometheus-rules/README.md` (Part 3).

## Update 2026-11-27: Pi-hole dashboard and response times

`pihole-health.sh` only exported three 0/1 values, too little for a dashboard. It now also records the response
time of the two `dig` queries it already makes (no extra queries), from dig's ";; Query time: N msec":

| Metric | Meaning |
|---|---|
| `pihole_dns_response_seconds` | local query for `pi.hole`, answered by Pi-hole itself |
| `pihole_upstream_dns_response_seconds` | never-cached name, forwarded to the upstream servers |

Both are left out (no value, not 0) when the query gets no answer, like the SnapRAID exporters do for unknown values.
Tested with `dash`, a fake `docker` and real DNS (answering resolver: both times present; no resolver: both left out).
No new alert rule: slow upstream DNS is visible on the dashboard; an alert can be added later if it turns out useful.

Dashboard `prometheus-rules/grafana/pihole.json`, "Pi-hole" (uid `pihole-health`, Grafana 10+, default 24 h):

| Row | Panels |
|---|---|
| Status | container, DNS, upstream DNS (OK/FAIL as in `pihole.yml`), availability over the range, last local/upstream response time, `pihole.prom` age |
| History | state timeline, response times (mean/max/last), downtime minutes per hour |
| Host | quincy CPU, memory, CPU temperature (node_exporter) |

- Annotation "Host rebooted" (`changes(node_boot_time_seconds[2m]) > 0`).
- Query statistics (queries, blocked %, clients) are not included: they would need Pi-hole's API and a token.
- Same checks as the NAS dashboard (valid JSON, no overlapping panels, metric names match); not loaded in a real Grafana.
- Docs: `prometheus-rules/README.md` (Part 4), `textfile-collector/README.md` (metrics, expected output).

## Update 2026-11-27: Raspberry Pi dashboard (node_exporter + smartctl_exporter)

`prometheus-rules/grafana/raspberry-pi.json`, "Raspberry Pi: system and SSDs" (uid `rpi-node-smart`, Grafana 10+,
default 24 h), one host at a time (`host` variable from `node_uname_info`). Install and empty-panel causes:
`prometheus-rules/README.md`, Part 5.

| Row | Panels |
|---|---|
| Overview | exporters up, uptime, CPU temperature, undervoltage, clock sync, CPU/memory/root fs usage, load, cores, swap, failed units, textfile errors, OS, kernel |
| CPU and temperature | usage by mode (iowait), temperature, load vs. cores, frequency vs. maximum (throttling) |
| Memory | used / cache / free stacked, swap |
| Filesystems and disks | usage now and over time, throughput per disk, busy time |
| Network | traffic, errors and drops |
| System | failed systemd units table, NTP offset / maximum error |
| SSD health | per-SSD table (join on `device` of 12 instant queries), temperature, wear, error counters 5/197/187/199, exit status |

- Thresholds, label filters and expressions are taken from `host.yml` and `ssd.yml` (same `fstype` exclusion, same
  wear expression as `SSDWearHigh`, same attribute IDs), so the dashboard shows the alert conditions.
- smartctl_exporter metric names: `smartctl_device` (model_name, serial_number, firmware_version), `_smart_status`,
  `_temperature`, `_statistics`, `_attribute`, `_power_on_seconds`, `_capacity_bytes`, `_self_test_log_error_count`,
  `_smartctl_exit_status`; from the prometheus-community exporter, not checked against the installed version.
- Same checks as the other dashboards (valid JSON, no overlapping panels, balanced queries); not loaded in a real Grafana.

## Scrape jobs (`prometheus.yml`)

A job is one `scrape_configs` entry; its `job_name` becomes the `job` label. The rules don't depend on job names,
only on `host`. Example with the `host` label on every target:

```yaml
scrape_configs:
  - job_name: prometheus
    static_configs:
      - targets: ["localhost:9090"]
        labels: {host: quincy}
  - job_name: node
    static_configs:
      - targets: ["localhost:9100"]
        labels: {host: quincy}
      - targets: ["vividy:9100"]
        labels: {host: vividy}
  - job_name: smartctl
    static_configs:
      - targets: ["localhost:9633"]
        labels: {host: quincy}
      - targets: ["vividy:9633"]
        labels: {host: vividy}
  # optional
  - job_name: alertmanager
    static_configs:
      - targets: ["localhost:9093"]
        labels: {host: quincy}
  - job_name: grafana
    static_configs:
      - targets: ["localhost:3000"]
        labels: {host: quincy}
```

## Alertmanager (`alertmanager.yml`)

Since 2026-11-26 the complete configuration (these routes plus the Telegram/email receivers) is in
`prometheus-rules/alertmanager.example.yml`, with the setup steps in `prometheus-rules/README.md`. This section
keeps the reasoning behind grouping, inhibition and the heartbeat.

### Grouping and inhibition

```yaml
route:
  receiver: default                  # existing default receiver
  group_by: [alertname, host]
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 12h
  routes:
    - matchers: [alertname = "Watchdog"]   # must be the first child route, see below
      receiver: heartbeat
      group_wait: 0s
      group_interval: 1m
      repeat_interval: 5m
      continue: false

inhibit_rules:
  # Host down: mute all other alerts of the same host (target down, NAS metrics missing, ...).
  - source_matchers: [alertname = "HostUnreachable"]
    target_matchers: [alertname != "HostUnreachable"]
    equal: [host]
  # A critical alert mutes its warning counterpart for the same object.
  - source_matchers: [alertname = "FilesystemCritical"]
    target_matchers: [alertname = "FilesystemAlmostFull"]
    equal: [host, mountpoint]
  - source_matchers: [alertname = "SmartTemperatureCritical"]
    target_matchers: [alertname = "SmartTemperatureHigh"]
    equal: [host, device]
  - source_matchers: [alertname = "RaspberryPiCPUTemperatureCritical"]
    target_matchers: [alertname = "RaspberryPiCPUTemperatureHigh"]
    equal: [host]
```

### Watchdog heartbeat (Alertmanager -> HTTP ping)

`Watchdog` (`vector(1)`) fires all the time. Alertmanager sends it every few minutes as an HTTP POST
(`webhook_configs`) to the ping URL of an external monitoring service (healthchecks.io, Uptime Kuma push monitor,
Better Stack heartbeat, ...). If the pings stop (Prometheus, Alertmanager, quincy or the network is down), *that*
service notifies you. Watchdog must not reach the normal receivers (route above, `continue: false`).

```yaml
receivers:
  - name: heartbeat
    webhook_configs:
      - url: "https://hc-ping.com/<uuid>"            # or https://kuma.example/api/push/<token>?status=up
        # url_file: /etc/alertmanager/heartbeat-url  # keeps the secret URL out of the config (Alertmanager >= 0.25)
        send_resolved: false
```

How often it pings: Alertmanager re-sends a firing group only on `group_interval` ticks once `repeat_interval` has
passed, so with 1m/5m it pings about every 5-6 min. On the monitoring service set **period 5 min, grace 10 min**.

Steps:
1. Create the check on the monitoring service and test it by hand: `curl -fsS -X POST "<ping-url>"`.
   The service must accept **POST** (healthchecks.io and Better Stack do). If it accepts only GET, use the timer
   alternative below.
2. Add the route and receiver, then `amtool check-config alertmanager.yml` and reload Alertmanager.
3. `mv prometheus-rules/watchdog.yml.disabled prometheus-rules/watchdog.yml`, `promtool check rules`, reload Prometheus.
4. Check: `amtool alert query alertname=Watchdog` shows it firing; the service shows pings arriving;
   Alertmanager metric `alertmanager_notifications_failed_total{integration="webhook"}` stays at 0.
5. Test that a missed heartbeat is reported: stop Alertmanager for longer than period + grace and check that the service sends a notification.

Alternative when the service needs GET: a systemd timer or cron job on quincy that runs every
5 min and pings only while Watchdog is active in Alertmanager:

```sh
curl -fsS 'http://localhost:9093/api/v2/alerts?active=true&filter=alertname%3D%22Watchdog%22' \
  | grep -q '"alertname":"Watchdog"' && curl -fsS -m 10 --retry 3 '<ping-url>' >/dev/null
```

Difference: the timer checks that Prometheus delivers alerts to Alertmanager, but not that Alertmanager itself can
send notifications. The webhook route checks both.
