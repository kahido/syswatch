#!/bin/sh
# smartctl wrapper for smartctl_exporter (--smartctl.path=/usr/local/bin/smartctl-logs).
#
# smartctl_exporter reads only the SMART attributes and the error log. This wrapper adds
# more SMART logs to each per-device call, so the exporter can export:
#   devstat  -> smartctl_device_statistics (e.g. "Percentage Used Endurance Indicator",
#               the vendor-neutral SSD wear used by SSDWearHigh)
#   selftest -> smartctl_device_self_test_log_count / _error_count (SmartSelfTestErrors)
# The device scan (--scan) is passed through unchanged.
#
# SMARTCTL_LOGS: space-separated logs to add (default "devstat selftest"); set it with
# Environment= in the exporter's unit. If a drive or USB bridge can't read a log, smartctl
# sets bit 2 of its exit status and SmartctlReadFailed fires: remove that log here.
# Install: sudo install -m 755 scripts/smartctl-logs.sh /usr/local/bin/smartctl-logs
SMARTCTL=${SMARTCTL:-/usr/sbin/smartctl}

for arg in "$@"; do
  case $arg in
    --scan|--scan-open) exec "$SMARTCTL" "$@" ;;
  esac
done

for log in ${SMARTCTL_LOGS-devstat selftest}; do
  set -- "--log=$log" "$@"
done
exec "$SMARTCTL" "$@"
