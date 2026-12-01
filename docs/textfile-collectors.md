# Textfile collectors

Small scripts that check something node_exporter cannot see by itself and write the result as a
`.prom` file for the node_exporter textfile collector. Each one is run every minute by a systemd
timer.

| Collector | Host | Files | Writes | Checks | Alert rules |
|---|---|---|---|---|---|
| `pihole-health` | quincy | `scripts/pihole-health.sh`, `systemd/pihole-health.{service,timer}` | `pihole.prom` | Pi-hole Docker container, local and upstream DNS | `prometheus/rules/pihole.yml` |
| `mergerfs-health` | vividy | `scripts/mergerfs-health.sh`, `systemd/mergerfs-health.{service,timer}` | `mergerfs.prom` | MergerFS pool, its member disks, and the SnapRAID parity disks | `prometheus/rules/mergerfs-snapraid.yml` |

The SnapRAID metrics on vividy are not written here: they come from the daily SnapRAID job, see
[snapraid-exporters.md](snapraid-exporters.md). Dashboards: [grafana-dashboards.md](grafana-dashboards.md).

Both scripts:
- write to a temporary file and rename it, so node_exporter never reads a half-written file
  (the collector ignores files that don't end in `.prom`);
- run as root through their systemd service (they write to the textfile directory);
- only read local state and write the `.prom` file: they don't send anything anywhere.

If a script stops running, node_exporter keeps serving the last values and the alerts based on
them would never fire. `TextfileMetricsStale` in `host.yml` alerts when a `.prom` file is older
than 1 hour, and the `*MetricsMissing` alerts fire when the metrics are not exported at all.

## Textfile directory

`TEXTFILE_DIR` in the `.service` file must be node_exporter's `--collector.textfile.directory`:
`/var/lib/node_exporter` on both hosts (`exporters/node-exporter.*.service`), which is also the scripts' default.
Check on the host:
```bash
pgrep -af 'node.exporter' | grep -o 'collector.textfile.directory[= ][^ ]*'
```

## pihole-health (quincy)

Pi-hole runs in Docker, so systemd cannot see it.

| Metric | Check | Alert |
|---|---|---|
| `pihole_container_running` | `docker inspect` says the container is running | `PiHoleContainerDown` (critical) |
| `pihole_dns_up` | any DNS reply (NOERROR, NXDOMAIN, ...) to `pi.hole` from `PIHOLE_DNS` | `PiHoleDNSDown` (critical, not while the container is down) |
| `pihole_upstream_dns_up` | a unique, never cached name resolves: NOERROR/NXDOMAIN = upstream answered, SERVFAIL/timeout = upstream unreachable | `PiHoleUpstreamDNSDown` (warning) |
| `pihole_dns_response_seconds` | response time of the `pi.hole` query (dig "Query time"); left out when there is no answer | (dashboard) |
| `pihole_upstream_dns_response_seconds` | response time of the never-cached query (Pi-hole + upstream servers); left out when it fails | (dashboard) |
| (no metrics) | `absent(pihole_dns_up)` | `PiHoleMetricsMissing` (warning) |

Configuration (`Environment=` in `pihole-health.service`):

| Variable | Default | Meaning |
|---|---|---|
| `TEXTFILE_DIR` | `/var/lib/node_exporter` | node_exporter textfile directory |
| `PIHOLE_CONTAINER` | `pihole` | Docker container name |
| `PIHOLE_DNS` | `127.0.0.1` | DNS server address to query |

Needs `docker` and `dig`. The response times come from the two `dig` queries the script already makes
(no extra queries); dig reports whole milliseconds.

Grafana dashboard: [Pi-hole](grafana-dashboards.md#pi-hole).

### Install on quincy
```bash
sudo apt install bind9-dnsutils        # dig
sudo install -m 755 scripts/pihole-health.sh /usr/local/bin/
sudo install -m 644 systemd/pihole-health.service systemd/pihole-health.timer /etc/systemd/system/
sudoedit /etc/systemd/system/pihole-health.service   # check TEXTFILE_DIR / PIHOLE_CONTAINER
sudo systemctl daemon-reload
sudo systemctl enable --now pihole-health.timer
sudo systemctl start pihole-health.service
cat /var/lib/node_exporter/pihole.prom
```
Expected: the three `*_up`/`*_running` metrics 1, and both `*_response_seconds` present, e.g.:
```
pihole_container_running 1
pihole_dns_up 1
pihole_upstream_dns_up 1
pihole_dns_response_seconds 0.002
pihole_upstream_dns_response_seconds 0.035
```

## mergerfs-health (vividy)

| Metric | Check | Alert |
|---|---|---|
| `mergerfs_mounted{pool}` | the pool is mounted as `fuse.mergerfs`, read-write, and answers `stat -f` within 10 s | `MergerFSNotMounted` (critical) |
| `mergerfs_member_count{pool}` | number of branches (member disks) that are mounted | (dashboards) |
| `mergerfs_expected_member_count{pool}` | number of configured branches (`MERGERFS_BRANCHES`) | (dashboards) |
| `mergerfs_branch_mounted{branch}` | the branch is on its own filesystem, not on `/` | `MergerFSMemberMissing` (critical) |
| `mergerfs_branch_writable{branch}` | that filesystem is mounted read-write | `MergerFSMemberReadOnly` (critical) |
| `snapraid_parity_mounted{parity}` | the directory of the parity file is on its own filesystem, not on `/` | `SnapRAIDParityMissing` (critical) |
| `snapraid_parity_writable{parity}` | that filesystem is mounted read-write | `SnapRAIDParityReadOnly` (critical) |
| `snapraid_parity_file_present{parity}` | the parity file exists | `SnapRAIDParityFileMissing` (critical, only while the disk is mounted) |
| (no metrics) | `absent(mergerfs_mounted)` | `NASMetricsMissing` (warning) |

- When a member disk is not mounted, its branch is only an empty directory on the SD card.
  MergerFS keeps using it and may write new files there, so every branch is checked to be on a
  filesystem other than `/`. A branch may also be a subdirectory of a disk (e.g. `/mnt/dA/data`).
- A disk mounted with `errors=remount-ro` becomes read-only after a filesystem error, while the
  pool still looks mounted: `mergerfs_branch_writable` 0.
- The SnapRAID parity disk is not a MergerFS branch (MergerFS would put data files on it). With
  `SNAPRAID_PARITY` set, the script checks it the same way as the branches, plus that the parity file
  exists. It checks the file's directory for the mount, because `findmnt` fails for a path that does not
  exist: a deleted parity file must not look like a missing disk. The parity metrics have the
  `snapraid_` prefix (the disk belongs to SnapRAID) but are in `mergerfs.prom`, updated every minute.
- Every filesystem access has a 10 s timeout, so a hung FUSE or USB mount cannot block the script.
- No test files are written to the pool (no extra writes, nothing for SnapRAID to see).
- A USB disk that disappears while still mounted can look mounted; `SmartDeviceMissing` in
  `ssd.yml` catches that.

Configuration (`Environment=` in `mergerfs-health.service`):

| Variable | Default | Meaning |
|---|---|---|
| `TEXTFILE_DIR` | `/var/lib/node_exporter` | node_exporter textfile directory |
| `MERGERFS_POOL` | (required) | MergerFS mount point (`/mnt/pool` in the unit file). |
| `MERGERFS_BRANCHES` | (required) | Branch directories, space-separated, no spaces in paths. With a glob in fstab (e.g. `/mnt/d*`), list the directories it matches. |
| `SNAPRAID_PARITY` | (empty: no parity metrics) | Parity **files**, space-separated, as in the `parity` / `2-parity` lines of `/etc/snapraid.conf`. `/mnt/parity/snapraid.parity` in the unit file is a placeholder. |

The script stops with an error if `MERGERFS_POOL` or `MERGERFS_BRANCHES` is not set.
Needs `findmnt` (util-linux), `timeout` and `stat` (coreutils), all part of Raspberry Pi OS.

Example output:
```
# HELP mergerfs_mounted 1 if the MergerFS pool is mounted read-write and responds.
# TYPE mergerfs_mounted gauge
mergerfs_mounted{pool="/mnt/pool"} 1
# HELP mergerfs_member_count Number of MergerFS branches (member disks) that are mounted.
# TYPE mergerfs_member_count gauge
mergerfs_member_count{pool="/mnt/pool"} 2
# HELP mergerfs_expected_member_count Number of configured MergerFS branches.
# TYPE mergerfs_expected_member_count gauge
mergerfs_expected_member_count{pool="/mnt/pool"} 2
# HELP mergerfs_branch_mounted 1 if the branch is on its own mounted filesystem (not the root filesystem).
# TYPE mergerfs_branch_mounted gauge
mergerfs_branch_mounted{branch="/mnt/dA"} 1
mergerfs_branch_mounted{branch="/mnt/dB"} 1
# HELP mergerfs_branch_writable 1 if the filesystem of the branch is mounted read-write.
# TYPE mergerfs_branch_writable gauge
mergerfs_branch_writable{branch="/mnt/dA"} 1
mergerfs_branch_writable{branch="/mnt/dB"} 1
# HELP snapraid_parity_mounted 1 if the parity file's directory is on its own mounted filesystem (not the root filesystem).
# TYPE snapraid_parity_mounted gauge
snapraid_parity_mounted{parity="/mnt/parity/snapraid.parity"} 1
# HELP snapraid_parity_writable 1 if the filesystem of the parity file is mounted read-write.
# TYPE snapraid_parity_writable gauge
snapraid_parity_writable{parity="/mnt/parity/snapraid.parity"} 1
# HELP snapraid_parity_file_present 1 if the SnapRAID parity file exists.
# TYPE snapraid_parity_file_present gauge
snapraid_parity_file_present{parity="/mnt/parity/snapraid.parity"} 1
```

### Install on vividy

1. Find the pool and its branches in the mergerfs line of `/etc/fstab`
   (`<branches> <mount point> fuse.mergerfs <options>`, branches separated by `:`):
   ```bash
   grep mergerfs /etc/fstab
   findmnt -t fuse.mergerfs
   ```
   and the parity files in the SnapRAID configuration (`parity <file>`, `2-parity <file>`, ...):
   ```bash
   grep -E '^[0-9-]*parity' /etc/snapraid.conf
   ```

2. Install the script and the systemd units:
   ```bash
   sudo install -m 755 scripts/mergerfs-health.sh /usr/local/bin/
   sudo install -m 644 systemd/mergerfs-health.service systemd/mergerfs-health.timer /etc/systemd/system/
   ```

3. Set the pool, the branches, the parity files and the textfile directory. A wrong pool path makes
   `MergerFSNotMounted` fire; `/mnt/parity/snapraid.parity` is a placeholder, a wrong parity path makes
   `SnapRAIDParityMissing` or `SnapRAIDParityFileMissing` fire.
   ```bash
   sudoedit /etc/systemd/system/mergerfs-health.service
   ```
   ```ini
   Environment=TEXTFILE_DIR=/var/lib/node_exporter
   Environment=MERGERFS_POOL=/mnt/pool
   Environment="MERGERFS_BRANCHES=/mnt/dA /mnt/dB"
   Environment="SNAPRAID_PARITY=/mnt/parity/snapraid.parity"
   ```

4. Enable the timer and check the output:
   ```bash
   sudo systemctl daemon-reload
   sudo systemctl enable --now mergerfs-health.timer
   sudo systemctl start mergerfs-health.service
   systemctl status mergerfs-health.service --no-pager
   cat /var/lib/node_exporter/mergerfs.prom
   ```
   Expected: all values 1, and `member_count` equal to `expected_member_count`.

## Testing

Run a collector by hand, writing to a test directory instead of the real one:
```bash
mkdir -p /tmp/prom-test
sudo TEXTFILE_DIR=/tmp/prom-test MERGERFS_POOL=/mnt/pool MERGERFS_BRANCHES="/mnt/dA /mnt/dB" \
  SNAPRAID_PARITY=/mnt/parity/snapraid.parity scripts/mergerfs-health.sh     # vividy
sudo TEXTFILE_DIR=/tmp/prom-test scripts/pihole-health.sh                     # quincy
cat /tmp/prom-test/*.prom
```

Check that node_exporter serves the metrics and can read the files (on quincy; for vividy use the HTTPS
command from [Reading metrics](../README.md#conventions)):
```bash
curl -s localhost:9100/metrics | grep -E '^(mergerfs|snapraid_parity|pihole)_'
curl -s localhost:9100/metrics | grep -E '^node_textfile_(scrape_error|mtime_seconds)'
```

## Troubleshooting

| Symptom | Check |
|---|---|
| `.prom` file missing or not updated | `systemctl list-timers '*-health*'`, `systemctl status <name>-health.service`, `journalctl -u <name>-health.service` |
| `MERGERFS_POOL: set MERGERFS_POOL ...` in the journal | `MERGERFS_POOL`/`MERGERFS_BRANCHES` not set in the `.service` file |
| `MergerFSNotMounted` right after installing | Wrong `MERGERFS_POOL`; compare with `findmnt -t fuse.mergerfs` |
| `MergerFSMemberMissing` for a disk that is mounted | Branch path differs from fstab (check spelling, trailing parts); `findmnt --target <branch>` must not show `/` |
| `SnapRAIDParityMissing` for a disk that is mounted | `SNAPRAID_PARITY` must be the parity file from `/etc/snapraid.conf`; `findmnt --target <directory of the file>` must not show `/` |
| `SnapRAIDParityFileMissing` | `ls -l <parity file>`; a typo in `SNAPRAID_PARITY`, or another disk mounted at the parity mount point |
| No `snapraid_parity_*` metrics | `SNAPRAID_PARITY` not set in the `.service` file (`systemctl daemon-reload` after editing) |
| `pihole_dns_up` 0 while Pi-hole works | `dig @127.0.0.1 pi.hole` on quincy; set `PIHOLE_DNS` if Pi-hole listens on another address |
| Metrics not in Prometheus | `TEXTFILE_DIR` differs from `--collector.textfile.directory`; `node_textfile_scrape_error` is 1 for a malformed file |
