#!/usr/bin/env bash
set -euo pipefail

MODE="apply" # check | apply | restore
THRESHOLD_SEC=2

for arg in "$@"; do
  case "$arg" in
    --check)   MODE="check" ;;
    --apply)   MODE="apply" ;;
    --restore) MODE="restore" ;;
    *) echo "Usage: $0 [--check|--apply|--restore]" >&2; exit 2 ;;
  esac
done

unit_state() {
  local unit="$1"
  local active enabled
  active="$(systemctl is-active "$unit" 2>/dev/null || true)"
  enabled="$(systemctl is-enabled "$unit" 2>/dev/null || true)"
  printf "%s (%s)" "${active:-unknown}" "${enabled:-unknown}"
}

measure_lpstat() {
  local start end elapsed
  start="$(date +%s%3N)"
  lpstat -e >/dev/null 2>&1 || true
  end="$(date +%s%3N)"
  elapsed=$((end - start))
  awk "BEGIN { printf \"%.3f\", $elapsed / 1000 }"
}

mask_units() {
  local units=("$@")
  local to_stop=() to_disable=() to_mask=()
  for u in "${units[@]}"; do
    systemctl is-active --quiet "$u" 2>/dev/null && to_stop+=("$u")
    local en
    en="$(systemctl is-enabled "$u" 2>/dev/null || true)"
    [[ "$en" == "enabled" || "$en" == "enabled-runtime" || "$en" == "static" || "$en" == "indirect" ]] && to_disable+=("$u")
    [[ "$en" != "masked" ]] && to_mask+=("$u")
  done

  if ((${#to_stop[@]} > 0)); then
    sudo systemctl stop "${to_stop[@]}"
  fi
  if ((${#to_disable[@]} > 0)); then
    sudo systemctl disable "${to_disable[@]}" 2>/dev/null || true
  fi
  if ((${#to_mask[@]} > 0)); then
    sudo systemctl mask "${to_mask[@]}"
  fi
}

echo "=== Kubuntu/Mint Print Discovery Check (mode: $MODE) ==="
echo "avahi-daemon.socket  : $(unit_state avahi-daemon.socket)"
echo "avahi-daemon.service : $(unit_state avahi-daemon.service)"
echo "cups-browsed.service : $(unit_state cups-browsed.service)"

LPSTAT_SEC="$(measure_lpstat)"
echo "lpstat -e duration   : ${LPSTAT_SEC}s"

AVAHI_FAILED=0
if systemctl is-failed --quiet avahi-daemon.service 2>/dev/null || [[ "$(systemctl is-active avahi-daemon.service 2>/dev/null || true)" == "activating" ]]; then
  AVAHI_FAILED=1
fi

SLOW_LPSTAT="$(awk -v t="$LPSTAT_SEC" -v th="$THRESHOLD_SEC" 'BEGIN { print (t >= th) ? 1 : 0 }')"

case "$MODE" in
  --check|check)
    if ((AVAHI_FAILED == 1 || SLOW_LPSTAT == 1)); then
      echo "RESULT: NEEDS_FIX (avahi_failed=$AVAHI_FAILED, slow_lpstat=$SLOW_LPSTAT)"
      exit 1
    fi
    echo "RESULT: OK"
    ;;
  restore)
    echo "Unmasking avahi-daemon.socket, avahi-daemon.service, cups-browsed.service..."
    sudo systemctl unmask avahi-daemon.socket avahi-daemon.service cups-browsed.service 2>/dev/null || true
    sudo systemctl enable --now avahi-daemon.socket 2>/dev/null || true
    echo "RESULT: RESTORED"
    ;;
  apply)
    if ((AVAHI_FAILED == 1 || SLOW_LPSTAT == 1)); then
      echo "Applying fix (mask avahi socket/service + cups-browsed)..."
      mask_units avahi-daemon.socket avahi-daemon.service cups-browsed.service
      NEW_SEC="$(measure_lpstat)"
      echo "lpstat -e after fix  : ${NEW_SEC}s"
      echo "avahi-daemon.socket  : $(unit_state avahi-daemon.socket)"
      echo "avahi-daemon.service : $(unit_state avahi-daemon.service)"
      echo "cups-browsed.service : $(unit_state cups-browsed.service)"
    else
      echo "RESULT: OK (no changes needed)"
    fi
    ;;
esac
