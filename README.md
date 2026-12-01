# syswatch

Monitoring for two Raspberry Pis: a NAS (SnapRAID + MergerFS on USB SSDs) and a monitoring Pi that also
runs Pi-hole. Prometheus collects the metrics, Alertmanager sends alerts by Telegram and email, Grafana shows
the dashboards, and an external heartbeat reports when the monitoring Pi itself is down.

| Host (`host` label) | Role | Runs |
|---|---|---|
| **quincy** | monitoring Pi, boots from SSD | Prometheus, Alertmanager, Grafana, node_exporter, smartctl_exporter, Pi-hole (Docker), `pihole-health` |
| **vividy** | NAS Pi, boots from SD card | node_exporter, smartctl_exporter (both HTTPS + basic auth), MergerFS, SnapRAID v14.4 with its daily job and exporters, `mergerfs-health` |

```
vividy: node_exporter (+ snapraid_*.prom, mergerfs.prom), smartctl_exporter --HTTPS--.
quincy: node_exporter (+ pihole.prom), smartctl_exporter ---------------------------+--> Prometheus (quincy)
                                                                                         |  rules: prometheus/rules/*.yml
                                                                     Grafana <-----------+--> Alertmanager (quincy)
                                                                                                |-- critical --> Telegram + email
                                                                                                |-- warning  --> Telegram
                                                                                                '-- Watchdog --> healthchecks.io
                                                                                                                  '-- pings stop --> you
```

## Repository layout

| Path | Contents | Installed to |
|---|---|---|
| `prometheus/prometheus.yml` | Prometheus configuration: scrape jobs with the `host` label, rules, Alertmanager | quincy `/etc/prometheus/` |
| `prometheus/rules/*.yml` | alert rules (`host`, `ssd`, `mergerfs-snapraid`, `pihole`, `monitoring`) | quincy `/etc/prometheus/rules/` |
| `prometheus/rules/*.yml.disabled` | `Watchdog` heartbeat and `TestAlert`, enabled during the notification setup | quincy, when needed |
| `prometheus/alertmanager.example.yml` | Alertmanager configuration with placeholders | quincy `/etc/prometheus/alertmanager.yml` |
| `exporters/*.{quincy,vividy}.service` | systemd units of node_exporter and smartctl_exporter, per host | `/etc/systemd/system/` |
| `scripts/pihole-health.sh`, `scripts/mergerfs-health.sh` | textfile collectors (quincy, vividy) | `/usr/local/bin/` |
| `systemd/*-health.{service,timer}` | run the textfile collectors every minute | `/etc/systemd/system/` |
| `scripts/snapraid-sync.sh`, `scripts/snapraid.conf` | daily SnapRAID job and its configuration | vividy `/usr/local/sbin/` |
| `scripts/*_exporter.py` | SnapRAID exporters, run by the job's after hook | vividy `/opt/snapraid-metrics/` |
| `grafana/dashboards/*.json` | Grafana dashboards | quincy Grafana (import or provisioning) |
| `docs/` | setup guides and design notes, see below | |
| `Makefile`, `.githooks/`, `.github/workflows/` | validation, see [Development](#development) | |

## Documentation

| Document | Read it for |
|---|---|
| [docs/prometheus-rules-notifications.md](docs/prometheus-rules-notifications.md) | deploying the Prometheus config and rules; setting up Alertmanager, Telegram, email and the heartbeat step by step; testing and troubleshooting notifications |
| [docs/textfile-collectors.md](docs/textfile-collectors.md) | `pihole-health` and `mergerfs-health`: metrics, configuration, install, troubleshooting |
| [docs/snapraid-exporters.md](docs/snapraid-exporters.md) | the daily SnapRAID job, its exporters and metrics, and the NAS alert rules |
| [docs/grafana-dashboards.md](docs/grafana-dashboards.md) | the three dashboards: contents, import, panels without data |
| [docs/design-notes.md](docs/design-notes.md) | why the rules look the way they do: review findings, fixed bugs, design decisions, change history |

## Deployment order

Commands in the docs are run from the root of this repository, on the host named in the step.

1. **Exporters** on both hosts: install the node_exporter and smartctl_exporter binaries to `/usr/local/bin/`
   and the units from `exporters/`. On vividy they listen on `10.1.77.5` with TLS and basic auth
   (`/etc/node_exporter/web-config.yml`); Prometheus on quincy needs `/etc/prometheus/ca.crt` and
   `/etc/prometheus/vividy_node_exporter.password`.
2. **Textfile collectors**: `pihole-health` on quincy, `mergerfs-health` on vividy
   ([textfile-collectors.md](docs/textfile-collectors.md)).
3. **SnapRAID job and exporters** on vividy ([snapraid-exporters.md](docs/snapraid-exporters.md)).
4. **Prometheus config and rules** on quincy ([prometheus-rules-notifications.md, Part 1](docs/prometheus-rules-notifications.md#part-1-deploy-the-prometheus-configuration-and-rules)).
5. **Alertmanager and notifications** on quincy ([Part 2](docs/prometheus-rules-notifications.md#part-2-notifications-alertmanager)).
6. **Grafana dashboards** ([grafana-dashboards.md](docs/grafana-dashboards.md)).

## Conventions

- **`host` label**: set per target in `prometheus.yml`, used by every rule, the Alertmanager grouping and the
  dashboards (not `instance`). Rules don't set it, except `absent()` alerts, which have no source series.
- **`severity` label**: every rule has `critical` (act now) or `warning` (look soon); Alertmanager routes on it.
  `Watchdog` has `severity: none` and only goes to the heartbeat.
- **Textfile directory**: `/var/lib/node_exporter` on both hosts (`--collector.textfile.directory` in
  `exporters/node-exporter.*.service`). The collectors (`TEXTFILE_DIR`) and the SnapRAID hook
  (`TEXTFILE_DIRECTORY`) must write there.
- **Reading metrics**: on quincy, `curl -s localhost:9100/metrics` (node_exporter) and `localhost:9633`
  (smartctl_exporter). vividy's exporters need TLS and the password; from quincy:
  ```bash
  curl -s --cacert /etc/prometheus/ca.crt -u prometheus https://nas.khdo:9100/metrics   # 9633: smartctl_exporter
  ```
  On vividy itself, the textfile metrics can be read directly: `cat /var/lib/node_exporter/*.prom`.

## Development

```bash
git config core.hooksPath .githooks   # once per clone: run `make validate` before every commit
make help                             # list targets
make validate                         # promtool check rules + config (amtool check-config is commented out)
make lint                             # shellcheck scripts/*.sh, yamllint prometheus/
```
Needs `promtool`, `amtool`, `shellcheck`, `yamllint` (Debian: `prometheus`, `prometheus-alertmanager`,
`shellcheck`, `yamllint`). The GitHub workflow `.github/workflows/validate.yml` runs `make validate`,
`make lint` and gitleaks on every push to `main` and on pull requests.

The dashboards were generated by scripts that are not kept here. To change one, edit it in Grafana,
export it (**Share** -> **Export** -> **Save to file**) and replace the JSON in `grafana/dashboards/`.

## Open items

Not yet done or checked on the real hosts. Remove an item when it is done.

### Deploy

- [ ] **Validate** with `make validate lint` where the tools are installed (never run so far: `promtool`,
      `amtool` and the linters were not available where the files were written).
- [ ] **Prometheus** (quincy): install `prometheus/prometheus.yml` and the rules, check `http://quincy:9090/targets`
      (every target UP, with its `host` label) and `/rules` (Part 1).
- [ ] **Notifications** (quincy): Telegram bot and chat ID, SMTP app password, healthchecks.io check, secrets in
      `/etc/alertmanager/secrets/`, `alertmanager.example.yml` with the placeholders filled in (Part 2, steps 0-5).
      An older Alertmanager may reject the `*_file` secret fields (`amtool check-config`).
- [ ] **DNS on quincy** must not depend only on its own Pi-hole, otherwise a Pi-hole outage also blocks the
      notification about it (Part 2, step 6).
- [ ] **Test the routes** with `amtool alert add` (critical -> Telegram + email, warning -> Telegram; step 8),
      then enable **Watchdog** and test a missed heartbeat by stopping Alertmanager for > 15 min (steps 9-10).
- [ ] **SnapRAID job and exporters** (vividy): `snapraid-sync.sh`, `snapraid.conf` and the four exporters.
      Until the first run with `jobs_exporter.py`, `snapraid_jobs.prom` does not exist and `SnapRAIDSyncFailed`,
      `SnapRAIDSyncStale` and `SnapRAIDScrub*` have no data. After it, check that `snapraid_*` metrics and
      `node_textfile_mtime_seconds{file=~".*snapraid_jobs.prom"}` exist.
- [ ] **`mergerfs-health`** (vividy): check `MERGERFS_POOL` (`/mnt/pool`), `MERGERFS_BRANCHES` (`/mnt/dA /mnt/dB`)
      against the mergerfs line in `/etc/fstab`, and set `SNAPRAID_PARITY` to the parity file(s) from
      `grep -E '^[0-9-]*parity' /etc/snapraid.conf` (`/mnt/parity/snapraid.parity` is a placeholder). Wrong paths
      make `MergerFSNotMounted`, `SnapRAIDParityMissing` or `SnapRAIDParityFileMissing` fire.
- [ ] **`pihole-health`** (quincy): install the current script (response times); check the container name with
      `docker ps` (`PIHOLE_CONTAINER`, default `pihole`).
- [ ] **Dashboards**: import all three, check that every panel loads without query errors (never loaded in a real
      Grafana), set `Mount points` on the NAS dashboard. Empty panels on the Raspberry Pi dashboard answer several
      checks below (thermal, undervoltage, systemd, SMART names, wear attributes).

### Check on the hosts

- [ ] **systemd collector filter**: `--collector.systemd.unit-include` limits the units node_exporter reports.
      quincy includes `(pihole|prometheus|grafana|prometheus-alertmanager).service`, but `MonitoringServiceNotRunning`
      watches `grafana-server`, `alertmanager`, `prometheus-alertmanager` and `docker`: `grafana-server.service` and
      `docker.service` are not reported, so the alert can't fire for them. vividy includes
      `(mergerfs|snapraid).service|snapraid.timer`, so `SystemdUnitFailed` doesn't see the SnapRAID job unless its
      unit has exactly that name, nor `mergerfs-health.service`. Align the regexes with the real unit names
      (`systemctl list-units --type=service,timer`), or remove the filter.
- [ ] **SMART over USB**: `smartctl -a -d sat /dev/sdX` on both Pis. If the USB-SATA bridge doesn't pass SMART
      through, `SmartctlReadFailed` fires permanently and the other SMART alerts get no data.
- [ ] **smartctl_exporter metric and label names** exist (a wrong name means the alert never fires):
      `smartctl_device_statistics`, `self_test_log_error_count`, `smartctl_exit_status`, `serial_number`,
      `attribute_id="5|187|197|199"`.
- [ ] **Raspberry Pi metrics** exist on both hosts: `node_thermal_zone_temp`, `node_hwmon_in_lcrit_alarm_volts`,
      `node_timex_sync_status`. Without `lcrit` (no `rpi_volt` hwmon driver), undervoltage needs a textfile
      script parsing `vcgencmd get_throttled` (which also reports throttling).
- [ ] **Wear attribute IDs** are vendor-specific: compare 177/202/231/233 with `smartctl -A /dev/sdX` on each
      drive; check that 187/197/199 report plain counts in their raw value.
- [ ] **TSDB limit**: `PrometheusTSDBHighUsage` assumes 2 GB; check `--storage.tsdb.retention.size` on quincy.

### Decide / tune

- [ ] **Parity disk free space**: the parity file grows with the data disks, so the free-space alerts will fire on
      it. If noisy, add `mountpoint!~"<parity path>"` to the filesystem alerts.
- [ ] **MergerFS pool and members** both trigger the free-space alerts (the pool is `fuse.mergerfs`); decide whether
      to alert on the pool, the members (depends on the create policy / `minfreespace`), or both.
- [ ] **`SnapRAIDScrubFailed` assumes a scrub in every run** (`SCRUB_DELAYED_RUN=0`). With delayed scrubs, remove
      it and keep `SnapRAIDScrubStale`.
- [ ] **Swap**: Raspberry Pi OS uses a 100 MB swap file or zram, so `PersistentSwapUsage` (> 80 %) may be noisy.
- [ ] **Temperature limits** (SSD 60/70 °C, Pi CPU 70/80 °C) are generic; adjust to the datasheets and cooling.
- [ ] **Optional**: scrape Grafana (`localhost:3000/metrics`) so `HostScrapeTargetDown` covers it; alerts on
      network interface errors or iowait during sync/scrub (not added).

## License

MIT, see [LICENSE](LICENSE).
