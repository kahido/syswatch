#!/bin/bash
# Collect the data needed to tell why SmartDeviceMissing (prometheus/rules/ssd.yml) fires.
#
# Run it with sudo on both hosts; each run collects what that host can see:
#   quincy (Prometheus): the alert, smartctl_device seen in the last day vs. now, the
#                        exporter's current metrics, scrape health and exporter restarts
#   vividy (exporter)  : drives present, exporter unit and log, and the exporter's exact
#                        smartctl calls, with and without the smartctl-logs wrapper
#
#   sudo tools/collect-smart-debug.sh [-H vividy] [-o DIR]
#     -H  host label of the exporter to check in Prometheus (default: vividy)
#     -o  output directory (default: ./more-info/smart-debug-<hostname>-<time>)
#
# The output contains disk serial numbers; more-info/ is in .gitignore.
set -u

TARGET_HOST=vividy
OUT=
while getopts "H:o:h" opt; do
  case $opt in
    H) TARGET_HOST=$OPTARG ;;
    o) OUT=$OPTARG ;;
    *) sed -n '2,16p' "$0"; exit 0 ;;
  esac
done
OUT=${OUT:-./more-info/smart-debug-$(hostname -s)-$(date +%Y%m%d-%H%M%S)}
mkdir -p "$OUT" || exit 1

PROM=${PROM:-http://127.0.0.1:9090}
SMARTCTL=${SMARTCTL:-/usr/sbin/smartctl}
WRAPPER=${WRAPPER:-}   # default: --smartctl.path of the installed exporter unit
# Arguments smartctl_exporter uses per device (readjson.go), before --device and the name
EXPORTER_ARGS=(--json --info --health --attributes --capabilities --tolerance=verypermissive
               --nocheck=standby --format=brief --log=error)

[ "$(id -u)" -eq 0 ] || echo "warning: not root; journal, smartctl and the scrape password may be unreadable" >&2

# run <file> <command...>: save the command line, its output and its exit status
run() {
  local file=$OUT/$1; shift
  { echo "\$ $*"; "$@" 2>&1; echo "[exit status $?]"; echo; } >> "$file"
}

# ------------------------------------------------------------------ Prometheus side (quincy)
prom_query() {  # prom_query <title> <promql>: one line per series, labels and value
  echo "== $1"
  echo "   $2"
  curl -sfG "$PROM/api/v1/query" --data-urlencode "query=$2" | python3 -c '
import json, sys
try:
    res = json.load(sys.stdin)["data"]["result"]
except ValueError:
    sys.exit("   (query failed)")
if not res:
    print("   (no series)")
for r in res:
    labels = ", ".join(f"{k}={v!r}" for k, v in sorted(r["metric"].items()))
    value = r["value"][1]
    print(f"   {value:>12}  {{{labels}}}")'
  echo
}

collect_prometheus() {
  local f=$OUT/prometheus.txt h=$TARGET_HOST
  echo ">> Prometheus queries -> $f"
  {
    echo "Collected $(date -Is) on $(hostname), target host label: $h"; echo
    prom_query "Firing/pending SmartDeviceMissing" 'ALERTS{alertname="SmartDeviceMissing"}'
    prom_query "Drives seen in the last day (left side of the rule)" "max_over_time(smartctl_device{host=\"$h\"}[1d])"
    prom_query "Drives reported now (right side of the rule)" "smartctl_device{host=\"$h\"}"
    prom_query "Rule result now (without for: 10m)" "max_over_time(smartctl_device{host=\"$h\"}[1d]) unless on(instance, serial_number) smartctl_device{host=\"$h\"}"
    prom_query "Number of devices the exporter reports" "smartctl_devices{host=\"$h\"}"
    prom_query "Min/max number of devices in the last day" "min_over_time(smartctl_devices{host=\"$h\"}[1d])"
    prom_query "" "max_over_time(smartctl_devices{host=\"$h\"}[1d])"
    prom_query "smartctl exit status per drive now" "smartctl_device_smartctl_exit_status{host=\"$h\"}"
    prom_query "Scrape target up now / lowest in the last day" "up{host=\"$h\",job=~\".*smartctl.*\"}"
    prom_query "" "min_over_time(up{host=\"$h\",job=~\".*smartctl.*\"}[1d])"
    prom_query "Scrape duration (s)" "scrape_duration_seconds{host=\"$h\",job=~\".*smartctl.*\"}"
    prom_query "Exporter restarts in the last day" "changes(process_start_time_seconds{host=\"$h\",job=~\".*smartctl.*\"}[1d])"
    prom_query "Exporter start time (unix)" "process_start_time_seconds{host=\"$h\",job=~\".*smartctl.*\"}"
    prom_query "Device statistics present (wrapper works)" "count by (device) (smartctl_device_statistics{host=\"$h\"})"
    prom_query "Self-test log metrics present (wrapper works)" "count by (device) (smartctl_device_self_test_log_count{host=\"$h\"})"
  } > "$f"

  # The rule's view over time: number of devices per 10 min over the last day
  curl -sfG "$PROM/api/v1/query_range" --data-urlencode "query=smartctl_devices{host=\"$h\"}" \
    --data-urlencode "start=$(( $(date +%s) - 86400 ))" --data-urlencode "end=$(date +%s)" \
    --data-urlencode "step=600" | python3 -c '
import json, sys, time
for r in json.load(sys.stdin)["data"]["result"]:
    print("smartctl_devices", r["metric"].get("instance"))
    for t, v in r["values"]:
        print("  ", time.strftime("%Y-%m-%d %H:%M", time.localtime(t)), v)' > "$OUT/smartctl_devices-24h.txt"

  # The exporter's current output, scraped like Prometheus does (TLS + basic auth for vividy)
  local target pwfile=/etc/prometheus/vividy_node_exporter.password
  target=$(curl -sf "$PROM/api/v1/targets?state=active" | python3 -c "
import json, sys
for t in json.load(sys.stdin)['data']['activeTargets']:
    if t['labels'].get('host') == '$h' and 'smartctl' in t['labels'].get('job', ''):
        print(t['scrapeUrl'])")
  echo "scrape URL: ${target:-not found}" > "$OUT/exporter-metrics.txt"
  if [ -n "$target" ]; then
    local auth=()
    case $target in https://*)
      auth=(--cacert /etc/prometheus/ca.crt)
      [ -r "$pwfile" ] && auth+=(-u "prometheus:$(cat "$pwfile")") ;;
    esac
    curl -s "${auth[@]}" "$target" | grep -E '^smartctl_(devices|device|device_smartctl_exit_status|device_smart_status|version)[ {]' \
      >> "$OUT/exporter-metrics.txt"
  fi
}

# ------------------------------------------------------------------ exporter side (vividy)
collect_exporter_host() {
  # The smartctl the exporter really runs: --smartctl.path of the unit (exporter default /usr/sbin/smartctl)
  if [ -z "$WRAPPER" ]; then
    WRAPPER=$(systemctl cat smartctl-exporter | sed -n 's/.*--smartctl[.]path=\([^ \\]*\).*/\1/p' | head -1)
    WRAPPER=${WRAPPER:-/usr/sbin/smartctl}
  fi
  echo ">> drives, exporter unit and log -> $OUT/host.txt, exporter-log.txt"
  run host.txt lsblk -d -o NAME,MODEL,SERIAL,TRAN,SIZE,STATE
  run host.txt sh -c 'ls -l /dev/disk/by-id/ | grep -v -- -part'
  run host.txt systemctl status smartctl-exporter --no-pager
  run host.txt systemctl cat smartctl-exporter
  run host.txt sh -c "ls -l '$WRAPPER' '$SMARTCTL' /usr/local/bin/smartctl*"
  run host.txt "$SMARTCTL" --version
  run exporter-log.txt journalctl -u smartctl-exporter --since "-1d" --no-pager
  run kernel-ata.txt sh -c "journalctl -k --since '-1d' --no-pager | grep -iE 'ata[0-9]|sd[a-z]|link|reset|i/o error' | tail -200"

  echo ">> exporter's smartctl calls -> $OUT/smartctl-calls.txt, smartctl-json/"
  mkdir -p "$OUT/smartctl-json"
  local scan=$OUT/smartctl-json/scan.json calls=$OUT/smartctl-calls.txt modes="wrapper plain"
  echo "exporter --smartctl.path: $WRAPPER" >> "$calls"
  if [ ! -x "$WRAPPER" ]; then
    # The exporter cannot run it either: it finds no drives ("fork/exec ... no such file" in its log)
    echo "  NOT EXECUTABLE OR MISSING: $(ls -l "$WRAPPER" 2>&1)" >> "$calls"
    echo "  -> the exporter finds no drives; drives below are read with plain $SMARTCTL only" >> "$calls"
    modes=plain
    "$SMARTCTL" --json --scan --device by-id > "$scan" 2>&1
    echo "scan with plain smartctl: exit status $?" >> "$calls"
  else
    "$WRAPPER" --json --scan --device by-id > "$scan" 2>&1
    echo "scan through --smartctl.path: exit status $?" >> "$calls"
  fi

  # The environment of the exporter unit decides which logs the wrapper adds
  local logs
  logs=$(systemctl show smartctl-exporter -p Environment --value | sed -n 's/.*SMARTCTL_LOGS=\([^"]*\).*/\1/p')
  logs=${logs:-devstat selftest}
  python3 -c '
import json, sys
try:
    devices = json.load(open(sys.argv[1])).get("devices", [])
except ValueError:
    sys.exit()
for d in devices:
    t = d.get("type", "auto")
    print(d["name"], "auto" if t == "scsi" else t)' "$scan" |
  while read -r name type; do
    local base
    base=$(basename "$name")
    for mode in $modes; do
      local json=$OUT/smartctl-json/$base.$mode.json status
      if [ "$mode" = wrapper ]; then
        SMARTCTL_LOGS="$logs" "$WRAPPER" "${EXPORTER_ARGS[@]}" "--device=$type" "$name" > "$json" 2>&1
      else
        "$SMARTCTL" "${EXPORTER_ARGS[@]}" "--device=$type" "$name" > "$json" 2>&1
      fi
      status=$?
      python3 -c '
import json, sys
name, mode, status, path = sys.argv[1:]
bits = [b for b in range(8) if int(status) >> b & 1]
try:
    d = json.load(open(path))
except ValueError as e:
    print(f"{name} [{mode}] exit {status} bits {bits}: NO JSON ({e})"); sys.exit()
msgs = "; ".join(m.get("string", "") for m in d.get("smartctl", {}).get("messages", []))
serial = d.get("serial_number")
devstat = "ata_device_statistics" in d
selftest = "ata_smart_self_test_log" in d
print(f"{name} [{mode}] exit {status} bits {bits}  serial={serial!r}  devstat={devstat}  selftest={selftest}"
      + (f"  messages: {msgs}" if msgs else ""))' "$name" "$mode" "$status" "$json" >> "$calls"
    done
  done
  {
    echo
    echo "Exit status bits: 0 command line, 1 device open failed (exporter drops the drive),"
    echo "2 SMART command failed, 3 disk failing, 4 prefail attribute <= threshold,"
    echo "5 attribute was <= threshold, 6 error log has errors, 7 self-test log has errors."
    echo "Wrapper logs used: $logs"
  } >> "$calls"
}

# ------------------------------------------------------------------ main
did=
if curl -sf "$PROM/-/ready" >/dev/null 2>&1; then collect_prometheus; did=1; fi
if systemctl cat smartctl-exporter >/dev/null 2>&1; then collect_exporter_host; did=1; fi
[ -n "$did" ] || echo "neither Prometheus ($PROM) nor smartctl-exporter.service found on this host" >&2
[ -n "${SUDO_USER:-}" ] && chown -R "$SUDO_USER": "$OUT"
echo "written to $OUT"
ls -1 "$OUT"
