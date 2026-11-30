# Prometheus rules and notifications (quincy + vividy)

Alert rules for two Raspberry Pis, and the Alertmanager setup that delivers them by Telegram and email.

| Host (`host` label) | Role | Runs |
|---|---|---|
| **quincy** | monitoring Pi | Prometheus, Alertmanager, Grafana, node_exporter, smartctl_exporter, Pi-hole (Docker) |
| **vividy** | NAS Pi | node_exporter (+ textfile collector), smartctl_exporter, MergerFS, SnapRAID |

```
vividy, quincy exporters --scrape--> Prometheus (quincy) --rules *.yml--> Alertmanager (quincy)
                                                                           |-- critical --> Telegram + email
                                                                           |-- warning  --> Telegram
                                                                           '-- Watchdog --> healthchecks.io (heartbeat)
                                                                                              '-- pings stop --> email/Telegram
```

## Files

| File | Contents | Applies to |
|---|---|---|
| `host.yml` | availability, Raspberry Pi hardware, filesystems, memory, systemd, textfile collector | every host |
| `ssd.yml` | SMART health of SATA SSDs (smartctl_exporter) | every host |
| `mergerfs-snapraid.yml` | MergerFS pool, SnapRAID sync/scrub/status | vividy |
| `pihole.yml` | Pi-hole container and DNS | quincy |
| `monitoring.yml` | Prometheus and Alertmanager self-monitoring, monitoring services | quincy |
| `watchdog.yml.disabled` | always-firing `Watchdog` heartbeat; enable in step 9 below | quincy |
| `test.yml.disabled` | always-firing `TestAlert`, to test delivery end to end | |
| `alertmanager.example.yml` | Alertmanager configuration: routes, receivers, inhibition | quincy |
| `grafana/snapraid-mergerfs.json` | Grafana dashboard for the SnapRAID and MergerFS metrics, see Part 3 | quincy (Grafana) |
| `grafana/pihole.json` | Grafana dashboard for the Pi-hole health metrics, see Part 4 | quincy (Grafana) |
| `grafana/raspberry-pi.json` | Grafana dashboard for node_exporter and smartctl_exporter on both Pis, see Part 5 | quincy (Grafana) |
| `textfile-collector/` | `pihole-health.sh` (quincy), `mergerfs-health.sh` (vividy), see its `README.md` | |

The SnapRAID metrics come from the daily SnapRAID job on vividy: `../snapraid-script/readme.md`.

Every alert has a `severity` label: `critical` (act now) or `warning` (look at it soon). `Watchdog` has
`severity: none` and is routed only to the heartbeat. The routing in Alertmanager depends on these values.

---

## Part 1: Deploy the rules on quincy

Paths below are for the Debian packages (`prometheus`, `prometheus-alertmanager`). With upstream binaries,
use the paths from your systemd units (`systemctl cat prometheus alertmanager`).

1. Copy the rule files (not the `.disabled` ones, not `alertmanager.example.yml`):
   ```bash
   sudo install -d /etc/prometheus/rules
   sudo install -m 644 host.yml ssd.yml mergerfs-snapraid.yml pihole.yml monitoring.yml /etc/prometheus/rules/
   ```

2. In `/etc/prometheus/prometheus.yml`, load them, send alerts to Alertmanager, and give every target a
   `host` label (the rules and the Alertmanager grouping use `host`, not `instance`):
   ```yaml
   rule_files:
     - /etc/prometheus/rules/*.yml

   alerting:
     alertmanagers:
       - static_configs:
           - targets: ["localhost:9093"]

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
     # Needed for AlertmanagerNotificationsFailing / AlertmanagerConfigReloadFailed:
     - job_name: alertmanager
       static_configs:
         - targets: ["localhost:9093"]
           labels: {host: quincy}
   ```

3. Check and reload:
   ```bash
   promtool check config /etc/prometheus/prometheus.yml   # also checks the rule files
   sudo systemctl reload prometheus
   ```
   Then open `http://quincy:9090/rules` (all groups listed, no errors) and `http://quincy:9090/targets`
   (all targets UP, each with its `host` label).

---

## Part 2: Notifications (Alertmanager)

### Channels

| Channel | Used for | Why |
|---|---|---|
| **Telegram** | critical + warning | built into Alertmanager (`telegram_configs`), free, instant push on the phone |
| **Email** | critical | independent second path and a written record |
| **healthchecks.io** | `Watchdog` heartbeat | the only thing that reports quincy itself (or Prometheus/Alertmanager) being down |

Two channels for critical alerts: if one breaks (revoked bot token, changed SMTP password), the other one
still delivers, including `AlertmanagerNotificationsFailing`, which reports the broken channel.

Other options, all built into Alertmanager: **Pushover** (one-time ~$5; priority 2 can sound an alarm
even when the phone is in Do Not Disturb, which Telegram can't), **Discord**, **Slack**, **Microsoft Teams**.
Add one as another `*_configs` entry in the `critical` receiver.

### Routing (`alertmanager.example.yml`)

| Alerts | Receiver | Sent to | Repeated while firing |
|---|---|---|---|
| `alertname="Watchdog"` | `heartbeat` | healthchecks.io webhook | every ~5 min (that is the heartbeat) |
| `severity="critical"` | `critical` | Telegram + email | every 4 h |
| `severity="warning"` | `telegram` | Telegram | every 12 h |
| anything else | `telegram` | Telegram | every 12 h |

- Alerts are grouped by `alertname` and `host`: one message per alert type and host, sent 30 s after the first
  alert (`group_wait`), new alerts in the group after 5 min (`group_interval`).
- `send_resolved: true`: you also get a message when the alert ends.
- Inhibition: while `HostUnreachable` fires, all other alerts of that host are muted; a `*Critical` alert mutes
  its warning counterpart (`FilesystemAlmostFull`, `SmartTemperatureHigh`, `RaspberryPiCPUTemperatureHigh`).
- Optional quiet hours for warnings: uncomment `time_intervals` and `mute_time_intervals` in the file.
  Muted warnings are not queued: if one is still firing at 07:00, it is sent then.

### Step-by-step setup

#### 0. Check the Alertmanager installation on quincy

```bash
alertmanager --version 2>/dev/null || prometheus-alertmanager --version
systemctl cat prometheus-alertmanager alertmanager 2>/dev/null | grep -E 'ExecStart|User|config.file'
```
Note the service name, the config file (`--config.file`; Debian: `/etc/prometheus/alertmanager.yml`) and the
user it runs as (Debian: `prometheus`). The commands below use the Debian names; replace them if yours differ.

`amtool` (part of the Alertmanager package) needs the Alertmanager address. Set it once:
```bash
mkdir -p ~/.config/amtool
echo 'alertmanager.url: http://localhost:9093' > ~/.config/amtool/config.yml
```

#### 1. Telegram bot and chat ID

1. In Telegram, open a chat with `@BotFather`, send `/newbot`, choose a name and a username ending in `bot`.
   BotFather replies with the **bot token** (`123456789:AA...`).
2. Open a chat with your new bot and send it any message (a bot can't write to you first).
3. Get your **chat ID**:
   ```bash
   curl -s "https://api.telegram.org/bot<TOKEN>/getUpdates" | grep -o '"chat":{"id":-\?[0-9]*'
   ```
   For a group chat (several people): add the bot to the group, send a message in the group, run the same
   command; group IDs are negative.
4. Test it:
   ```bash
   curl -s "https://api.telegram.org/bot<TOKEN>/sendMessage" -d chat_id=<CHAT_ID> -d text="test from quincy"
   ```

#### 2. Email (SMTP account)

Use an account that only sends alerts, or your own. For Gmail:
1. Turn on 2-step verification (Google Account -> Security).
2. Create an **app password** (Google Account -> Security -> App passwords). Alertmanager uses this 16-character
   password, not the account password.
3. SMTP server `smtp.gmail.com:587`, STARTTLS (`smtp_require_tls: true`), user = the full address.

Other providers: use their SMTP host, port 587 and an app/SMTP password. `smtp_from` must be an address the
account may send as, otherwise the provider rejects or spam-filters the mail.

#### 3. healthchecks.io heartbeat

1. Create a free account at https://healthchecks.io and a check named e.g. `quincy alerting`.
2. Schedule: **Period 5 minutes, Grace 10 minutes**.
3. Under *Integrations*, set how healthchecks.io notifies you (email is on by default; Telegram is available too).
4. Copy the **ping URL** (`https://hc-ping.com/<uuid>`) and test it; the check must turn green:
   ```bash
   curl -fsS -X POST "https://hc-ping.com/<uuid>"
   ```

Uptime Kuma (push monitor) or Better Stack (heartbeat) work the same way, as long as they accept a POST.

#### 4. Store the secrets on quincy

```bash
sudo install -d -m 750 -o root -g prometheus /etc/alertmanager/secrets
printf '%s' '<BOT_TOKEN>'         | sudo tee /etc/alertmanager/secrets/telegram-token >/dev/null
printf '%s' '<SMTP_APP_PASSWORD>' | sudo tee /etc/alertmanager/secrets/smtp-password  >/dev/null
printf '%s' 'https://hc-ping.com/<uuid>' | sudo tee /etc/alertmanager/secrets/heartbeat-url >/dev/null
sudo chown root:prometheus /etc/alertmanager/secrets/*
sudo chmod 640 /etc/alertmanager/secrets/*
```
`prometheus` is the group of the user Alertmanager runs as (step 0). `printf '%s'` writes no trailing
newline. To keep the secrets out of the shell history, run `set +o history` first and `set -o history` after (bash).

#### 5. Install the configuration

1. Back up the current file: `sudo cp /etc/prometheus/alertmanager.yml /etc/prometheus/alertmanager.yml.bak`
2. Copy `alertmanager.example.yml` over it, or merge it into it if the current file has receivers you want
   to keep.
3. Replace the placeholders:

   | Placeholder | Value |
   |---|---|
   | `<sender>@gmail.com` (twice) | SMTP account address (`smtp_from`, `smtp_auth_username`) |
   | `smtp.gmail.com:587` | your SMTP server, if not Gmail |
   | `<chat-id>` | Telegram chat ID from step 1, as a number |
   | `<recipient>@example.com` | where the critical alerts go |
   | `Europe/Warsaw` | your time zone, only if you enable quiet hours |

4. Check and reload:
   ```bash
   amtool check-config /etc/prometheus/alertmanager.yml
   sudo systemctl reload prometheus-alertmanager
   journalctl -u prometheus-alertmanager -n 20 --no-pager   # "Completed loading of configuration file"
   ```

If `amtool check-config` reports an unknown field such as `bot_token_file`, `smtp_auth_password_file` or
`url_file`, your Alertmanager is too old for secrets in files. Either upgrade it, or put the value inline
(`bot_token:`, `smtp_auth_password:`, `url:`) and protect the config file instead:
`sudo chown root:prometheus <file>; sudo chmod 640 <file>`.

#### 6. Make sure quincy can resolve names without Pi-hole

Alertmanager must resolve `api.telegram.org`, the SMTP server and `hc-ping.com`. If quincy uses only its own
Pi-hole container as DNS server, a Pi-hole outage also stops the notification about it.
```bash
cat /etc/resolv.conf; resolvectl status 2>/dev/null | grep -i 'dns servers'
```
If the only server is `127.0.0.1` (or quincy's own address), add a second one, e.g. `1.1.1.1`, in the network
configuration (NetworkManager: `sudo nmcli con mod <connection> +ipv4.dns 1.1.1.1`, then `sudo nmcli con up <connection>`;
dhcpcd: `static domain_name_servers=127.0.0.1 1.1.1.1` in `/etc/dhcpcd.conf`).

#### 7. Load the new rules

`monitoring.yml` contains `AlertmanagerNotificationsFailing` (critical: Telegram or email delivery fails)
and `AlertmanagerHeartbeatFailing` (warning: the healthchecks.io ping fails). Both need the `alertmanager`
scrape job from Part 1.
```bash
sudo install -m 644 monitoring.yml /etc/prometheus/rules/
promtool check rules /etc/prometheus/rules/*.yml
sudo systemctl reload prometheus
```

#### 8. Test both routes

Send fake alerts directly to Alertmanager (no rule changes needed):
```bash
amtool alert add NotifyTestCritical severity=critical host=quincy --annotation=summary="critical route test"
amtool alert add NotifyTestWarning  severity=warning  host=quincy --annotation=summary="warning route test"
amtool alert query
```
Expected after ~30 s:
- `NotifyTestCritical`: Telegram message **and** email;
- `NotifyTestWarning`: Telegram message only.

Alerts added with `amtool` resolve by themselves after `resolve_timeout` (5 min); then the "RESOLVED" messages arrive.
To test the whole chain including Prometheus, copy `test.yml.disabled` to `/etc/prometheus/rules/test.yml`,
reload Prometheus, wait for the warning on Telegram, then delete the file and reload again.

If nothing arrives:
```bash
journalctl -u prometheus-alertmanager --since "10 min ago" | grep -i -E 'error|notify'
curl -s localhost:9093/metrics | grep alertmanager_notifications_failed_total
```

#### 9. Enable the Watchdog heartbeat

Only after step 5 (otherwise Watchdog goes to Telegram every 12 h instead of to the heartbeat):
```bash
sudo install -m 644 watchdog.yml.disabled /etc/prometheus/rules/watchdog.yml
promtool check rules /etc/prometheus/rules/watchdog.yml
sudo systemctl reload prometheus
amtool alert query alertname=Watchdog            # firing
```
Within ~10 min the healthchecks.io check shows pings arriving every ~5-6 min.

#### 10. Test that an outage is reported

```bash
sudo systemctl stop prometheus-alertmanager
# wait > 15 min (period 5 + grace 10): healthchecks.io must notify you
sudo systemctl start prometheus-alertmanager
# the check turns green again with the next ping
```

### Changing things later

| Change | Where |
|---|---|
| Who gets email | `to:` in the `critical` receiver (comma-separated for several addresses) |
| Warnings also by email | add an `email_configs` entry to the `telegram` receiver |
| Reminder frequency | `repeat_interval` on the route (`4h` critical, `12h` default) |
| Silence an alert during maintenance | `amtool silence add alertname=<Name> host=<host> --duration=2h --comment="maintenance"`, or the web UI `http://quincy:9093` |
| New rule | must have `severity: critical` or `severity: warning`, and alerts should carry a `host` label |

Always run `amtool check-config` / `promtool check rules` before reloading: a broken file is not loaded, and the
old configuration stays active (`AlertmanagerConfigReloadFailed` / `PrometheusConfigReloadFailed` fire).

### Troubleshooting

| Symptom | Cause / check |
|---|---|
| Nothing arrives, `amtool alert query` shows the alert | Delivery problem: `journalctl -u prometheus-alertmanager`, `alertmanager_notifications_failed_total` |
| Alert firing in Prometheus (`:9090/alerts`) but not in `amtool alert query` | Prometheus can't reach Alertmanager: `alerting:` section in `prometheus.yml`; `PrometheusNotificationsFailing` |
| Telegram `401 Unauthorized` | Wrong bot token (or trailing newline in the token file: write it with `printf '%s'`) |
| Telegram `400 Bad Request: chat not found` | Wrong `chat_id`, or you never sent the bot a message |
| Telegram `400 Bad Request: can't parse entities` | An alert summary contains `<`, `>` or `&` (`parse_mode: HTML`); remove them from the rule annotation |
| Email `535 Authentication failed` | Account password instead of an app password, or wrong username |
| Email not received, no error | Spam folder; `smtp_from` must be the sending account's address |
| `dial tcp: lookup ... no such host` | DNS on quincy, see step 6 |
| healthchecks.io reports "down" while all works | Watchdog not loaded (step 9), or the `heartbeat` route is not the first route |
| Same alert notified again and again | Expected every `repeat_interval` while it fires; silence it or fix the cause |

---

## Part 3: Grafana dashboard (SnapRAID and MergerFS)

`grafana/snapraid-mergerfs.json`: dashboard "NAS storage: SnapRAID and MergerFS" (uid `nas-snapraid-mergerfs`).
Needs Grafana 10 or newer and the Prometheus data source on quincy.

### What it shows

| Row | Panels |
|---|---|
| Overview | MergerFS pool OK/FAIL, member disks mounted/configured, SnapRAID errors, sync interrupted, last run sync/scrub OK/FAIL, time since last sync/scrub; oldest scrubbed block, scrub coverage, changes at last sync, array files/used/free, last sync/scrub duration, age of the SnapRAID `.prom` files |
| MergerFS | state timeline of the pool, every branch (mounted, writable) and every SnapRAID parity disk (mounted, writable, parity file present; only with `SNAPRAID_PARITY` set); filesystem usage of the mount points matching the `Mount points` variable |
| SnapRAID sync and scrub | sync/scrub duration per day, files changed per day by state (added, removed, ...), scrub age (oldest/median/newest), status flags timeline |
| SnapRAID array | usage per data disk, files per disk, fragmentation |
| SnapRAID SMART | table per disk (temperature, power-on days, errors, wear level, failure probability, size), temperature and wear level over time |

- The colors use the same limits as the alert rules: e.g. "Since last sync" turns red after 26 h
  (`SnapRAIDSyncStale`), "Last run: sync" FAIL is the `SnapRAIDSyncFailed` condition, "Oldest scrubbed block" is
  yellow from 25 and red from 30 days (`SnapRAIDScrubBehind`). Each panel's description (the (i) icon) names its alert.
- The SnapRAID metrics change once a day (after the job), so most SnapRAID graphs are steps, and the per-day panels
  show one bar per day. The default time range is 30 days. The MergerFS metrics update every minute.
- An annotation "SnapRAID run finished" marks every run on the graphs (when `snapraid_jobs.prom` is rewritten).
- SMART columns that SnapRAID can't read are empty (on the SSDs: errors, failure probability, and the wear level if
  it shows `-`). For full SSD health use the smartctl_exporter data (`ssd.yml` alerts).

Variables at the top:

| Variable | Default | Meaning |
|---|---|---|
| Data source | first Prometheus data source | choose another if you have several |
| Host | hosts that export `snapraid_status` or `mergerfs_mounted` (vividy) | |
| Mount points (regex) | `/mnt/.*` | filesystems in the "Filesystem usage" panel; set it to your pool and disk mount points, e.g. `/mnt/storage\|/mnt/d[AB]` |

### Import (web UI)

1. Copy `grafana/snapraid-mergerfs.json` to the computer with the browser.
2. Grafana (`http://quincy:3000`) -> **Dashboards** -> **New** -> **Import** -> **Upload dashboard JSON file**.
3. Choose a folder, keep the uid, click **Import**.
4. At the top, check that **Host** is `vividy` and set **Mount points** if your mounts are not under `/mnt/`.
   Click **Save dashboard** to keep the variable values as default.

To update it later, import the new file again and confirm overwriting (same uid). Changes made in the web UI
are lost then; export them first (**Share** -> **Export** -> **Save to file**) and copy the JSON back here.

### Alternative: provisioning (file on quincy)

Grafana loads the dashboard from disk at start and checks for changes every 30 s:
```bash
sudo install -d /var/lib/grafana/dashboards/nas
sudo install -m 644 grafana/snapraid-mergerfs.json /var/lib/grafana/dashboards/nas/
sudo tee /etc/grafana/provisioning/dashboards/nas.yaml >/dev/null <<'YAML'
apiVersion: 1
providers:
  - name: nas
    folder: NAS
    type: file
    allowUiUpdates: false
    updateIntervalSeconds: 30
    options:
      path: /var/lib/grafana/dashboards/nas
YAML
sudo systemctl restart grafana-server
```
A provisioned dashboard can't be saved from the web UI (`allowUiUpdates: false`): edit the JSON file instead.
The variables then start at their defaults; set the `Mount points` default by changing `"/mnt/.*"` in the file.

### Panels without data

| Panel | Cause |
|---|---|
| all SnapRAID panels | the SnapRAID exporters are not installed yet, or `NASMetricsMissing` fires; see `../snapraid-script/readme.md` |
| Last run, Since last sync/scrub, durations | `snapraid_jobs.prom` exists only after the first run with `jobs_exporter.py` |
| all MergerFS panels | `mergerfs-health` not installed on vividy, see `textfile-collector/README.md` |
| parity rows in "Pool, member and parity disks" | `SNAPRAID_PARITY` not set in `mergerfs-health.service` |
| Filesystem usage | `Mount points` regex does not match; check `curl -s vividy:9100/metrics \| grep node_filesystem_size_bytes` |
| Host list empty | the `host` label is missing on the scrape target (Part 1, step 2) |

---

## Part 4: Grafana dashboard (Pi-hole)

`grafana/pihole.json`: dashboard "Pi-hole" (uid `pihole-health`), from the `pihole-health.sh` metrics on quincy
(every minute) and node_exporter. Needs Grafana 10 or newer. Default time range 24 hours.

| Row | Panels |
|---|---|
| Status | container running/stopped, DNS OK/FAIL, upstream DNS OK/FAIL, DNS and upstream availability over the selected range, last local and upstream response time, age of `pihole.prom` |
| History | state timeline of container, DNS and upstream DNS; response times (local `pi.hole` and an uncached name through the upstream servers, with mean/max/last); minutes of downtime per hour |
| Host | CPU usage, memory used and CPU temperature of quincy, which runs Pi-hole |

- The OK/FAIL panels match the `pihole.yml` alerts (`PiHoleContainerDown`, `PiHoleDNSDown`, `PiHoleUpstreamDNSDown`);
  "Metrics age" turns red after 1 h like `TextfileMetricsStale`.
- Local response time is Pi-hole answering by itself (normally a few ms). Upstream response time includes the
  upstream servers and the internet connection (tens of ms); a rise there with a normal local time points to the
  upstream servers or the connection, not to Pi-hole.
- An annotation "Host rebooted" marks quincy reboots.
- Only health is shown: queries, blocked share and clients are not exported (that would need Pi-hole's API and a token).

The response time metrics are new in `pihole-health.sh`: install the updated script on quincy first, otherwise the
response panels stay empty:
```bash
sudo install -m 755 textfile-collector/pihole-health.sh /usr/local/bin/
sudo systemctl start pihole-health.service
grep response /var/lib/prometheus/node-exporter/pihole.prom
```

Import: as in Part 3 (**Dashboards** -> **New** -> **Import**, upload `grafana/pihole.json`), or put the file in the
same provisioning directory (`/var/lib/grafana/dashboards/nas/` from Part 3, or a separate one with its own provider).
The **Host** variable lists the hosts that export `pihole_dns_up` (quincy).

| Panel without data | Cause |
|---|---|
| all Pi-hole panels | `pihole-health.timer` not running, or `TEXTFILE_DIR` differs from node_exporter's textfile directory (`textfile-collector/README.md`) |
| response time panels only | old `pihole-health.sh` installed (see above), or DNS is down (the times are left out then) |
| CPU temperature | no `node_thermal_zone_temp{type="cpu-thermal"}` on quincy (`curl -s localhost:9100/metrics \| grep thermal`) |

---

## Part 5: Grafana dashboard (Raspberry Pi: node_exporter and smartctl_exporter)

`grafana/raspberry-pi.json`: dashboard "Raspberry Pi: system and SSDs" (uid `rpi-node-smart`) for both Pis.
Choose the Pi with the **Host** variable (hosts that export `node_uname_info`). Needs Grafana 10 or newer.
Default time range 24 hours; for SSD wear choose a long range (months).

| Row | Panels |
|---|---|
| Overview | exporters up, uptime, CPU temperature, undervoltage, clock synchronised, CPU, memory and root filesystem usage; load, CPU cores, swap, failed systemd units, textfile collector errors, OS, kernel |
| CPU and temperature | CPU usage by mode (incl. iowait), CPU temperature with the 70/80 °C limits, load average vs. cores, CPU frequency vs. maximum (throttling) |
| Memory | used / cache / free (stacked = total), swap |
| Filesystems and disks | usage per filesystem (now and over time), throughput per disk (reads up, writes down), disk busy time |
| Network | traffic per interface (received up, sent down), errors and drops |
| System | table of failed systemd units, NTP clock offset and estimated error |
| SSD health (smartctl_exporter) | table per SSD (model, serial, firmware, SMART status, temperature, wear, power-on time, reallocated/pending/uncorrectable/CRC counters, self-test errors, smartctl exit status, capacity); temperature, wear, error counters and exit status over time |

- Colors and dashed limit lines use the alert thresholds of `host.yml` and `ssd.yml` (e.g. CPU 70/80 °C,
  filesystem < 15 % / < 5 % free, memory 90 %, SSD 60/70 °C, wear 80 %). Each panel's description names its alert.
- The same filesystems are shown as in the alerts (`fstype!~"tmpfs|ramfs|squashfs|overlay"`); network shows
  physical interfaces (no `lo`, `docker*`, `veth*`, `br-*`); disks leave out `ram*`, `loop*`, `zram*`.
- `mmcblk0` is the SD card: steady writes there wear it out (vividy boots from it).
- On USB SSDs, a rising CRC error counter (199) means the cable or USB-SATA bridge, not the SSD.
- An annotation "Host rebooted" marks reboots of the selected host.

Import: as in Part 3 (**Dashboards** -> **New** -> **Import**, upload `grafana/raspberry-pi.json`), or put the file
in the provisioning directory from Part 3.

| Panel without data | Cause |
|---|---|
| Undervoltage | kernel without the `rpi_volt` hwmon driver (`curl -s <host>:9100/metrics \| grep lcrit`) |
| CPU temperature | no `node_thermal_zone_temp{type="cpu-thermal"}` (check `grep thermal` in the metrics) |
| Failed systemd units (stat and table) | node_exporter runs without `--collector.systemd` (the stat shows 0 then: check the table and the flag) |
| Operating system | node_exporter older than the `os` collector |
| CPU frequency | `cpufreq` collector disabled, or no cpufreq driver |
| Whole SSD row | smartctl_exporter not scraped, or SMART not passed through by the USB bridge (`smartctl -a -d sat /dev/sdX`) |
| Single SSD columns (wear, counters) | the drive does not report that attribute; wear uses vendor-specific attributes 177/202/231/233 |
