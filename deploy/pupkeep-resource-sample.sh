#!/bin/sh
# P6-10 resource sampler for the pupkeep box (7-day resource run).
#
# This file is the repository artifact of the box's /usr/local/bin/pupkeep-resource-sample:
# adapted from the live hand-installed script when the repository caught up with the
# box, and installed from here by deploy/README.md step 7, in the same way as
# deploy/pupkeep-dns-update.sh. The sampling semantics are identical; the
# host-specific values the hand-installed copy hardcoded are environment
# variables now, with the box's values as defaults:
#   PUPKEEP_RESOURCE_LOG     the one log file            (/srv/pupkeep/resource-samples.log)
#   PUPKEEP_DATA_DIR         the data directory          (/srv/pupkeep/data)
#   PUPKEEP_APP_CONTAINER    the app container's name    (pupkeep-pupkeep-1)
#   PUPKEEP_PROXY_CONTAINER  the proxy container's name  (pupkeep-caddy-1)
#   PUPKEEP_DISK_PATH        the filesystem df measures  (/srv)
#   PUPKEEP_HOSTNAME         the certificate's SNI name  (pupkeep.duckdns.org)
#
# Appends one line per invocation to $PUPKEEP_RESOURCE_LOG:
#   ISO-8601 UTC timestamp | 1-min loadavg | memory used % (MemAvailable,
#   /proc/meminfo) | RX and TX byte counters on the default-route interface
#   (/proc/net/dev) | disk used % on $PUPKEEP_DISK_PATH (field name disk_srv:
#   historical, from the hand-installed copy's hardcoded /srv) | `docker stats
#   --no-stream` CPU% and MemUsage for the two containers.
#   Then the P6-10 additions (PLAN.md, appended at line end so the earlier
#   format stays parseable): WAL bytes, the app container's json-file log
#   bytes (active + rotated, the deployment has no on-disk server.log),
#   days to the origin certificate's notAfter, and both timers' last
#   trigger times.
# Additive and read-only: it writes nothing but its own log line.
set -u
LOG=${PUPKEEP_RESOURCE_LOG:-/srv/pupkeep/resource-samples.log}
DATA_DIR=${PUPKEEP_DATA_DIR:-/srv/pupkeep/data}
APP_CONTAINER=${PUPKEEP_APP_CONTAINER:-pupkeep-pupkeep-1}
PROXY_CONTAINER=${PUPKEEP_PROXY_CONTAINER:-pupkeep-caddy-1}
DISK_PATH=${PUPKEEP_DISK_PATH:-/srv}
HOSTNAME_CERT=${PUPKEEP_HOSTNAME:-pupkeep.duckdns.org}

ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
load=$(cut -d' ' -f1 /proc/loadavg)

mem_pct=$(awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} END{ if (t>0) printf "%.1f", 100*(t-a)/t; else printf "unknown" }' /proc/meminfo)

iface=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
if [ -n "${iface:-}" ] && grep -q "^${iface}:" /proc/net/dev 2>/dev/null; then
    counters=$(awk -v i="$iface" '$0 ~ "^ *"i":" {sub(/^ *[^:]*:/,""); printf "rx=%s tx=%s", $1, $9}' /proc/net/dev)
else
    counters="rx=unknown tx=unknown"
fi

disk_pct=$(df -P "$DISK_PATH" 2>/dev/null | awk 'NR==2{print $5}')

stats=$(docker stats --no-stream --format '{{.Name}} {{.CPUPerc}} {{.MemUsage}}' \
        "$APP_CONTAINER" "$PROXY_CONTAINER" 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//')

# --- P6-10 additions -------------------------------------------------------
# WAL growth: the live SQLite write-ahead log next to the database.
wal_bytes=$(stat -c %s "$DATA_DIR/pupkeep.sqlite-wal" 2>/dev/null || echo unknown)

# Log growth: the Docker deployment has no on-disk server.log (the launcher
# only writes one on the phone); the app's stdout/stderr is the app
# container's json-file log, rotated at 10 MiB x3. Sum all of its files so
# the number only grows until rotation recycles it.
logpath=$(docker inspect "$APP_CONTAINER" --format '{{.LogPath}}' 2>/dev/null || echo "")
if [ -n "$logpath" ] && [ -e "$logpath" ]; then
    log_bytes=0
    for f in "$logpath" "$logpath".1 "$logpath".2; do
        [ -e "$f" ] && log_bytes=$((log_bytes + $(stat -c %s "$f")))
    done
else
    log_bytes=unknown
fi

# Certificate renewal headroom: days until the origin cert's notAfter,
# asked of Caddy itself on the host loopback (no dependency on external DNS).
cert_end=$(echo | openssl s_client -connect 127.0.0.1:443 -servername "$HOSTNAME_CERT" 2>/dev/null \
    | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
if [ -n "$cert_end" ]; then
    cert_days=$(( ( $(date -u -d "$cert_end" +%s) - $(date -u +%s) ) / 86400 ))
else
    cert_days=unknown
fi

# Both timers firing: systemd's own record of the last trigger.
backup_last=$(systemctl show -p LastTriggerUSec --value pupkeep-backup.timer 2>/dev/null)
report_last=$(systemctl show -p LastTriggerUSec --value pupkeep-report.timer 2>/dev/null)

printf '%s load1=%s mem_used_pct=%s %s disk_srv=%s %s wal_bytes=%s log_bytes=%s cert_days=%s backup_last=%s report_last=%s\n' \
    "$ts" "$load" "$mem_pct" "$counters" "$disk_pct" "$stats" \
    "$wal_bytes" "$log_bytes" "$cert_days" "$backup_last" "$report_last" >> "$LOG" 2>/dev/null || true
exit 0
