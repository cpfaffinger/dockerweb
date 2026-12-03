#!/bin/bash
# Installs or updates the dockerweb host updater: script, systemd service and timer.
# The image itself never changes; this runs on the docker host, pulls the image tag of each stage
# and recreates the containers whose image changed.
#
#   curl -fsSL https://raw.githubusercontent.com/cpfaffinger/dockerweb/main/host/install.sh | bash
#   or from a checkout:  host/install.sh
#
# Only these files are written; an existing /etc/dockerweb/update.conf is kept.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }

REF=${DOCKERWEB_REF:-main}
SRC=https://raw.githubusercontent.com/cpfaffinger/dockerweb/$REF/host
here=$(cd "$(dirname "${BASH_SOURCE[0]:-/nonexistent}")" 2>/dev/null && pwd || true)
FILES="usr/local/sbin/dockerweb-update:0755
etc/systemd/system/dockerweb-update.service:0644
etc/systemd/system/dockerweb-update.timer:0644
etc/dockerweb/update.conf.example:0644"

first=1; [ -f /etc/systemd/system/dockerweb-update.timer ] && first=0
timer_state=$(systemctl is-enabled dockerweb-update.timer 2>/dev/null || true)

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
while IFS=: read -r f mode; do
  if [ -n "$here" ] && [ -f "$here/$f" ]; then cp "$here/$f" "$tmp/file"
  else curl -fsSL "$SRC/$f" -o "$tmp/file"; fi
  [ -s "$tmp/file" ] || { echo "empty: $f" >&2; exit 1; }
  install -D -o root -g root -m "$mode" "$tmp/file" "/$f"
  echo "installed /$f"
done <<<"$FILES"

bash -n /usr/local/sbin/dockerweb-update
systemctl daemon-reload
# First install: enable the timer. Update: keep its state, so a host that runs dockerweb-update
# from its own scheduler (timer disabled) stays that way.
if [ "$first" = 1 ] || [ "$timer_state" = enabled ]; then
  systemctl enable --now dockerweb-update.timer
  systemctl list-timers dockerweb-update.timer --no-pager | sed -n 2p
else
  echo "dockerweb-update.timer stays $timer_state (dockerweb-update is run by another scheduler)"
fi
