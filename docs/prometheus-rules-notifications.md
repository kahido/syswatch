# Prometheus rules and notifications

Deploying the Prometheus configuration and alert rules on quincy, and the Alertmanager setup that delivers the
alerts by Telegram and email, with an external heartbeat. Hosts, repository layout and conventions (`host` and
`severity` labels): [../README.md](../README.md). Why the rules are built this way:
[design-notes.md](design-notes.md).

| File | Contents | Applies to |
|---|---|---|
| `prometheus/prometheus.yml` | scrape jobs (with the `host` label), `rule_files`, Alertmanager address | quincy |
| `prometheus/rules/host.yml` | availability, Raspberry Pi hardware, filesystems, memory, systemd, textfile collector | every host |
| `prometheus/rules/ssd.yml` | SMART health of SATA SSDs (smartctl_exporter) | every host |
| `prometheus/rules/mergerfs-snapraid.yml` | MergerFS pool, parity disk, SnapRAID sync/scrub/status ([snapraid-exporters.md](snapraid-exporters.md#alert-rules)) | vividy |
| `prometheus/rules/pihole.yml` | Pi-hole container and DNS | quincy |
| `prometheus/rules/monitoring.yml` | Prometheus and Alertmanager self-monitoring, monitoring services | quincy |
| `prometheus/rules/watchdog.yml.disabled` | always-firing `Watchdog` heartbeat; enable in step 9 below | quincy |
| `prometheus/rules/test.yml.disabled` | always-firing `TestAlert`, to test delivery end to end | |
| `prometheus/alertmanager.example.yml` | Alertmanager configuration: routes, receivers, inhibition | quincy |

---

## Part 1: Deploy the Prometheus configuration and rules

Paths below are for the Debian packages (`prometheus`, `prometheus-alertmanager`). With upstream binaries,
use the paths from your systemd units (`systemctl cat prometheus alertmanager`).

1. Copy the rule files (not the `.disabled` ones):
   ```bash
   sudo install -d /etc/prometheus/rules
   sudo install -m 644 prometheus/rules/*.yml /etc/prometheus/rules/
   ```

2. Install `prometheus/prometheus.yml` (back up the current file first). It loads `/etc/prometheus/rules/*.yml`,
   sends alerts to `127.0.0.1:9093`, and gives every target a `host` label. Its jobs:

   | Job | Target | Notes |
   |---|---|---|
   | `prometheus` | `127.0.0.1:9090` | quincy |
   | `quincy-node`, `quincy-smartctl` | `127.0.0.1:9100`, `127.0.0.1:9633` | quincy |
   | `vividy-node`, `vividy-smartctl` | `nas.khdo:9100`, `nas.khdo:9633` | HTTPS with `/etc/prometheus/ca.crt`, basic auth `prometheus` with `/etc/prometheus/vividy_node_exporter.password` |
   | `alertmanager` | `127.0.0.1:9093` | needed by `AlertmanagerNotificationsFailing`, `AlertmanagerHeartbeatFailing`, `AlertmanagerConfigReloadFailed` |

   ```bash
   sudo cp -a /etc/prometheus/prometheus.yml /etc/prometheus/prometheus.yml.bak
   sudo install -m 644 prometheus/prometheus.yml /etc/prometheus/
   ls -l /etc/prometheus/ca.crt /etc/prometheus/vividy_node_exporter.password   # readable by the prometheus user
   ```
   A new scrape target needs a `host` label too: the rules and the Alertmanager grouping use `host`, not `instance`.

3. Check and reload:
   ```bash
   promtool check config /etc/prometheus/prometheus.yml   # also checks the rule files
   sudo systemctl reload prometheus
   ```
   Then open `http://quincy:9090/rules` (all groups listed, no errors) and `http://quincy:9090/targets`
   (all targets UP, each with its `host` label).

---

## Part 2: Notifications (Alertmanager)

```
Prometheus --rules--> Alertmanager --+-- critical --> Telegram + email
                                     |-- warning  --> Telegram
                                     '-- Watchdog --> healthchecks.io (heartbeat) --pings stop--> email/Telegram
```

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
2. Copy `prometheus/alertmanager.example.yml` over it, or merge it into it if the current file has receivers you want
   to keep.
3. Replace the placeholders:

   | Placeholder | Value |
   |---|---|
   | `<sender>@gmail.com` (twice) | SMTP account address (`smtp_from`, `smtp_auth_username`) |
   | `smtp.gmail.com:587` | your SMTP server, if not Gmail |
   | `123456789` (`chat_id`, marked `<chat-id>`) | Telegram chat ID from step 1, as a number (a placeholder that is not a number fails `amtool check-config`) |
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

#### 7. Check the delivery rules

`monitoring.yml` (installed in Part 1) contains `AlertmanagerNotificationsFailing` (critical: Telegram or email
delivery fails) and `AlertmanagerHeartbeatFailing` (warning: the healthchecks.io ping fails). Both need the
`alertmanager` scrape job; check that `http://quincy:9090/rules` lists them and `/targets` shows `alertmanager` UP.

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
To test the whole chain including Prometheus, copy `prometheus/rules/test.yml.disabled` to `/etc/prometheus/rules/test.yml`,
reload Prometheus, wait for the warning on Telegram, then delete the file and reload again.

If nothing arrives:
```bash
journalctl -u prometheus-alertmanager --since "10 min ago" | grep -i -E 'error|notify'
curl -s localhost:9093/metrics | grep alertmanager_notifications_failed_total
```

#### 9. Enable the Watchdog heartbeat

Only after step 5 (otherwise Watchdog goes to Telegram every 12 h instead of to the heartbeat):
```bash
sudo install -m 644 prometheus/rules/watchdog.yml.disabled /etc/prometheus/rules/watchdog.yml
promtool check rules /etc/prometheus/rules/watchdog.yml
sudo systemctl reload prometheus
amtool alert query alertname=Watchdog            # firing
```
Within ~10 min the healthchecks.io check shows pings arriving every ~5-6 min: Alertmanager re-sends a firing
group only on `group_interval` ticks (1 min) once `repeat_interval` (5 min) has passed, hence period 5 min and
grace 10 min on the check.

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

### Heartbeat without POST

The `heartbeat` receiver sends an HTTP **POST**. If the monitoring service accepts only GET, ping it from a
systemd timer or cron job on quincy every 5 min instead, and only while Watchdog is active in Alertmanager
(keep the `heartbeat` route, with the `webhook_configs` entry removed, so Watchdog doesn't reach Telegram):
```sh
curl -fsS 'http://localhost:9093/api/v2/alerts?active=true&filter=alertname%3D%22Watchdog%22' \
  | grep -q '"alertname":"Watchdog"' && curl -fsS -m 10 --retry 3 '<ping-url>' >/dev/null
```
Difference: the timer checks that Prometheus delivers alerts to Alertmanager, but not that Alertmanager itself
can send notifications. The webhook route checks both.
