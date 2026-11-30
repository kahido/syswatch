# SnapRAID Prometheus Exporters

Python scripts that export SnapRAID metrics for Prometheus through the node_exporter
textfile collector. They are run by `snapraid-sync.sh` (based on
[snapraid-aio-script](https://github.com/auanasgheps/snapraid-aio-script)) at the end of the
daily SnapRAID job, and read the output of the `snapraid` commands that the job already ran,
so no `snapraid` command runs twice.

The MergerFS pool on the same NAS is monitored by a separate collector,
`../prometheus-rules/textfile-collector/mergerfs-health.sh` (see [MergerFS collector](#mergerfs-collector)).
The alert rules for both are in `../prometheus-rules/mergerfs-snapraid.yml`.

The scripts only run `snapraid` (or read files) and write `.prom` files: they do not download
or send anything.

## Contents

| File | What it does |
|---|---|
| `snapraid-sync.sh` | Daily SnapRAID job (diff, sync, scrub, report). Saves the raw `diff`, `status`, `smart` output and the time of each successful sync/scrub for the exporters. |
| `snapraid.conf` | Configuration of `snapraid-sync.sh` (not the SnapRAID configuration, that is `/etc/snapraid.conf`). |
| `diff_exporter.py` | `snapraid diff` → `snapraid_diff.prom` |
| `status_exporter.py` | `snapraid status` → `snapraid_status.prom` |
| `smart_exporter.py` | `snapraid smart` → `snapraid_smart.prom` |
| `jobs_exporter.py` | Last successful sync/scrub time and duration → `snapraid_jobs.prom` |

## How it works

```
snapraid-sync.sh (daily)
 ├─ start           delete the .out files of the previous run
 ├─ snapraid diff   ──tee──> SNAPRAID_METRICS_DIR/snapraid_diff.out     (changes before the sync)
 ├─ snapraid sync   success, or no changes ──> snapraid_sync.timestamp / .duration
 ├─ snapraid scrub  success ──> snapraid_scrub.timestamp / .duration
 ├─ snapraid smart  ──> snapraid_smart.out     (SMART_LOG=1)
 ├─ snapraid status ──> snapraid_status.out    (SNAP_STATUS=1, after sync and scrub)
 └─ after hook      *_exporter.py read these files ──> TEXTFILE_DIRECTORY/snapraid_*.prom
```

- **diff** is taken before the sync, so `snapraid_diff_files_total` are the changes the sync
  had to process that day (daily churn).
- **status** is the one taken after sync and scrub. `snapraid-sync.sh` also runs `snapraid status`
  twice before the sync (check that the previous sync completed, and look for zero sub-second
  timestamps), but that is the state before the job.
- **Sync/scrub times** are kept between runs (`*.timestamp`, `*.duration` are not deleted), so they
  always hold the last *successful* job. A run with no changes to sync counts as a successful sync
  (parity is up to date, only the timestamp is updated). A failed sync, a sync blocked by
  `DEL_THRESHOLD`/`UP_THRESHOLD`, or a delayed scrub keep the previous time.
- The `.prom` files are written once per run. node_exporter serves the last values until the next
  run; the age of a job is calculated in Prometheus: `time() - snapraid_sync_timestamp_seconds`.

## Installation on vividy

Paths used on vividy:

| What | Path |
|---|---|
| `snapraid-sync.sh` and its `snapraid.conf` | `/usr/local/sbin/` (the script reads `snapraid.conf` from its own directory) |
| Exporters | `/opt/snapraid-metrics/` |
| Saved command output and job times (`SNAPRAID_METRICS_DIR`) | `/var/lib/snapraid-metrics/` |
| node_exporter textfile directory (`--collector.textfile.directory`) | `/var/lib/node_exporter/` |

1. Check the textfile directory node_exporter reads (it must match `TEXTFILE_DIRECTORY` in
   `AFTER_HOOK_CMD` in `snapraid.conf`):
   ```bash
   pgrep -af 'node.exporter' | grep -o 'collector.textfile.directory[= ][^ ]*'
   # no output = the default; the Debian package (prometheus-node-exporter) sets it in
   # /etc/default/prometheus-node-exporter (ARGS)
   ```

2. Install the exporters:
   ```bash
   sudo install -d -m 755 /opt/snapraid-metrics
   sudo install -m 755 diff_exporter.py status_exporter.py smart_exporter.py jobs_exporter.py /opt/snapraid-metrics/
   ```

3. Install the job script and its configuration (back up the current ones first):
   ```bash
   sudo cp -a /usr/local/sbin/snapraid-sync.sh /usr/local/sbin/snapraid-sync.sh.bak
   sudo cp -a /usr/local/sbin/snapraid.conf /usr/local/sbin/snapraid.conf.bak
   sudo install -m 755 snapraid-sync.sh /usr/local/sbin/
   sudo install -m 644 snapraid.conf /usr/local/sbin/
   ```
   If you keep your own `snapraid.conf`, copy these settings into it instead (see
   [Configuration](#configuration)): `SNAPRAID_METRICS_DIR`, `SMART_LOG=1`, `SNAP_STATUS=1`,
   `CUSTOM_HOOK=1`, `AFTER_HOOK_NAME`, `AFTER_HOOK_CMD`.

4. Check that `/etc/snapraid.conf` (`SNAPRAID_CONF`) is the array configuration. The exporters
   only read saved output, but `snapraid` itself uses `/etc/snapraid.conf` when an exporter is run
   on its own without `SNAPRAID_INPUT_FILE`.

5. Run the job once (or wait for the next scheduled run) and check the result:
   ```bash
   sudo /usr/local/sbin/snapraid-sync.sh
   ls -l /var/lib/snapraid-metrics/ /var/lib/node_exporter/snapraid_*.prom
   curl -s localhost:9100/metrics | grep '^snapraid_'
   ```
   The report (email or `/tmp/snapRAID.out`) ends with the `### Custom Hook - [Prometheus metrics]`
   section: every exporter prints `Successfully wrote metrics to ...` or an error.

6. Remove the cron entries of the old setup, if any (the exporters must no longer run on their own
   every 15 minutes: they would run `snapraid` again):
   ```bash
   sudo crontab -l | grep _exporter.py
   ```

7. Install the MergerFS collector and the alert rules, see [MergerFS collector](#mergerfs-collector)
   and [Alert rules](#alert-rules).

## Configuration

### snapraid.conf (snapraid-sync.sh)

```bash
# Raw command output and job times for the exporters. Must survive a reboot (not /tmp),
# because the job times are kept between runs. Empty = disabled.
SNAPRAID_METRICS_DIR="/var/lib/snapraid-metrics"

SMART_LOG=1     # runs `snapraid smart`, needed for snapraid_smart.out
SNAP_STATUS=1   # runs `snapraid status`, needed for snapraid_status.out

CUSTOM_HOOK=1
AFTER_HOOK_NAME="Prometheus metrics"
AFTER_HOOK_CMD="export TEXTFILE_DIRECTORY=/var/lib/node_exporter; \
SNAPRAID_INPUT_FILE=$SNAPRAID_METRICS_DIR/snapraid_diff.out /opt/snapraid-metrics/diff_exporter.py; \
SNAPRAID_INPUT_FILE=$SNAPRAID_METRICS_DIR/snapraid_status.out /opt/snapraid-metrics/status_exporter.py; \
SNAPRAID_INPUT_FILE=$SNAPRAID_METRICS_DIR/snapraid_smart.out /opt/snapraid-metrics/smart_exporter.py; \
SNAPRAID_METRICS_DIR=$SNAPRAID_METRICS_DIR /opt/snapraid-metrics/jobs_exporter.py"
```

`SNAPRAID_METRICS_DIR` must be set above the hook in the file: `AFTER_HOOK_CMD` is in double
quotes, so `$SNAPRAID_METRICS_DIR` is replaced when the configuration is read.

Files in `SNAPRAID_METRICS_DIR`:

| File | Written | Deleted |
|---|---|---|
| `snapraid_diff.out` | every run, before the sync | at the start of each run |
| `snapraid_status.out` | every run, after sync and scrub (`SNAP_STATUS=1`) | at the start of each run |
| `snapraid_smart.out` | every run (`SMART_LOG=1`) | at the start of each run |
| `snapraid_sync.timestamp` | successful sync, or no changes to sync | never |
| `snapraid_sync.duration` | successful sync | never |
| `snapraid_scrub.timestamp`, `snapraid_scrub.duration` | successful scrub | never |

A job is successful when `snapraid-sync.sh` finds its "Everything OK"/"Nothing to do" marker
(`SYNC -`/`SCRUB -`) in the output, the same check the script uses for its own warnings.

### Exporter environment variables

| Variable | Used by | Default |
|---|---|---|
| `TEXTFILE_DIRECTORY` | all exporters, directory for the `.prom` files | `/var/lib/prometheus/node_exporter` |
| `SNAPRAID_INPUT_FILE` | `diff_`, `status_`, `smart_exporter.py`: read this file instead of running `sudo snapraid <command>` | not set (run the command) |
| `SNAPRAID_METRICS_DIR` | `jobs_exporter.py`: directory with the `*.timestamp`/`*.duration` files | `/var/lib/snapraid-metrics` |

When an exporter fails (no input, parse error), it prints the error and does not write its
`.prom` file, so node_exporter keeps serving the previous values; the `SnapRAIDMetricsStale`
alert catches that.

## Metrics

Examples from vividy (2 data SSDs + 1 parity SSD, SnapRAID v14.4).

### Job metrics (`jobs_exporter.py`, `snapraid_jobs.prom`)
```
# HELP snapraid_sync_timestamp_seconds Unix time of the last successful SnapRAID sync (or a run with no changes to sync, parity up to date)
# TYPE snapraid_sync_timestamp_seconds gauge
snapraid_sync_timestamp_seconds 1795570208

# HELP snapraid_scrub_timestamp_seconds Unix time of the last successful SnapRAID scrub
# TYPE snapraid_scrub_timestamp_seconds gauge
snapraid_scrub_timestamp_seconds 1795570407

# HELP snapraid_scrub_duration_seconds Duration of the last successful SnapRAID scrub job
# TYPE snapraid_scrub_duration_seconds gauge
snapraid_scrub_duration_seconds 199
```
`snapraid_sync_duration_seconds` appears after the first run that actually syncs. A metric is left
out until its job succeeded once.

### SMART metrics (`smart_exporter.py`, `snapraid_smart.prom`)
```
# HELP snapraid_disk_temperature_celsius Current temperature of the disk
# TYPE snapraid_disk_temperature_celsius gauge
snapraid_disk_temperature_celsius{device="/dev/sda",serial="590015449",name="d1"} 31
snapraid_disk_temperature_celsius{device="/dev/sdb",serial="590015254",name="d2"} 31
snapraid_disk_temperature_celsius{device="/dev/sdd",serial="590015448",name="parity"} 30

# HELP snapraid_disk_power_on_days Total number of days the disk has been powered on
# TYPE snapraid_disk_power_on_days counter
snapraid_disk_power_on_days{device="/dev/sda",serial="590015449",name="d1"} 180
...

# HELP snapraid_disk_error_count Total number of errors detected on the disk
# TYPE snapraid_disk_error_count counter

# HELP snapraid_disk_failure_probability_percent Estimated probability of disk failure in the next year (not available for SSDs)
# TYPE snapraid_disk_failure_probability_percent gauge

# HELP snapraid_disk_wear_level_percent SSD wear level reported by SMART
# TYPE snapraid_disk_wear_level_percent gauge

# HELP snapraid_disk_size_bytes Size of the disk in bytes
# TYPE snapraid_disk_size_bytes gauge
snapraid_disk_size_bytes{device="/dev/sda",serial="590015449",name="d1"} 2000000000000
...

# HELP snapraid_array_failure_probability_percent Probability that at least one disk will fail in the next year (SSDs not included)
# TYPE snapraid_array_failure_probability_percent gauge
snapraid_array_failure_probability_percent 0
```
- Values SnapRAID does not know are left out instead of reported as 0: `-` (e.g. error count and
  wear level of these SSDs) and `SSD` in the FP column (SnapRAID has no failure model for SSDs).
  So for an SSD array, `snapraid_array_failure_probability_percent` is always 0.
- Both table layouts are supported: 8 columns (before SnapRAID 13) and 9 columns with
  "Wear Level" (SnapRAID 13+).
- SSD health alerts use smartctl_exporter (`../prometheus-rules/ssd.yml`), not these metrics.

### Status metrics (`status_exporter.py`, `snapraid_status.prom`)
```
# HELP snapraid_disk_files_total Number of files on each disk
# TYPE snapraid_disk_files_total gauge
snapraid_disk_files_total{name="d1"} 6870
snapraid_disk_files_total{name="d2"} 41147

# HELP snapraid_disk_fragmented_files Number of fragmented files on each disk
# TYPE snapraid_disk_fragmented_files gauge
snapraid_disk_fragmented_files{name="d1"} 10
snapraid_disk_fragmented_files{name="d2"} 11

# HELP snapraid_disk_excess_fragments Number of excess fragments on each disk
# TYPE snapraid_disk_excess_fragments gauge
snapraid_disk_excess_fragments{name="d1"} 20
snapraid_disk_excess_fragments{name="d2"} 54

# HELP snapraid_disk_space_bytes Disk space information in bytes
# TYPE snapraid_disk_space_bytes gauge
snapraid_disk_space_bytes{name="d1",type="used"} 267000000000
snapraid_disk_space_bytes{name="d1",type="free"} 1775000000000
snapraid_disk_space_bytes{name="d2",type="used"} 258000000000
snapraid_disk_space_bytes{name="d2",type="free"} 1779000000000

# HELP snapraid_array_files_total Total number of files in the array
# TYPE snapraid_array_files_total gauge
snapraid_array_files_total 48017

# HELP snapraid_array_fragmented_files_total Total number of fragmented files in the array
# TYPE snapraid_array_fragmented_files_total gauge
snapraid_array_fragmented_files_total 21

# HELP snapraid_array_excess_fragments_total Total number of excess fragments in the array
# TYPE snapraid_array_excess_fragments_total gauge
snapraid_array_excess_fragments_total 74

# HELP snapraid_array_space_bytes Array space information in bytes
# TYPE snapraid_array_space_bytes gauge
snapraid_array_space_bytes{type="used"} 525000000000
snapraid_array_space_bytes{type="free"} 3555000000000

# HELP snapraid_scrub_age_days Age of blocks in days
# TYPE snapraid_scrub_age_days gauge
snapraid_scrub_age_days{type="oldest"} 20
snapraid_scrub_age_days{type="median"} 10
snapraid_scrub_age_days{type="newest"} 0

# HELP snapraid_scrub_coverage_ratio Ratio of array that has been scrubbed (0.0-1.0)
# TYPE snapraid_scrub_coverage_ratio gauge
snapraid_scrub_coverage_ratio 1.0

# HELP snapraid_status Various status indicators
# TYPE snapraid_status gauge
snapraid_status{type="sync_in_progress"} 0
snapraid_status{type="zero_subsecond_timestamps"} 0
snapraid_status{type="rehash_needed"} 0
snapraid_status{type="errors_detected"} 0
```
`snapraid_status` is taken after the job, so `sync_in_progress` 1 means the sync was interrupted.

### Diff metrics (`diff_exporter.py`, `snapraid_diff.prom`)
```
# HELP snapraid_diff_files_total Number of files in each state
# TYPE snapraid_diff_files_total gauge
snapraid_diff_files_total{state="equal"} 48017
snapraid_diff_files_total{state="added"} 0
snapraid_diff_files_total{state="removed"} 0
snapraid_diff_files_total{state="updated"} 0
snapraid_diff_files_total{state="moved"} 0
snapraid_diff_files_total{state="copied"} 0
snapraid_diff_files_total{state="relocated"} 0
snapraid_diff_files_total{state="restored"} 0

# HELP snapraid_diff_has_differences Whether there are any differences (0=no, 1=yes)
# TYPE snapraid_diff_has_differences gauge
snapraid_diff_has_differences 0
```
`relocated` is printed by SnapRAID 14+; with older versions it is 0.

## MergerFS collector

`../prometheus-rules/textfile-collector/mergerfs-health.sh`, run every minute by
`mergerfs-health.timer`, writes `mergerfs.prom` (also described, together with the Pi-hole
collector, in `../prometheus-rules/textfile-collector/README.md`):

| Metric | Meaning |
|---|---|
| `mergerfs_mounted{pool}` | 1 = the pool is mounted as `fuse.mergerfs`, read-write, and answers `stat -f` within 10 s |
| `mergerfs_member_count{pool}` | number of branches (member disks) that are mounted |
| `mergerfs_expected_member_count{pool}` | number of configured branches (`MERGERFS_BRANCHES`) |
| `mergerfs_branch_mounted{branch}` | 1 = the branch is on its own filesystem, not on `/` |
| `mergerfs_branch_writable{branch}` | 1 = that filesystem is mounted read-write |
| `snapraid_parity_mounted{parity}` | 1 = the directory of the parity file is on its own filesystem, not on `/` (only with `SNAPRAID_PARITY`) |
| `snapraid_parity_writable{parity}` | 1 = that filesystem is mounted read-write |
| `snapraid_parity_file_present{parity}` | 1 = the parity file exists |

- The parity disk is not a MergerFS branch (MergerFS would put data files on it), so it is listed
  separately in `SNAPRAID_PARITY`: the parity file paths from the `parity`/`2-parity` lines of
  `/etc/snapraid.conf`. The collector checks the file's directory (a missing file must not look
  like a missing disk) and then the file itself. These metrics have the `snapraid_` prefix because
  the parity disk belongs to SnapRAID, but they are written to `mergerfs.prom` every minute.
- When a member disk is not mounted, its branch is only an empty directory on the SD card.
  MergerFS keeps using it and may write new files there, so the collector checks that every branch
  is on a filesystem other than `/`.
- A disk mounted with `errors=remount-ro` becomes read-only after a filesystem error:
  `mergerfs_branch_writable` 0.
- The collector does not write test files to the pool (no extra writes, nothing for SnapRAID to see).
- A USB disk that disappears while still mounted can look mounted; `SmartDeviceMissing` in
  `ssd.yml` catches that.
- Needs `findmnt` (util-linux) and `timeout`/`stat` (coreutils), installed on Raspberry Pi OS. Runs
  as root (writes to the textfile directory).

Example:
```
mergerfs_mounted{pool="/mnt/storage"} 1
mergerfs_member_count{pool="/mnt/storage"} 2
mergerfs_expected_member_count{pool="/mnt/storage"} 2
mergerfs_branch_mounted{branch="/mnt/dA"} 1
mergerfs_branch_mounted{branch="/mnt/dB"} 1
mergerfs_branch_writable{branch="/mnt/dA"} 1
mergerfs_branch_writable{branch="/mnt/dB"} 1
snapraid_parity_mounted{parity="/mnt/parity/snapraid.parity"} 1
snapraid_parity_writable{parity="/mnt/parity/snapraid.parity"} 1
snapraid_parity_file_present{parity="/mnt/parity/snapraid.parity"} 1
```

### Installation on vividy

1. Find the pool mount point and its branches in the mergerfs line of `/etc/fstab`
   (`<branches> <mount point> fuse.mergerfs <options>`):
   ```bash
   grep mergerfs /etc/fstab
   findmnt -t fuse.mergerfs
   ```
   and the parity files in the SnapRAID configuration:
   ```bash
   grep -E '^[0-9-]*parity' /etc/snapraid.conf
   ```

2. Install the script and the systemd units:
   ```bash
   cd ../prometheus-rules/textfile-collector
   sudo install -m 755 mergerfs-health.sh /usr/local/bin/
   sudo install -m 644 mergerfs-health.service mergerfs-health.timer /etc/systemd/system/
   ```

3. Set the pool and branches (space-separated, no spaces in paths) and the textfile directory.
   `/mnt/storage` in the unit file is a placeholder: with a wrong pool path, `MergerFSNotMounted` fires.
   ```bash
   sudoedit /etc/systemd/system/mergerfs-health.service
   ```
   ```ini
   Environment=TEXTFILE_DIR=/var/lib/node_exporter
   Environment=MERGERFS_POOL=/mnt/storage
   Environment="MERGERFS_BRANCHES=/mnt/dA /mnt/dB"
   Environment="SNAPRAID_PARITY=/mnt/parity/snapraid.parity"
   ```
   With a glob in fstab (e.g. `/mnt/d*`), list the directories it matches. `SNAPRAID_PARITY` takes
   the parity **file** paths (not the mount points), space-separated; `/mnt/parity/snapraid.parity`
   is a placeholder, with a wrong path `SnapRAIDParityMissing` or `SnapRAIDParityFileMissing` fires.

4. Enable the timer and check the output:
   ```bash
   sudo systemctl daemon-reload
   sudo systemctl enable --now mergerfs-health.timer
   sudo systemctl start mergerfs-health.service
   systemctl status mergerfs-health.service --no-pager
   cat /var/lib/node_exporter/mergerfs.prom
   ```
   All values should be 1, and `member_count` equal to `expected_member_count`.

## Alert rules

`../prometheus-rules/mergerfs-snapraid.yml` (loaded by Prometheus on quincy):

| Alert | Severity | Fires when |
|---|---|---|
| `MergerFSNotMounted` | critical | the pool is not mounted, read-only, or does not respond |
| `MergerFSMemberMissing` | critical | a branch is not mounted (names the branch) |
| `MergerFSMemberReadOnly` | critical | a branch filesystem is read-only |
| `SnapRAIDParityMissing` | critical | a parity disk is not mounted (names the parity file) |
| `SnapRAIDParityReadOnly` | critical | a parity filesystem is read-only |
| `SnapRAIDParityFileMissing` | critical | the parity disk is mounted but the parity file is missing |
| `SnapRAIDSyncFailed` | critical | the last run ended without a successful sync (failed, or blocked by the thresholds) |
| `SnapRAIDSyncStale` | critical | no successful sync for 26 h (the job did not run or did not finish) |
| `SnapRAIDScrubFailed` | critical | the last run ended without a successful scrub (assumes `SCRUB_DELAYED_RUN=0`) |
| `SnapRAIDScrubStale` | warning | no successful scrub for 7 days |
| `SnapRAIDScrubBehind` | warning | the oldest scrubbed block is older than 30 days |
| `SnapRAIDErrors` | critical | `snapraid status` reports errors |
| `SnapRAIDSyncInterrupted` | critical | `snapraid status` after the job shows an unfinished sync |
| `SnapRAIDManyFilesRemoved` | warning | ≥ 100 files removed before the sync (same as `DEL_THRESHOLD`) |
| `SnapRAIDMetricsStale` | warning | a `snapraid_*.prom` file is older than 26 h (an exporter failed or the job did not run) |
| `NASMetricsMissing` | warning | no `mergerfs_mounted` or `snapraid_status` metric at all |

`SnapRAIDSyncFailed`/`SnapRAIDScrubFailed` compare the job times with the time the run ended:
`node_textfile_mtime_seconds` of `snapraid_jobs.prom`, which the hook writes at the end of every run.
`mergerfs.prom` is checked by `TextfileMetricsStale` (1 h) in `host.yml`, which skips the daily
`snapraid_*.prom` files.

Install on quincy (adjust the rules directory to `rule_files` in `prometheus.yml`):
```bash
promtool check rules mergerfs-snapraid.yml host.yml
sudo install -m 644 mergerfs-snapraid.yml host.yml /etc/prometheus/rules/
sudo systemctl reload prometheus      # or: curl -X POST localhost:9090/-/reload
```

Grafana dashboard for all SnapRAID and MergerFS metrics: `../prometheus-rules/grafana/snapraid-mergerfs.json`,
install steps in `../prometheus-rules/README.md` (Part 3).

Example queries:
```promql
time() - snapraid_sync_timestamp_seconds             # seconds since the last successful sync
snapraid_sync_duration_seconds                       # how long the last sync took
sum(snapraid_diff_files_total{state!="equal"})       # changes processed by the daily sync
1 - snapraid_disk_space_bytes{type="free"} / ignoring(type) sum without(type) (snapraid_disk_space_bytes)   # disk usage ratio
```

## Testing

The exporters can parse saved output instead of running SnapRAID, e.g. the `.out` files of a run
(on vividy in `/var/lib/snapraid-metrics/`):

```bash
mkdir -p /tmp/prom-test
for e in diff status smart; do
  SNAPRAID_INPUT_FILE=/var/lib/snapraid-metrics/snapraid_$e.out TEXTFILE_DIRECTORY=/tmp/prom-test ./${e}_exporter.py
done
SNAPRAID_METRICS_DIR=/var/lib/snapraid-metrics TEXTFILE_DIRECTORY=/tmp/prom-test ./jobs_exporter.py
cat /tmp/prom-test/*.prom
```

Or capture new output (needs root, as `snapraid` does):
```bash
sudo snapraid smart > /tmp/smart.out
SNAPRAID_INPUT_FILE=/tmp/smart.out TEXTFILE_DIRECTORY=/tmp/prom-test ./smart_exporter.py
```

MergerFS collector, writing to a test directory:
```bash
sudo TEXTFILE_DIR=/tmp/prom-test MERGERFS_POOL=/mnt/storage MERGERFS_BRANCHES="/mnt/dA /mnt/dB" \
  ../prometheus-rules/textfile-collector/mergerfs-health.sh
cat /tmp/prom-test/mergerfs.prom
```

## Troubleshooting

| Symptom | Check |
|---|---|
| A `snapraid_*.prom` file is not updated | The `### Custom Hook - [Prometheus metrics]` section of the job report; `ls -l /var/lib/snapraid-metrics/`. A missing `.out` file: `SMART_LOG`/`SNAP_STATUS` is not 1, or the job stopped before the end. |
| `Error parsing line: ...` from `smart_exporter.py` | A `snapraid smart` table layout that is not supported yet: send the `snapraid_smart.out` file. |
| No `snapraid_sync_timestamp_seconds` | No sync succeeded since installing (also check `SNAPRAID_METRICS_DIR` is set and survives reboots). |
| `MergerFSNotMounted` right after installing | Wrong `MERGERFS_POOL` in `mergerfs-health.service`; compare with `findmnt -t fuse.mergerfs`. |
| Metrics not in Prometheus | `TEXTFILE_DIRECTORY`/`TEXTFILE_DIR` differ from node_exporter's `--collector.textfile.directory`; `curl -s localhost:9100/metrics \| grep node_textfile_scrape_error`. |

## Important caveats

The exporters were first written quickly with the help of Claude and later fixed against real
SnapRAID v14.4 output from vividy (SSD-only array). Other SnapRAID versions or HDD arrays may print
lines they do not handle yet: check the hook output after updating SnapRAID.
