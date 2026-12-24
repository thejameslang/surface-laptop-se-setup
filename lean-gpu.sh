#!/bin/bash
# Optional lean-GPU / maximum-battery mode for Omarchy 4.6.2 on the
# Microsoft Surface Laptop SE (Intel UHD 600, 8 GB RAM).
#
# By default, ./setup.sh preserves Omarchy's visual flair. Run ./lean-gpu.sh
# anytime to trade visual flair for ~0.4-1.0 W battery savings and extra UHD 600
# headroom, and run ./lean-gpu.sh --rollback to restore full visual flair.
#
# Usage: ./lean-gpu.sh [--no-animations] [--no-fcitx5] [--dry-run] [--rollback] [--status] [-h|--help]
#
# Must be run as the normal desktop user (NOT root / sudo).

set -euo pipefail

STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
OMARCHY_TOGGLES="$STATE_HOME/omarchy/toggles"
SCREENSAVER_OFF_FLAG="$OMARCHY_TOGGLES/screensaver-off"
NO_ANIMATIONS_FLAG="$OMARCHY_TOGGLES/hypr/no-animations.lua"
SURFACE_STATE_DIR="$STATE_HOME/surface-laptop-se"
LEAN_GPU_MARKER="$SURFACE_STATE_DIR/lean-gpu-applied"
FCITX5_UNIT="omarchy-fcitx5.service"

dry_run=0
rollback=0
status_only=0
no_animations=0
no_fcitx5=0

usage() {
	cat <<'EOF'
Usage: ./lean-gpu.sh [OPTIONS]

Optional maximum-performance / battery mode for Omarchy 4.6.2 on Surface Laptop SE.
Disables global 2-pass dock blur, window alpha compositing, and the visual
screensaver (keeping the D-Bus video-playback inhibitor active).
Must be run as your normal desktop user (never with sudo).

Options:
  --no-animations  Also disable Hyprland window animations (omarchy toggle animations off)
  --no-fcitx5      Also mask omarchy-fcitx5.service (~92 MB RAM saved on English-only
                   laptops by keeping fcitx5 and Xwayland dormant until needed; disables
                   CJK IME and Shift+CapsLock XCompose)
  --dry-run        Show planned actions without making changes
  --rollback       Restore Omarchy visual flair (dock auto, transparent windows,
                   screensaver on, animations on if disabled, unmask fcitx5 if masked)
  --status         Print current lean-GPU / visual-flair state and exit
  -h, --help       Show this help message
EOF
}

for arg in "$@"; do
	case "$arg" in
	--dry-run) dry_run=1 ;;
	--rollback) rollback=1 ;;
	--status) status_only=1 ;;
	--no-animations) no_animations=1 ;;
	--no-fcitx5) no_fcitx5=1 ;;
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

if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
	echo "Refusing to run as root (EUID=0). Run ./lean-gpu.sh as your normal desktop user." >&2
	exit 1
fi

log() { printf '%s\n' "$*"; }
step() { printf '\n==> %s\n' "$*"; }
dry() { printf '[dry-run] %s\n' "$*"; }

omarchy_available() {
	command -v omarchy >/dev/null 2>&1
}

is_fcitx5_masked() {
	local link="$HOME/.config/systemd/user/$FCITX5_UNIT"
	if [[ -L "$link" ]] && [[ "$(readlink -f "$link" 2>/dev/null || true)" == "/dev/null" ]]; then
		return 0
	fi
	local state
	state=$(systemctl --user is-enabled "$FCITX5_UNIT" 2>/dev/null || true)
	[[ "$state" == "masked" ]]
}

show_status() {
	local dock_bg="unknown"
	local win_trans="unknown"
	local blur_state="unavailable (no Hyprland IPC)"
	local screensaver_state="on"
	local anim_state="on"
	local fcitx_state="enabled/default"

	if omarchy_available; then
		dock_bg=$(omarchy dock background 2>/dev/null || echo "unknown")
		win_trans=$(omarchy hyprland window transparency 2>/dev/null || echo "unknown")
	fi
	if command -v hyprctl >/dev/null 2>&1 && hyprctl monitors >/dev/null 2>&1; then
		blur_state=$(hyprctl getoption decoration:blur:enabled 2>/dev/null | awk '/^(int|bool):/ { print $2; exit }' || echo "unknown")
	fi
	[[ -f "$SCREENSAVER_OFF_FLAG" ]] && screensaver_state="off"
	[[ -f "$NO_ANIMATIONS_FLAG" ]] && anim_state="off"
	if is_fcitx5_masked; then
		fcitx_state="masked"
	elif command -v systemctl >/dev/null 2>&1; then
		fcitx_state=$(systemctl --user is-active "$FCITX5_UNIT" 2>/dev/null || echo "inactive")
	fi

	printf 'Surface Laptop SE lean-GPU status:\n'
	printf '  dock background:     %s\n' "$dock_bg"
	printf '  window transparency: %s\n' "$win_trans"
	printf '  hyprland blur:       %s\n' "$blur_state"
	printf '  visual screensaver:  %s\n' "$screensaver_state"
	printf '  window animations:   %s\n' "$anim_state"
	printf '  omarchy-fcitx5:      %s\n' "$fcitx_state"
	printf '  lean-gpu marker:     %s\n' "$([[ -f "$LEAN_GPU_MARKER" ]] && echo "present" || echo "absent")"
}

if [[ "$status_only" -eq 1 ]]; then
	show_status
	exit 0
fi

if [[ "$rollback" -eq 1 ]]; then
	step "Restoring Omarchy visual flair (lean-GPU rollback)"
	if omarchy_available; then
		if [[ "$dry_run" -eq 1 ]]; then
			dry "Would run: omarchy dock background auto"
			dry "Would run: omarchy hyprland window transparency transparent"
			if [[ -f "$SCREENSAVER_OFF_FLAG" ]]; then
				dry "Would run: omarchy toggle screensaver (to re-enable screensaver)"
			else
				dry "Visual screensaver is already enabled"
			fi
			if [[ -f "$NO_ANIMATIONS_FLAG" || "$no_animations" -eq 1 ]]; then
				dry "Would run: omarchy toggle animations on"
			else
				dry "Window animations are already enabled"
			fi
		else
			omarchy dock background auto
			omarchy hyprland window transparency transparent
			if [[ -f "$SCREENSAVER_OFF_FLAG" ]]; then
				omarchy toggle screensaver
			fi
			if [[ -f "$NO_ANIMATIONS_FLAG" || "$no_animations" -eq 1 ]]; then
				omarchy toggle animations on
			fi
			log "  reverted: dock background=auto, window transparency=transparent, screensaver=on, animations=on"
		fi
	else
		log "  skip: omarchy CLI not found"
	fi

	if is_fcitx5_masked || [[ "$no_fcitx5" -eq 1 ]]; then
		if [[ "$dry_run" -eq 1 ]]; then
			dry "Would run: systemctl --user unmask $FCITX5_UNIT && systemctl --user start $FCITX5_UNIT"
		elif command -v systemctl >/dev/null 2>&1; then
			systemctl --user unmask "$FCITX5_UNIT"
			systemctl --user start "$FCITX5_UNIT" 2>/dev/null || true
			log "  reverted: unmasked $FCITX5_UNIT"
		fi
	fi

	if [[ "$dry_run" -eq 1 ]]; then
		[[ -f "$LEAN_GPU_MARKER" ]] && dry "Would remove $LEAN_GPU_MARKER" || true
	else
		rm -f "$LEAN_GPU_MARKER"
	fi
	exit 0
fi

step "Enabling lean-GPU mode (UHD 600 & battery optimization)"
if omarchy_available; then
	if [[ "$dry_run" -eq 1 ]]; then
		dry "Would run: omarchy dock background none"
		dry "Would run: omarchy hyprland window transparency opaque"
		if [[ -f "$SCREENSAVER_OFF_FLAG" ]]; then
			dry "Visual screensaver is already off ($SCREENSAVER_OFF_FLAG present)"
		else
			dry "Would run: omarchy toggle screensaver (to disable visual screensaver)"
		fi
	else
		omarchy dock background none
		omarchy hyprland window transparency opaque
		if [[ ! -f "$SCREENSAVER_OFF_FLAG" ]]; then
			omarchy toggle screensaver
		else
			log "  ok: visual screensaver already disabled"
		fi
		log "  applied: dock background=none, window transparency=opaque, screensaver=off"
	fi
else
	log "  skip: omarchy CLI not found"
fi

if [[ "$no_animations" -eq 1 ]]; then
	step "Disabling Hyprland window animations (--no-animations)"
	if ! omarchy_available; then
		log "  skip: omarchy CLI not found"
	elif [[ "$dry_run" -eq 1 ]]; then
		dry "Would run: omarchy toggle animations off"
	else
		omarchy toggle animations off
		log "  applied: animations off"
	fi
fi

if [[ "$no_fcitx5" -eq 1 ]]; then
	step "Masking $FCITX5_UNIT (--no-fcitx5: ~92 MB RAM saved on English-only laptops)"
	if is_fcitx5_masked; then
		log "  ok: $FCITX5_UNIT is already masked"
	elif [[ "$dry_run" -eq 1 ]]; then
		dry "Would run: systemctl --user mask --now $FCITX5_UNIT"
	elif command -v systemctl >/dev/null 2>&1; then
		systemctl --user mask --now "$FCITX5_UNIT"
		log "  applied: masked and stopped $FCITX5_UNIT (Xwayland stays dormant until an X11 app runs)"
	else
		log "  skip: systemctl not found"
	fi
fi

if [[ "$dry_run" -eq 0 ]]; then
	mkdir -p "$SURFACE_STATE_DIR"
	touch "$LEAN_GPU_MARKER"
fi
