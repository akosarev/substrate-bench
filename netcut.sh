#!/bin/bash
# netcut.sh — test 4 of "Claude Code on Agent Substrate": cut the kind cluster's internet for N seconds.
#
#   sudo ./netcut.sh [seconds]        (default 120; on the PC: wsl -u root -e ~/substrate-bench/netcut.sh 120)
#
# It drops everything the kind Docker network sends to an address outside that network, then
# removes the rule again. The host, SSH and other Docker networks (CI runners) keep their
# connection, so this is "the agents lose the internet", not "the whole box is offline".
# The rule is removed by a trap in this same process, so the restore does not depend on the
# shell that started it: start it detached (setsid -f) when you drive it over SSH.
#
# Each cut and restore is appended to $LOG. Record the run afterwards with:
#   ./bench.sh note netcut <run> outage_ms <ms>
#   ./bench.sh note netcut <run> continued_alone yes|no
#   ./bench.sh note netcut <run> task_duration_s <s>
SECS="${1:-120}"
SUBNET="${KIND_SUBNET:-172.18.0.0/16}"   # docker network inspect kind
IPT="${IPT:-/usr/sbin/iptables}"
LOG="${LOG:-/root/netcut.log}"
RULE=(DOCKER-USER -s "$SUBNET" ! -d "$SUBNET" -j DROP)

[ "$(id -u)" -eq 0 ] || { echo "netcut.sh: run as root" >&2; exit 1; }
restore() {
  while "$IPT" -C "${RULE[@]}" 2>/dev/null; do "$IPT" -D "${RULE[@]}"; done
  echo "$(date -u +%FT%TZ) restored" >> "$LOG"
}
trap restore EXIT
"$IPT" -I "${RULE[@]}" || exit 1
echo "$(date -u +%FT%TZ) cut for ${SECS}s" >> "$LOG"
sleep "$SECS"
