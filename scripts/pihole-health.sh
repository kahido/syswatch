#!/bin/sh
# Pi-hole (Docker) health metrics for the node_exporter textfile collector on quincy.
# Writes pihole.prom with:
#   pihole_container_running  1 = the Docker container is running
#   pihole_dns_up             1 = Pi-hole answers DNS queries (any reply to "pi.hole")
#   pihole_upstream_dns_up    1 = Pi-hole resolves internet names through its upstream servers
#   pihole_dns_response_seconds           response time of the local query (only when answered)
#   pihole_upstream_dns_response_seconds  response time of the upstream query (only when answered)
# Needs: docker access (run as root), dig (package bind9-dnsutils / dnsutils).
set -u

OUT_DIR="${TEXTFILE_DIR:-/var/lib/node_exporter}"
CONTAINER="${PIHOLE_CONTAINER:-pihole}"
DNS_SERVER="${PIHOLE_DNS:-127.0.0.1}"

running=0
if [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" = "true" ]; then
    running=1
fi

# ";; Query time: 12 msec" in dig output -> "0.012"; empty if there is no answer.
query_seconds() {
    printf '%s\n' "$1" | sed -n 's/^;; Query time: \([0-9][0-9]*\) msec.*/\1/p' \
        | awk 'NR == 1 { printf "%.3f", $1 / 1000 }'
}

# Any reply (NOERROR, NXDOMAIN, ...) means pihole-FTL answers; a timeout prints no "status:".
dns_up=0
dns_time=""
out=$(dig +time=2 +tries=1 @"$DNS_SERVER" pi.hole A 2>/dev/null)
if printf '%s\n' "$out" | grep -q 'status: '; then
    dns_up=1
    dns_time=$(query_seconds "$out")
fi

# A unique name is never cached, so Pi-hole has to ask its upstream servers.
# NOERROR/NXDOMAIN = upstream answered; SERVFAIL or a timeout = upstream unreachable.
upstream_up=0
upstream_time=""
out=$(dig +time=3 +tries=2 @"$DNS_SERVER" "pihole-check-$(date +%s).example.com" A 2>/dev/null)
if printf '%s\n' "$out" | grep -Eq 'status: (NOERROR|NXDOMAIN)'; then
    upstream_up=1
    upstream_time=$(query_seconds "$out")
fi

# Write to a temporary file and rename it, so node_exporter never reads a half-written file
# (the collector ignores files that don't end in .prom).
# The response times are left out when there was no answer (no value, not 0).
tmp="$OUT_DIR/pihole.prom.$$"
{
    cat <<METRICS
# HELP pihole_container_running 1 if the Pi-hole Docker container is running.
# TYPE pihole_container_running gauge
pihole_container_running $running
# HELP pihole_dns_up 1 if Pi-hole answers DNS queries.
# TYPE pihole_dns_up gauge
pihole_dns_up $dns_up
# HELP pihole_upstream_dns_up 1 if Pi-hole resolves names through its upstream servers.
# TYPE pihole_upstream_dns_up gauge
pihole_upstream_dns_up $upstream_up
METRICS
    if [ -n "$dns_time" ]; then
        echo "# HELP pihole_dns_response_seconds Response time of a local query (pi.hole) to Pi-hole."
        echo "# TYPE pihole_dns_response_seconds gauge"
        echo "pihole_dns_response_seconds $dns_time"
    fi
    if [ -n "$upstream_time" ]; then
        echo "# HELP pihole_upstream_dns_response_seconds Response time of an uncached query that Pi-hole forwards to its upstream servers."
        echo "# TYPE pihole_upstream_dns_response_seconds gauge"
        echo "pihole_upstream_dns_response_seconds $upstream_time"
    fi
} > "$tmp"
chmod 644 "$tmp"
mv "$tmp" "$OUT_DIR/pihole.prom"
