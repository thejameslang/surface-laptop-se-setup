#!/bin/bash
# Clone-and-run Omarchy 4.6.2 setup for the Microsoft Surface Laptop SE (8GB RAM).
#
# Cleanly orchestrates two layers:
#   - System layer (scripts/setup-system.sh, requires sudo in live mode):
#       thermald 75 C passive limit + cold-boot RAPL race fix, UPower battery
#       cutout guard, functional power-saver profile helper, Intel UHD 600 HuC
#       firmware + omarchy-boot-rebuild, eMMC dirty-page tuning, hypridle pkg,
#       and EC hotkey DKMS driver (cleanly skipped under Secure Boot lockdown).
#   - User layer (scripts/setup-user.sh, runs as your desktop user — never root):
#       GDK_SCALE=1 monitor fix, compact 1366x768 gaps/borders/padding/clock,
#       touchpad natural_scroll, Search key (+ Secure Boot fallback chords),
#       browser-prewarm mask (~1.3 GB RAM freed), Intel iHD VA-API env, battery
#       20-min idle auto-suspend, and optional --lean-gpu mode.
#
# Usage:
#   ./setup.sh [OPTIONS]
#   ./setup.sh --dry-run
#   ./setup.sh --rollback
set -euo pipefail

HERE="$(dirname "$(readlink -f "$0")")"
SYS_SCRIPT="$HERE/scripts/setup-system.sh"
USR_SCRIPT="$HERE/scripts/setup-user.sh"

DRY_RUN=0
ROLLBACK=0
LEAN_GPU=0
SYSTEM_ONLY=0
USER_ONLY=0
THERMAL_ONLY=0
HOTKEYS_ONLY=0
NO_SNAPSHOT=0
FORCE=0

usage() {
	cat <<'EOF'
Usage: ./setup.sh [OPTIONS]

Configure a Microsoft Surface Laptop SE running Omarchy 4.6.2.
Run as your normal user (recommended); sudo is invoked only for the system layer.

Options:
  --dry-run        Preview all system and user changes without sudo or edits
  --rollback       Revert all system and user tweaks cleanly
  --lean-gpu       Opt-in: disable blur, window transparency, and screensaver
                   to save ~0.4-1.0 W & UHD 600 bandwidth (off by default to
                   preserve Omarchy's visual flair)
  --system-only    Run only scripts/setup-system.sh
  --user-only      Run only scripts/setup-user.sh (no sudo)
  --thermal-only   Run only the thermald 75 C + RAPL boot-race fix (system layer)
  --hotkeys-only   Run only hotkey driver (system) + Search/fallback bindings (user)
  --no-snapshot    Skip pre-change 'omarchy snapshot create' in system layer
  --force          Run even if DMI product_name is not "Surface Laptop SE"
  -h, --help       Show this help message
EOF
}

for arg in "$@"; do
	case "$arg" in
	--dry-run) DRY_RUN=1 ;;
	--rollback) ROLLBACK=1 ;;
	--lean-gpu) LEAN_GPU=1 ;;
	--system-only) SYSTEM_ONLY=1 ;;
	--user-only) USER_ONLY=1 ;;
	--thermal-only) THERMAL_ONLY=1 ;;
	--hotkeys-only) HOTKEYS_ONLY=1 ;;
	--no-snapshot) NO_SNAPSHOT=1 ;;
	--force) FORCE=1 ;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		echo "Unknown option: $arg (try --help)" >&2
		exit 2
		;;
	esac
done

# Validate mutually exclusive options.
if [ "$SYSTEM_ONLY" -eq 1 ] && [ "$USER_ONLY" -eq 1 ]; then
	echo "Error: --system-only and --user-only cannot be used together." >&2
	exit 2
fi
if [ "$THERMAL_ONLY" -eq 1 ] && [ "$HOTKEYS_ONLY" -eq 1 ]; then
	echo "Error: --thermal-only and --hotkeys-only cannot be used together." >&2
	exit 2
fi
if [ "$THERMAL_ONLY" -eq 1 ] && [ "$USER_ONLY" -eq 1 ]; then
	echo "Error: --thermal-only applies only to the system layer and cannot be combined with --user-only." >&2
	exit 2
fi

# Verify hardware DMI unless --force is passed.
product=$(cat /sys/class/dmi/id/product_name 2>/dev/null || true)
if [ "$product" != "Surface Laptop SE" ] && [ "$FORCE" -eq 0 ]; then
	if [ "$DRY_RUN" -eq 1 ]; then
		echo "Warning: DMI product_name is '${product:-unknown}' (expected 'Surface Laptop SE'); continuing because --dry-run is set." >&2
	else
		echo "This machine reports DMI product_name '${product:-unknown}', not 'Surface Laptop SE'." >&2
		echo "Nothing was changed. Re-run with --force to override." >&2
		exit 1
	fi
fi

run_system=1
run_user=1
[ "$USER_ONLY" -eq 1 ] && run_system=0
[ "$SYSTEM_ONLY" -eq 1 ] && run_user=0
[ "$THERMAL_ONLY" -eq 1 ] && run_user=0

if [ "$LEAN_GPU" -eq 1 ] && [ "$run_user" -eq 0 ]; then
	echo "Note: --lean-gpu only affects the user layer (skipped with --system-only / --thermal-only)." >&2
fi

sys_args=()
[ "$DRY_RUN" -eq 1 ] && sys_args+=(--dry-run)
[ "$ROLLBACK" -eq 1 ] && sys_args+=(--rollback)
[ "$THERMAL_ONLY" -eq 1 ] && sys_args+=(--thermal-only)
[ "$HOTKEYS_ONLY" -eq 1 ] && sys_args+=(--hotkeys-only)
[ "$NO_SNAPSHOT" -eq 1 ] && sys_args+=(--no-snapshot)

usr_args=()
[ "$DRY_RUN" -eq 1 ] && usr_args+=(--dry-run)
[ "$ROLLBACK" -eq 1 ] && usr_args+=(--rollback)
[ "$LEAN_GPU" -eq 1 ] && usr_args+=(--lean-gpu)
[ "$HOTKEYS_ONLY" -eq 1 ] && usr_args+=(--hotkeys-only)

invoking_user() {
	if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
		echo "$SUDO_USER"
	elif [ -n "${PKEXEC_UID:-}" ] && [ "$PKEXEC_UID" != "0" ]; then
		id -un "$PKEXEC_UID"
	fi
}

run_user_layer() {
	[ -f "$USR_SCRIPT" ] || {
		echo "Error: missing $USR_SCRIPT" >&2
		return 1
	}

	if [ "$(id -u)" -ne 0 ]; then
		bash "$USR_SCRIPT" "${usr_args[@]}"
		return $?
	fi

	# Invoked via sudo/pkexec: drop privileges back to the real desktop user
	# so ~/.config/ never gets root-owned files, while preserving session env.
	local target_user target_uid target_home runtime_dir
	target_user=$(invoking_user || true)
	if [ -z "$target_user" ]; then
		echo "Warning: running directly as root without SUDO_USER; skipping user layer." >&2
		echo "Run './setup.sh --user-only' as your regular desktop user." >&2
		return 1
	fi

	target_uid=$(id -u "$target_user")
	target_home=$(getent passwd "$target_user" | cut -d: -f6)
	runtime_dir="${XDG_RUNTIME_DIR:-/run/user/$target_uid}"

	local env_args=(
		"HOME=$target_home"
		"USER=$target_user"
		"LOGNAME=$target_user"
		"XDG_RUNTIME_DIR=$runtime_dir"
	)

	local dbus_addr="${DBUS_SESSION_BUS_ADDRESS:-}"
	if [ -z "$dbus_addr" ] && [ -S "$runtime_dir/bus" ]; then
		dbus_addr="unix:path=$runtime_dir/bus"
	fi
	[ -n "$dbus_addr" ] && env_args+=("DBUS_SESSION_BUS_ADDRESS=$dbus_addr")

	local hypr_sig="${HYPRLAND_INSTANCE_SIGNATURE:-}"
	if [ -z "$hypr_sig" ] && [ -d "$runtime_dir/hypr" ]; then
		local sock_dir
		for sock_dir in "$runtime_dir/hypr"/*; do
			if [ -S "$sock_dir/.socket.sock" ]; then
				hypr_sig=$(basename "$sock_dir")
				break
			fi
		done
	fi
	[ -n "$hypr_sig" ] && env_args+=("HYPRLAND_INSTANCE_SIGNATURE=$hypr_sig")

	local wl_disp="${WAYLAND_DISPLAY:-}"
	if [ -z "$wl_disp" ] && [ -S "$runtime_dir/wayland-1" ]; then
		wl_disp="wayland-1"
	fi
	[ -n "$wl_disp" ] && env_args+=("WAYLAND_DISPLAY=$wl_disp")

	runuser -u "$target_user" -- env "${env_args[@]}" bash "$USR_SCRIPT" "${usr_args[@]}"
}

run_system_layer() {
	[ -f "$SYS_SCRIPT" ] || {
		echo "Error: missing $SYS_SCRIPT" >&2
		return 1
	}

	if [ "$DRY_RUN" -eq 1 ] || [ "$(id -u)" -eq 0 ]; then
		bash "$SYS_SCRIPT" "${sys_args[@]}"
	else
		sudo env "OMARCHY_PATH=${OMARCHY_PATH:-/usr/share/omarchy}" bash "$SYS_SCRIPT" "${sys_args[@]}"
	fi
}

sys_status=skipped
usr_status=skipped

if [ "$run_system" -eq 1 ]; then
	echo "==> System layer ($SYS_SCRIPT ${sys_args[*]:-})"
	if run_system_layer; then
		sys_status=ok
	else
		sys_status=FAILED
	fi
fi

if [ "$run_user" -eq 1 ]; then
	echo
	echo "==> User layer ($USR_SCRIPT ${usr_args[*]:-})"
	if run_user_layer; then
		usr_status=ok
	else
		usr_status=FAILED
	fi
fi

echo
echo "==> Summary"
echo "    System layer: $sys_status"
echo "    User layer:   $usr_status"

if [ "$sys_status" = FAILED ] || [ "$usr_status" = FAILED ]; then
	exit 1
fi

if [ "$DRY_RUN" -eq 0 ] && [ "$sys_status" = ok ]; then
	echo
	if [ "$ROLLBACK" -eq 1 ]; then
		echo "Rollback complete. Reboot to apply initramfs/kernel parameter changes."
	else
		echo "Setup complete. Reboot to activate Intel HuC firmware and verify cold-boot thermald RAPL."
	fi
fi
