#!/bin/bash
# Refresh machine-wide settings before opening a persistent dev login session.
# This command runs as root with only the resolved proxy and timezone settings.
set -euo pipefail
umask 077

if [[ "$(id -u)" -ne 0 ]]; then
    echo "aibox dev configuration must run as root" >&2
    exit 1
fi

# container machine can admit a process while PID 1 is still creating its
# manager socket. Keep this helper safe when invoked independently of ai-box.
systemd_attempt=0
while (( systemd_attempt < 30 )); do
    if systemctl show --property=SystemState --value >/dev/null 2>&1; then
        break
    fi
    systemd_attempt=$((systemd_attempt + 1))
    sleep 1
done
if (( systemd_attempt == 30 )); then
    echo "aibox dev systemd did not become ready within 30 seconds" >&2
    exit 1
fi
unset systemd_attempt

# Release cached virtiofs inodes before they pile up (see aibox-dev-cache-trim). Not fatal:
# without the service the host only keeps more file handles open.
if ! systemctl enable --now aibox-dev-cache-trim.service >/dev/null 2>&1; then
    echo "warning: could not enable aibox-dev-cache-trim.service" >&2
fi
# Stops the machine after it has been idle for a while; it only sleeps while the feature
# is off (/etc/aibox/idle-stop-minutes is 0). Not fatal either.
if ! systemctl enable --now aibox-dev-idle-stop.service >/dev/null 2>&1; then
    echo "warning: could not enable aibox-dev-idle-stop.service" >&2
fi

system_tz="${AIBOX_TZ:-UTC}"
if [[ ! "$system_tz" =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$ ]] \
   || [[ ! -e "/usr/share/zoneinfo/$system_tz" ]]; then
    echo "invalid or unavailable aibox dev timezone: $system_tz" >&2
    exit 1
fi
ln -snf "/usr/share/zoneinfo/$system_tz" /etc/localtime
printf '%s\n' "$system_tz" > /etc/timezone
unset system_tz

if [[ -z "${AIBOX_PROXY:-}" ]]; then
    systemctl stop aibox-dev-proxy.service >/dev/null 2>&1 || true
    rm -f /run/aibox/dev-proxy-url
    exit 0
fi
if ! command -v gost >/dev/null 2>&1; then
    echo "AIBOX_PROXY is configured, but gost is not installed in the dev image" >&2
    echo "rebuild after placing the Linux/arm64 gost binary in third_party/gost" >&2
    exit 1
fi

mkdir -p /run/aibox
chmod 0711 /run/aibox
# Every new session runs this script, and a restart cuts the proxied connections of the
# other sessions in the same machine. Restart only when the upstream changed, the service
# is not running, the sync step installed a new gost or proxy helper (AIBOX_PROXY_REFRESH),
# or the user asked for it with aibox start / restart (AIBOX_PROXY_FORCE).
current_proxy=""
if [[ -r /run/aibox/dev-proxy-url ]]; then
    IFS= read -r current_proxy < /run/aibox/dev-proxy-url || true
fi
if [[ -z "${AIBOX_PROXY_FORCE:-}${AIBOX_PROXY_REFRESH:-}" && "$current_proxy" == "$AIBOX_PROXY" ]] \
   && systemctl is-active --quiet aibox-dev-proxy.service; then
    exit 0
fi
unset current_proxy
printf '%s\n' "$AIBOX_PROXY" > /run/aibox/dev-proxy-url
chown aibox-gost:aibox-gost /run/aibox/dev-proxy-url
chmod 0400 /run/aibox/dev-proxy-url
systemctl restart aibox-dev-proxy.service
sleep 1
if ! systemctl is-active --quiet aibox-dev-proxy.service; then
    echo "aibox dev proxy service failed to start" >&2
    exit 1
fi
