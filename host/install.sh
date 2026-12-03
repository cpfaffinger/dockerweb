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
# A host that runs dockerweb-update from its own scheduler masks the timer; leave it that way.
if [ "$(systemctl is-enabled dockerweb-update.timer 2>/dev/null)" = masked ]; then
  echo "dockerweb-update.timer is masked, not enabled (dockerweb-update is run by another scheduler)"
else
  systemctl enable --now dockerweb-update.timer
  systemctl list-timers dockerweb-update.timer --no-pager | sed -n 2p
fi
