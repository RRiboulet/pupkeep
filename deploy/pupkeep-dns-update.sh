#!/usr/bin/env bash
# pupkeep-dns-update — keep this host's DuckDNS A record pointed at its real public IP.
#
# This file is the repository artifact of the box's /usr/local/bin/pupkeep-dns-update:
# adapted from the live hand-installed script when the repository caught up with the
# box, and installed from here by deploy/README.md step 7. The unit
# (deploy/systemd/pupkeep-dns-update.service) predates this artifact and its header
# still says the script is not in this repository; the file below is what that
# comment's contract describes.
#
# R9 contract (pupkeep-dns-update.service):
#  * The token comes from the systemd credential mounted at
#    ${CREDENTIALS_DIRECTORY}/<PUPKEEP_DNS_CREDENTIAL, default duckdns-token>
#    (LoadCredential=duckdns-token:...), never from /etc/pupkeep/duckdns.env and
#    never from argv.
#  * The DuckDNS update URL carries the token as a query parameter, so it is
#    handed to curl as a stdin config (`curl -K -`), never as an argument:
#    a URL in curl's argv is back in `ps` for every local user.
#  * The token is never printed, logged, or written to a state file.
#
# Design notes (unchanged from the pre-R9 script):
#  * The public IP is NOT on the NIC here (OCI 1:1 NAT), so it is detected
#    externally: DNS-over-UDP to OpenDNS first, HTTP echoes as fallbacks.
#  * The DuckDNS API is called only when the record actually differs, and never
#    more than once per MIN_INTERVAL seconds.
#  * Idempotent: any number of runs, any starting state, converges to
#    "record == real IP". Safe from a timer, by hand, or twice in a row.
set -uo pipefail

CRED_DIR=${CREDENTIALS_DIRECTORY:-/run/credentials/pupkeep-dns-update.service}
CRED_NAME=${PUPKEEP_DNS_CREDENTIAL:-duckdns-token}
TOKEN_FILE=$CRED_DIR/$CRED_NAME
DOMAIN=${PUPKEEP_DNS_DOMAIN:-pupkeep.duckdns.org}   # the one name this box serves
STATE_DIR=${STATE_DIR:-/var/lib/pupkeep}
MIN_INTERVAL=${MIN_INTERVAL:-300}                # seconds between DuckDNS API calls
UNCONFIGURED_QUIET=${UNCONFIGURED_QUIET:-21600}  # 6h between "not configured" log lines

DRY_RUN=0
for a in "$@"; do
  case "$a" in
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    *) echo "unknown argument: $a" >&2; exit 2 ;;
  esac
done

log() { printf '%s pupkeep-dns-update: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
die() { log "ERROR: $*"; exit 1; }

mkdir -p "$STATE_DIR" 2>/dev/null || true
STAMP_UNCONFIGURED="$STATE_DIR/dns-unconfigured-stamp"
STAMP_UPDATE="$STATE_DIR/dns-last-update"

not_configured_once() {
  if [[ $DRY_RUN -eq 1 ]]; then log "NOT CONFIGURED: $*"; exit 0; fi
  local now last
  now=$(date +%s); last=$(cat "$STAMP_UNCONFIGURED" 2>/dev/null || echo 0)
  if (( now - last >= UNCONFIGURED_QUIET )); then
    log "NOT CONFIGURED: $*"
    printf '%s\n' "$now" > "$STAMP_UNCONFIGURED" 2>/dev/null || true
  fi
  exit 0
}

[[ -r $TOKEN_FILE ]] || not_configured_once "$TOKEN_FILE is missing (the credential comes from pupkeep-dns-update.service: LoadCredential=$CRED_NAME)"
TOKEN=$(tr -d '[:space:]' < "$TOKEN_FILE")
[[ -n $TOKEN ]] || not_configured_once "the $CRED_NAME credential is empty"
[[ -n $DOMAIN ]] || not_configured_once "the domain is empty"

is_ipv4() { [[ ${1:-} =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; }

detect_public_ip() {
  local ip src
  # 1) DNS-based: the resolver answers with the source address it saw.
  ip=$(dig +short +time=3 +tries=1 myip.opendns.com @resolver1.opendns.com 2>/dev/null | head -1)
  is_ipv4 "$ip" && { printf '%s' "$ip"; return 0; }
  # 2) HTTP echoes, in order; each must be a clean IPv4.
  for src in https://api.ipify.org http://checkip.amazonaws.com https://ifconfig.co/ip; do
    ip=$(curl -fsS -m 8 "$src" 2>/dev/null | tr -d '\r\n'); is_ipv4 "$ip" && { printf '%s' "$ip"; return 0; }
  done
  return 1
}

resolve_record() {
  local r
  for r in 1.1.1.1 8.8.8.8; do
    r=$(dig +short +time=3 +tries=1 A "$DOMAIN" "@$r" 2>/dev/null | head -1)
    is_ipv4 "$r" && { printf '%s' "$r"; return 0; }
  done
  printf ''
}

CUR_IP=$(detect_public_ip) || die "could not determine this host's public IPv4 (all probes failed)"
REC_IP=$(resolve_record)
log "fqdn=$DOMAIN real_ip=$CUR_IP record=${REC_IP:-<none>}"

if [[ "$REC_IP" == "$CUR_IP" ]]; then
  log "OK: record already correct, nothing to do"
  exit 0
fi

now=$(date +%s)
last=$(cat "$STAMP_UPDATE" 2>/dev/null || echo 0)
if (( now - last < MIN_INTERVAL )); then
  log "SKIP: record differs but last update was $(( now - last ))s ago (< ${MIN_INTERVAL}s)"
  exit 0
fi

if [[ $DRY_RUN -eq 1 ]]; then
  log "DRY-RUN: would update $DOMAIN -> $CUR_IP (no API call made)"
  exit 0
fi

# The update URL (which carries the token) goes to curl as a stdin config, so
# no process's argv — curl's included — ever shows it.
resp=$(curl -fsS -m 15 -K - 2>/dev/null <<CFG
url = "https://www.duckdns.org/update?domains=${DOMAIN}&token=${TOKEN}&ip=${CUR_IP}"
CFG
)
rc=$?
if [[ $rc -ne 0 ]]; then
  log "ERROR: DuckDNS request failed (curl exit $rc)"
  exit 1
fi
printf '%s\n' "$now" > "$STAMP_UPDATE" 2>/dev/null || true

case "$resp" in
  OK*) log "UPDATED: $DOMAIN -> $CUR_IP (duckdns said OK)" ;;
  KO*|ko*)
    log "ERROR: DuckDNS rejected the update (KO). Usual cause: domain not registered yet, or token mismatch."
    exit 1 ;;
  *)   log "ERROR: unexpected DuckDNS response: ${resp:0:40}"; exit 1 ;;
esac

# Verify convergence rather than trusting the reply.
sleep 5
REC2=$(resolve_record)
if [[ "$REC2" == "$CUR_IP" ]]; then
  log "VERIFIED: $DOMAIN resolves to $CUR_IP"
else
  log "WARN: record reads '${REC2:-<none>}' after update; DNS may lag (TTL 60s). Next run will retry."
fi
