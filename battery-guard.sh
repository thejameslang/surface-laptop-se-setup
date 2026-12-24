#!/usr/bin/env bash
# battery-guard.sh
#
# Optional standalone opt-in for Surface Laptop SE units whose battery gauge
# drops straight from ~3% to 0% before UPower's default 2% shutdown threshold.
# Installs /etc/UPower/UPower.conf.d/60-surface-se-battery-guard.conf
# (PercentageLow=20.0, PercentageCritical=10.0, PercentageAction=6.0,
# CriticalPowerAction=PowerOff) and restarts upower.service.
#
# --status, --dry-run, and --help run without sudo.
# Live apply and --rollback auto-elevate via sudo when run as a normal user.

set -euo pipefail

HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
SRC_GUARD="$HERE/power/60-surface-se-battery-guard.conf"
DST_GUARD="/etc/UPower/UPower.conf.d/60-surface-se-battery-guard.conf"

DRY_RUN=0
ROLLBACK=0
STATUS=0
NO_SNAPSHOT=0

usage() {
  cat <<'EOF'
Usage: ./battery-guard.sh [OPTIONS]

Optional UPower threshold guard for Surface Laptop SE units with a 3%->0%
battery gauge cliff. Raises PercentageCritical to 10% and PercentageAction
to 6% (with CriticalPowerAction=PowerOff).

Options:
  --status        Show guard install state and effective UPower policy (no sudo)
  --dry-run       Show planned changes without modifying the system (no sudo)
  --rollback      Remove 60-surface-se-battery-guard.conf and restore stock thresholds
  --no-snapshot   Skip automatic `omarchy snapshot create` before live changes
  -h, --help      Show this help message
EOF
}

for arg in "$@"; do
  case "$arg" in
    --dry-run)     DRY_RUN=1 ;;
    --rollback)    ROLLBACK=1 ;;
    --status)      STATUS=1 ;;
    --no-snapshot) NO_SNAPSHOT=1 ;;
    -h|--help)     usage; exit 0 ;;
    *)
      echo "Unknown option: $arg (try --help)" >&2
      exit 2
      ;;
  esac
done

log() {
  printf '[battery-guard] %s\n' "$*"
}

run_cmd() {
  if (( DRY_RUN )); then
    printf '  [dry-run] would run:'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

# Parse effective UPower policy across /etc/UPower/UPower.conf and sorted
# [0-9][0-9]-*.conf drop-ins (matching UPower's exact override precedence).
show_status() {
  if [[ -f "$DST_GUARD" ]]; then
    if [[ -r "$SRC_GUARD" ]] && cmp -s "$SRC_GUARD" "$DST_GUARD"; then
      echo "Battery guard: ENABLED ($DST_GUARD)"
    else
      echo "Battery guard: PRESENT (differs from repo: $DST_GUARD)"
    fi
  else
    echo "Battery guard: DISABLED ($DST_GUARD not installed)"
  fi

  local files=()
  [[ -r /etc/UPower/UPower.conf ]] && files+=(/etc/UPower/UPower.conf)
  local f
  shopt -s nullglob
  for f in /etc/UPower/UPower.conf.d/[0-9][0-9]-*.conf; do
    [[ -r "$f" ]] && files+=("$f")
  done
  shopt -u nullglob

  if (( ${#files[@]} == 0 )); then
    echo "Effective UPower config: (no readable UPower.conf found)"
    return 0
  fi

  echo "Active UPower config files:"
  for f in "${files[@]}"; do
    echo "  - $f"
  done

  echo "Effective UPower thresholds:"
  awk -F= '
    /^[[:space:]]*\[/ { in_upower = ($0 ~ /^[[:space:]]*\[UPower\][[:space:]]*$/) ; next }
    !in_upower || /^[[:space:]]*(#|$)/ { next }
    {
      key = $1; sub(/^[[:space:]]+|[[:space:]]+$/, "", key)
      val = $2; sub(/^[[:space:]]+|[[:space:]]+$/, "", val)
      if (key == "UsePercentageForPolicy" || key == "PercentageLow" ||
          key == "PercentageCritical" || key == "PercentageAction" ||
          key == "CriticalPowerAction") {
        eff[key] = val
      }
    }
    END {
      order[1] = "UsePercentageForPolicy"
      order[2] = "PercentageLow"
      order[3] = "PercentageCritical"
      order[4] = "PercentageAction"
      order[5] = "CriticalPowerAction"
      for (i = 1; i <= 5; i++) {
        k = order[i]
        if (k in eff) printf "  %-24s = %s\n", k, eff[k]
      }
    }
  ' "${files[@]}"
}

if (( STATUS )); then
  show_status
  exit 0
fi

if (( DRY_RUN == 0 && EUID != 0 )); then
  exec sudo bash "$0" "$@"
fi

ensure_snapshot() {
  if (( NO_SNAPSHOT )); then
    log "Skipping snapshot (--no-snapshot)."
    return 0
  fi
  if ! command -v omarchy >/dev/null 2>&1; then
    log "Warning: 'omarchy' command not found; skipping pre-change snapshot."
    return 0
  fi
  log "Creating pre-change Btrfs snapshot via 'omarchy snapshot create'..."
  run_cmd omarchy snapshot create
}

if (( ROLLBACK )); then
  if [[ ! -e "$DST_GUARD" ]]; then
    log "Already absent: $DST_GUARD (nothing to roll back; skipping snapshot)."
    exit 0
  fi
  ensure_snapshot
  if (( DRY_RUN )); then
    log "[dry-run] would remove $DST_GUARD"
  else
    rm -f "$DST_GUARD"
    log "Removed $DST_GUARD"
  fi
  run_cmd systemctl restart upower.service
  log "Battery guard rollback complete (stock UPower 2%/5%/20% thresholds restored)."
else
  if [[ ! -r "$SRC_GUARD" ]]; then
    echo "Error: missing source file: $SRC_GUARD" >&2
    exit 1
  fi
  if [[ -f "$DST_GUARD" ]] && cmp -s "$SRC_GUARD" "$DST_GUARD"; then
    log "Already up to date: $DST_GUARD (skipping snapshot)."
    exit 0
  fi
  ensure_snapshot
  if (( DRY_RUN )); then
    log "[dry-run] would install $DST_GUARD (mode 0644) from power/60-surface-se-battery-guard.conf"
  else
    install -D -m 0644 "$SRC_GUARD" "$DST_GUARD"
    log "Installed $DST_GUARD (mode 0644)"
  fi
  run_cmd systemctl restart upower.service
  log "Battery guard enabled (PercentageCritical=10%, PercentageAction=6%, CriticalPowerAction=PowerOff)."
fi
