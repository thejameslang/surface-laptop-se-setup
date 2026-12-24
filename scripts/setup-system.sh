#!/usr/bin/env bash
# scripts/setup-system.sh
#
# Idempotent, rollback-capable root/system setup for Microsoft Surface Laptop SE
# (Intel Celeron N4120 / UHD 600 / 8 GB RAM / eMMC) running Omarchy 4.6.2+.
#
# Manages:
#   - Thermal:  intel_rapl_msr early load + thermald 20-surface-se-rapl.conf drop-in
#               + thermal/thermal-conf.xml (75 C passive limit)
#   - Power:    UPower 50-surface-se-battery.conf (CriticalPowerAction=PowerOff)
#               + surface-se-power-profile D-Bus watcher (power-saver -> max_perf_pct=75)
#   - GPU HuC:  i915-glk-huc.conf (options i915 enable_guc=2) + omarchy-boot-rebuild
#   - eMMC:     99-z-emmc-dirty.conf (16 MiB bg / 64 MiB max dirty writeback)
#   - Idle pkg: ensures hypridle is installed for user-layer battery auto-suspend
#   - Hotkeys:  delegates to hotkeys/install.sh (treats exit 2 = Secure Boot skip cleanly)

set -euo pipefail

# sudo strips OMARCHY_PATH by default, which causes omarchy-i18n (invoked by
# `omarchy snapshot create`) to print "OMARCHY_PATH: unbound variable".
export OMARCHY_PATH="${OMARCHY_PATH:-/usr/share/omarchy}"

REPO_DIR="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"

DRY_RUN=0
ROLLBACK=0
THERMAL_ONLY=0
HOTKEYS_ONLY=0
NO_SNAPSHOT=0

# Source files in repo
SRC_RAPL_MOD="$REPO_DIR/power/intel-rapl.conf"
SRC_THERMALD_DROPIN="$REPO_DIR/power/20-surface-se-rapl.conf"
SRC_THERMAL_XML="$REPO_DIR/thermal/thermal-conf.xml"
SRC_UPOWER="$REPO_DIR/power/50-surface-se-battery.conf"
SRC_POWER_BIN="$REPO_DIR/power/surface-se-power-profile"
SRC_POWER_UNIT="$REPO_DIR/power/surface-se-power-profile.service"
SRC_I915_HUC="$REPO_DIR/power/i915-glk-huc.conf"
SRC_EMMC_SYSCTL="$REPO_DIR/power/99-z-emmc-dirty.conf"
HOTKEYS_INSTALLER="$REPO_DIR/hotkeys/install.sh"

# Destination paths on host
DST_RAPL_MOD="/etc/modules-load.d/intel-rapl.conf"
DST_THERMALD_DROPIN_DIR="/etc/systemd/system/thermald.service.d"
DST_THERMALD_DROPIN="$DST_THERMALD_DROPIN_DIR/20-surface-se-rapl.conf"
DST_THERMAL_XML="/etc/thermald/thermal-conf.xml"
DST_UPOWER="/etc/UPower/UPower.conf.d/50-surface-se-battery.conf"
DST_POWER_BIN="/usr/local/bin/surface-se-power-profile"
DST_POWER_UNIT="/etc/systemd/system/surface-se-power-profile.service"
DST_I915_HUC="/etc/modprobe.d/i915-glk-huc.conf"
DST_EMMC_SYSCTL="/etc/sysctl.d/99-z-emmc-dirty.conf"
MAX_PERF_PATH="/sys/devices/system/cpu/intel_pstate/max_perf_pct"

usage() {
  cat <<'EOF'
Usage: scripts/setup-system.sh [OPTIONS]

Options:
  --dry-run        Show planned changes without modifying the system (no root needed)
  --rollback       Remove all system tweaks installed by this script
  --thermal-only   Only apply (or roll back) thermald RAPL + 75 C limit
  --hotkeys-only   Only run (or uninstall) hotkeys/install.sh
  --no-snapshot    Skip automatic `omarchy snapshot create` before applying changes
  -h, --help       Show this help message
EOF
}

for arg in "$@"; do
  case "$arg" in
    --dry-run)      DRY_RUN=1 ;;
    --rollback)     ROLLBACK=1 ;;
    --thermal-only) THERMAL_ONLY=1 ;;
    --hotkeys-only) HOTKEYS_ONLY=1 ;;
    --no-snapshot)  NO_SNAPSHOT=1 ;;
    -h|--help)      usage; exit 0 ;;
    *)
      echo "Unknown option: $arg (try --help)" >&2
      exit 2
      ;;
  esac
done

if (( THERMAL_ONLY && HOTKEYS_ONLY )); then
  echo "Error: --thermal-only and --hotkeys-only cannot be combined." >&2
  exit 2
fi

if (( DRY_RUN == 0 && EUID != 0 )); then
  echo "Error: root privileges are required (run with sudo, or pass --dry-run)." >&2
  exit 1
fi

log() {
  printf '[setup-system] %s\n' "$*"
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

# Copies $1 -> $2 with mode $3 if missing or different.
# Optional $4=1 backs up an existing differing file once as $2.bak.<epoch>.
# Returns 0 if changed (or would change in dry-run), 1 if already up to date.
install_managed_file() {
  local src=$1 dst=$2 mode=$3 do_backup=${4:-0}

  if [[ ! -r "$src" ]]; then
    echo "Error: missing source file: $src" >&2
    exit 1
  fi

  if [[ -f "$dst" ]] && cmp -s "$src" "$dst"; then
    log "Already up to date: $dst"
    return 1
  fi

  if (( DRY_RUN )); then
    if (( do_backup )) && [[ -f "$dst" ]]; then
      log "[dry-run] would back up existing $dst -> $dst.bak.<timestamp>"
    fi
    log "[dry-run] would install $dst (mode $mode) from ${src#"$REPO_DIR/"}"
    return 0
  fi

  if (( do_backup )) && [[ -f "$dst" ]]; then
    local backup="${dst}.bak.$(date +%s)"
    cp -p "$dst" "$backup"
    log "Backed up existing config: $backup"
  fi

  install -D -m "$mode" "$src" "$dst"
  log "Installed $dst (mode $mode)"
  return 0
}

# Removes $1 if present. Returns 0 if removed (or would remove), 1 if absent.
remove_managed_file() {
  local path=$1
  if [[ ! -e "$path" ]]; then
    log "Already absent: $path"
    return 1
  fi
  if (( DRY_RUN )); then
    log "[dry-run] would remove $path"
    return 0
  fi
  rm -f "$path"
  log "Removed $path"
  return 0
}

SNAPSHOT_TAKEN=0
ensure_snapshot() {
  if (( SNAPSHOT_TAKEN || NO_SNAPSHOT )); then
    return 0
  fi
  SNAPSHOT_TAKEN=1
  if ! command -v omarchy >/dev/null 2>&1; then
    log "Warning: 'omarchy' command not found; skipping pre-change snapshot."
    return 0
  fi
  log "Creating pre-change Btrfs snapshot via 'omarchy snapshot create'..."
  run_cmd omarchy snapshot create
}

file_needs_install() {
  local src=$1 dst=$2
  [[ ! -f "$dst" ]] || ! cmp -s "$src" "$dst"
}

apply_will_mutate() {
  if (( HOTKEYS_ONLY == 0 )); then
    file_needs_install "$SRC_RAPL_MOD" "$DST_RAPL_MOD" && return 0
    file_needs_install "$SRC_THERMALD_DROPIN" "$DST_THERMALD_DROPIN" && return 0
    file_needs_install "$SRC_THERMAL_XML" "$DST_THERMAL_XML" && return 0
  fi
  if (( THERMAL_ONLY == 0 && HOTKEYS_ONLY == 0 )); then
    file_needs_install "$SRC_UPOWER" "$DST_UPOWER" && return 0
    file_needs_install "$SRC_POWER_BIN" "$DST_POWER_BIN" && return 0
    file_needs_install "$SRC_POWER_UNIT" "$DST_POWER_UNIT" && return 0
    file_needs_install "$SRC_I915_HUC" "$DST_I915_HUC" && return 0
    file_needs_install "$SRC_EMMC_SYSCTL" "$DST_EMMC_SYSCTL" && return 0
    pacman -Q hypridle >/dev/null 2>&1 || return 0
  fi
  if (( THERMAL_ONLY == 0 )); then
    # Hotkeys may install DKMS when Secure Boot lockdown is not active
    if ! grep -q '\[integrity\]' /sys/kernel/security/lockdown 2>/dev/null && \
       ! grep -qw 'lockdown=integrity' /proc/cmdline 2>/dev/null; then
      return 0
    fi
  fi
  return 1
}

rollback_will_mutate() {
  if (( HOTKEYS_ONLY == 0 )); then
    [[ -e "$DST_RAPL_MOD" || -e "$DST_THERMALD_DROPIN" || -e "$DST_THERMAL_XML" ]] && return 0
  fi
  if (( THERMAL_ONLY == 0 && HOTKEYS_ONLY == 0 )); then
    [[ -e "$DST_UPOWER" || -e "$DST_POWER_BIN" || -e "$DST_POWER_UNIT" || -e "$DST_I915_HUC" || -e "$DST_EMMC_SYSCTL" ]] && return 0
  fi
  if (( THERMAL_ONLY == 0 )); then
    if [[ -e /etc/modules-load.d/surface-laptop-se-buttons.conf ]] || \
       compgen -G "/usr/src/surface_laptop_se_buttons-*" >/dev/null 2>&1 || \
       compgen -G "/usr/src/surface-laptop-se-buttons-*" >/dev/null 2>&1; then
      return 0
    fi
  fi
  return 1
}

do_apply_thermal() {
  local changed=0
  log "Configuring thermald (intel_rapl_msr early load + 20-surface-se-rapl.conf + 75 C limit)..."
  install_managed_file "$SRC_RAPL_MOD" "$DST_RAPL_MOD" 0644 0 && changed=1 || true
  install_managed_file "$SRC_THERMALD_DROPIN" "$DST_THERMALD_DROPIN" 0644 0 && changed=1 || true
  install_managed_file "$SRC_THERMAL_XML" "$DST_THERMAL_XML" 0644 1 && changed=1 || true

  if (( changed )); then
    run_cmd modprobe intel_rapl_msr
    run_cmd systemctl daemon-reload
    run_cmd systemctl enable thermald.service
    run_cmd systemctl restart thermald.service
  fi
}

do_apply_power_and_storage() {
  local power_changed=0 huc_changed=0

  log "Configuring UPower critical power action (CriticalPowerAction=PowerOff)..."
  if install_managed_file "$SRC_UPOWER" "$DST_UPOWER" 0644 0; then
    run_cmd systemctl restart upower.service
  fi

  log "Configuring Surface SE power-saver helper (max_perf_pct=75 in power-saver)..."
  install_managed_file "$SRC_POWER_BIN" "$DST_POWER_BIN" 0755 0 && power_changed=1 || true
  install_managed_file "$SRC_POWER_UNIT" "$DST_POWER_UNIT" 0644 0 && power_changed=1 || true
  if (( power_changed )) || ! systemctl is-enabled --quiet surface-se-power-profile.service 2>/dev/null; then
    run_cmd systemctl daemon-reload
    run_cmd systemctl enable --now surface-se-power-profile.service
  fi

  log "Configuring Intel UHD 600 HuC firmware (options i915 enable_guc=2)..."
  if install_managed_file "$SRC_I915_HUC" "$DST_I915_HUC" 0644 0; then
    huc_changed=1
    log "Rebuilding initramfs & systemd-boot image via omarchy-boot-rebuild..."
    run_cmd omarchy-boot-rebuild
  fi

  log "Configuring eMMC dirty-page writeback limits (16 MiB / 64 MiB)..."
  if install_managed_file "$SRC_EMMC_SYSCTL" "$DST_EMMC_SYSCTL" 0644 0; then
    run_cmd sysctl --system
  fi

  log "Ensuring hypridle is installed (for user-layer battery-only auto-suspend)..."
  if pacman -Q hypridle >/dev/null 2>&1; then
    log "Already installed: hypridle"
  else
    run_cmd pacman -S --needed --noconfirm hypridle
  fi

  if (( huc_changed )); then
    log "Note: Reboot required for Intel HuC (i915.enable_guc=2) to take effect."
  fi
}

do_apply_hotkeys() {
  if [[ ! -f "$HOTKEYS_INSTALLER" ]]; then
    echo "Error: missing hotkey installer: $HOTKEYS_INSTALLER" >&2
    exit 1
  fi
  log "Running EC hotkeys installer (hotkeys/install.sh)..."
  local rc=0
  if (( DRY_RUN )); then
    bash "$HOTKEYS_INSTALLER" --dry-run || rc=$?
  else
    bash "$HOTKEYS_INSTALLER" || rc=$?
  fi

  if (( rc == 0 )); then
    log "Hotkeys step completed."
  elif (( rc == 2 )); then
    log "Hotkeys DKMS skipped cleanly (Secure Boot lockdown=integrity active); user layer will configure fallback chords."
  else
    echo "Error: hotkeys/install.sh exited with status $rc." >&2
    return "$rc"
  fi
}

do_rollback_thermal() {
  local removed=0
  log "Rolling back thermald configuration..."
  remove_managed_file "$DST_RAPL_MOD" && removed=1 || true
  remove_managed_file "$DST_THERMALD_DROPIN" && removed=1 || true
  remove_managed_file "$DST_THERMAL_XML" && removed=1 || true

  if (( removed )); then
    if (( DRY_RUN )); then
      log "[dry-run] would rmdir --ignore-fail-on-non-empty $DST_THERMALD_DROPIN_DIR"
    elif [[ -d "$DST_THERMALD_DROPIN_DIR" ]]; then
      rmdir --ignore-fail-on-non-empty "$DST_THERMALD_DROPIN_DIR"
    fi
    run_cmd systemctl daemon-reload
    run_cmd systemctl restart thermald.service
  fi
}

do_rollback_power_and_storage() {
  local power_removed=0 huc_removed=0

  log "Rolling back UPower battery drop-in..."
  if remove_managed_file "$DST_UPOWER"; then
    run_cmd systemctl restart upower.service
  fi

  log "Rolling back Surface SE power-saver helper..."
  if [[ -e "$DST_POWER_UNIT" ]] || systemctl is-enabled --quiet surface-se-power-profile.service 2>/dev/null; then
    run_cmd systemctl disable --now surface-se-power-profile.service || true
    power_removed=1
  fi
  remove_managed_file "$DST_POWER_UNIT" && power_removed=1 || true
  remove_managed_file "$DST_POWER_BIN" && power_removed=1 || true
  if (( power_removed )); then
    if (( DRY_RUN )); then
      log "[dry-run] would restore $MAX_PERF_PATH = 100"
    elif [[ -w "$MAX_PERF_PATH" ]]; then
      printf '100\n' >"$MAX_PERF_PATH" 2>/dev/null || true
    fi
    run_cmd systemctl daemon-reload
  fi

  log "Rolling back Intel UHD 600 HuC config..."
  if remove_managed_file "$DST_I915_HUC"; then
    huc_removed=1
    log "Rebuilding initramfs & systemd-boot image via omarchy-boot-rebuild..."
    run_cmd omarchy-boot-rebuild
  fi

  log "Rolling back eMMC dirty-page sysctl..."
  if remove_managed_file "$DST_EMMC_SYSCTL"; then
    run_cmd sysctl --system
  fi

  log "Leaving hypridle package installed (in case used independently)."
  if (( huc_removed )); then
    log "Note: Reboot required to deactivate Intel HuC (i915.enable_guc=2)."
  fi
}

do_rollback_hotkeys() {
  if [[ ! -f "$HOTKEYS_INSTALLER" ]]; then
    log "Hotkeys installer not found ($HOTKEYS_INSTALLER); skipping."
    return 0
  fi
  log "Rolling back EC hotkeys DKMS module..."
  if (( DRY_RUN )); then
    bash "$HOTKEYS_INSTALLER" --uninstall --dry-run
  else
    bash "$HOTKEYS_INSTALLER" --uninstall
  fi
}

if (( ROLLBACK )); then
  if rollback_will_mutate; then
    ensure_snapshot
  else
    log "Nothing to roll back; skipping snapshot."
  fi
  (( HOTKEYS_ONLY == 0 )) && do_rollback_thermal
  (( THERMAL_ONLY == 0 && HOTKEYS_ONLY == 0 )) && do_rollback_power_and_storage
  (( THERMAL_ONLY == 0 )) && do_rollback_hotkeys
  log "System rollback complete."
else
  if apply_will_mutate; then
    ensure_snapshot
  else
    log "All managed system configs are already up to date; skipping snapshot."
  fi
  (( HOTKEYS_ONLY == 0 )) && do_apply_thermal
  (( THERMAL_ONLY == 0 && HOTKEYS_ONLY == 0 )) && do_apply_power_and_storage
  (( THERMAL_ONLY == 0 )) && do_apply_hotkeys
  log "System setup complete."
fi
