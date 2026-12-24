#!/bin/bash
# User-space Omarchy 4.6.2 desktop ergonomics & battery setup for the
# Microsoft Surface Laptop SE (11.6" 1366x768, Intel UHD 600, 8 GB RAM).
#
# Preserves Omarchy's visual flair (glassy dock, terminal transparency,
# screensaver) by default. Pass --lean-gpu to trade those off for extra
# UHD 600 headroom and ~0.4-1.0 W battery savings.
#
# Usage: bash scripts/setup-user.sh [--dry-run] [--rollback] [--lean-gpu] [--hotkeys-only] [-h|--help]
#
# Must be run as the normal desktop user (NOT root / sudo).

set -euo pipefail

SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
DESKTOP_DIR="$REPO_DIR/desktop"

MARKER_START="-- >>> surface-laptop-se"
MARKER_END="-- <<< surface-laptop-se"

HYPR_DIR="$HOME/.config/hypr"
LOOKNFEEL_FILE="$HYPR_DIR/looknfeel.lua"
INPUT_FILE="$HYPR_DIR/input.lua"
BINDINGS_FILE="$HYPR_DIR/bindings.lua"
FOOT_FILE="$HOME/.config/foot/foot.ini"
UWSM_ENV_DIR="$HOME/.config/uwsm/env.d"
VAAPI_ENV_FILE="$UWSM_ENV_DIR/20-surface-vaapi"

BATTERY_CONF_SRC="$DESKTOP_DIR/surface-se-battery-suspend.conf"
BATTERY_CONF_DST="$HYPR_DIR/surface-se-battery-suspend.conf"
BATTERY_SVC_NAME="surface-se-battery-suspend.service"
BATTERY_SVC_SRC="$DESKTOP_DIR/$BATTERY_SVC_NAME"
BATTERY_SVC_DIR="$HOME/.config/systemd/user"
BATTERY_SVC_DST="$BATTERY_SVC_DIR/$BATTERY_SVC_NAME"

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/surface-laptop-se"
LEAN_GPU_MARKER="$STATE_DIR/lean-gpu-applied"
LEAN_GPU_SCRIPT="$REPO_DIR/lean-gpu.sh"

dry_run=0
rollback=0
lean_gpu=0
hotkeys_only=0

usage() {
	cat <<'EOF'
Usage: scripts/setup-user.sh [OPTIONS]

User-space Omarchy 4.6.2 ergonomics & battery setup for Surface Laptop SE.
Must be run as your normal user (never with sudo).

Options:
  --dry-run       Show planned actions without modifying any files or services
  --rollback      Revert changes made by this script
  --lean-gpu      Opt-in UHD 600 / battery mode: disable dock blur, make
                  windows opaque, and disable the visual screensaver
  --hotkeys-only  Only configure ~/.config/hypr/bindings.lua (Search key +
                  Secure Boot volume/brightness fallback chords)
  -h, --help      Show this help message
EOF
}

for arg in "$@"; do
	case "$arg" in
	--dry-run) dry_run=1 ;;
	--rollback) rollback=1 ;;
	--lean-gpu) lean_gpu=1 ;;
	--hotkeys-only) hotkeys_only=1 ;;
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
	echo "Refusing to run as root (EUID=0). Run scripts/setup-user.sh as your normal desktop user." >&2
	exit 1
fi

log() { printf '%s\n' "$*"; }
step() { printf '\n==> %s\n' "$*"; }
dry() { printf '[dry-run] %s\n' "$*"; }

# True when kernel integrity lockdown is active (Secure Boot blocks DKMS).
# Non-root users cannot always read /sys/kernel/security/lockdown, so fall back
# to checking /proc/cmdline (where Omarchy sets lockdown=integrity).
lockdown_integrity_active() {
	if [[ -r /sys/kernel/security/lockdown ]]; then
		grep -qE '\[(integrity|confidentiality)\]' /sys/kernel/security/lockdown
		return $?
	fi
	[[ -r /proc/cmdline ]] && grep -qE '(^|[[:space:]])lockdown=(integrity|confidentiality)([[:space:]]|$)' /proc/cmdline
}

hyprland_active() {
	command -v hyprctl >/dev/null 2>&1 && hyprctl monitors >/dev/null 2>&1
}

omarchy_available() {
	command -v omarchy >/dev/null 2>&1
}

backup_file() {
	local file=$1
	local backup="${file}.bak.$(date +%s)"
	if [[ -e "$backup" ]]; then
		backup="${backup}.$$"
	fi
	cp -- "$file" "$backup"
	log "  backup: $backup"
}

# Print the existing marker block (inclusive) from $1 if present.
extract_marker_block() {
	local file=$1
	awk -v s="$MARKER_START" -v e="$MARKER_END" '
		$0 == s { in_block = 1 }
		in_block { print }
		$0 == e { in_block = 0 }
	' "$file"
}

# Remove the marker block (and one preceding blank line, if any) from $1.
remove_marker_block_to_stdout() {
	local file=$1
	awk -v s="$MARKER_START" -v e="$MARKER_END" '
		$0 == s {
			if (have_prev && prev != "") print prev
			have_prev = 0
			in_block = 1
			next
		}
		in_block {
			if ($0 == e) in_block = 0
			next
		}
		{
			if (have_prev) print prev
			prev = $0
			have_prev = 1
		}
		END {
			if (have_prev) print prev
		}
	' "$file"
}

# Apply a marker-guarded Lua block to $1.
# Args: file, description, block_body, existing_unmarked_regex (optional)
apply_lua_block() {
	local file=$1
	local desc=$2
	local body=$3
	local existing_regex=${4:-}

	local full_block
	full_block=$(printf '%s\n%s\n%s' "$MARKER_START" "$body" "$MARKER_END")

	if [[ ! -f "$file" ]]; then
		if [[ "$dry_run" -eq 1 ]]; then
			dry "Would skip $file (not found)"
		else
			log "  skip: $file not found"
		fi
		return 0
	fi

	if grep -Fxq -e "$MARKER_START" "$file"; then
		local current_block
		current_block=$(extract_marker_block "$file")
		if [[ "$current_block" == "$full_block" ]]; then
			log "  ok: $desc already configured in $file"
			return 0
		fi
		if [[ "$dry_run" -eq 1 ]]; then
			dry "Would update managed block in $file ($desc)"
			return 0
		fi
		backup_file "$file"
		local tmp
		tmp=$(mktemp)
		remove_marker_block_to_stdout "$file" >"$tmp"
		printf '\n%s\n' "$full_block" >>"$tmp"
		mv "$tmp" "$file"
		log "  updated: $desc in $file"
		return 0
	fi

	# Avoid duplicating equivalent uncommented user config already present.
	if [[ -n "$existing_regex" ]] && grep -qE "$existing_regex" "$file"; then
		log "  ok: $desc already present in $file (existing user config kept)"
		return 0
	fi

	if [[ "$dry_run" -eq 1 ]]; then
		dry "Would back up $file and append managed block ($desc)"
		return 0
	fi

	backup_file "$file"
	printf '\n%s\n' "$full_block" >>"$file"
	log "  applied: $desc in $file"
}

rollback_lua_block() {
	local file=$1
	local desc=$2

	if [[ ! -f "$file" ]]; then
		return 0
	fi
	if ! grep -Fxq -e "$MARKER_START" "$file"; then
		log "  skip: no managed surface-laptop-se block in $file ($desc)"
		return 0
	fi
	if [[ "$dry_run" -eq 1 ]]; then
		dry "Would back up $file and remove managed block ($desc)"
		return 0
	fi
	backup_file "$file"
	local tmp
	tmp=$(mktemp)
	remove_marker_block_to_stdout "$file" >"$tmp"
	mv "$tmp" "$file"
	log "  reverted: removed managed block ($desc) from $file"
}

# --- Individual actions ---

apply_monitor_scaling() {
	step "Display scaling (fix GDK_SCALE=2 -> 1 on eDP-1)"
	if ! omarchy_available; then
		log "  skip: omarchy CLI not found"
		return 0
	fi
	if [[ "$dry_run" -eq 1 ]]; then
		dry "Would run: omarchy hyprland monitor scaling --monitor eDP-1 1"
		return 0
	fi
	if ! hyprland_active; then
		log "  skip: Hyprland IPC not active (run inside a Hyprland session: omarchy hyprland monitor scaling --monitor eDP-1 1)"
		return 0
	fi
	omarchy hyprland monitor scaling --monitor eDP-1 1
	log "  applied: eDP-1 scale=1 persisted (GDK_SCALE=1)"
}

apply_clock_format() {
	step "Bar clock format (compact 12-hour weekday for 1366px width)"
	if ! omarchy_available; then
		log "  skip: omarchy CLI not found"
		return 0
	fi
	if [[ "$dry_run" -eq 1 ]]; then
		dry 'Would run: omarchy bar set omarchy.clock format "ddd h:mm AP"'
		return 0
	fi
	omarchy bar set omarchy.clock format "ddd h:mm AP"
	log '  applied: omarchy.clock format = "ddd h:mm AP"'
}

rollback_clock_format() {
	step "Bar clock format (restore stock weekday format)"
	if ! omarchy_available; then
		log "  skip: omarchy CLI not found"
		return 0
	fi
	if [[ "$dry_run" -eq 1 ]]; then
		dry 'Would run: omarchy bar set omarchy.clock format "dddd HH:mm"'
		return 0
	fi
	omarchy bar set omarchy.clock format "dddd HH:mm"
	log '  reverted: omarchy.clock format = "dddd HH:mm"'
}

is_prewarm_masked() {
	local link="$HOME/.config/systemd/user/omarchy-browser-prewarm.service"
	if [[ -L "$link" ]] && [[ "$(readlink -f "$link" 2>/dev/null || true)" == "/dev/null" ]]; then
		return 0
	fi
	local state
	state=$(systemctl --user is-enabled omarchy-browser-prewarm.service 2>/dev/null || true)
	[[ "$state" == "masked" ]]
}

chrome_windows_open() {
	if ! hyprland_active || ! command -v jq >/dev/null 2>&1; then
		# Unknown state: err on the side of not killing tabs.
		return 0
	fi
	local count
	count=$(hyprctl clients -j 2>/dev/null | jq '[.[] | select(.class | test("^(google-)?[cC]hrom(e|ium)$"))] | length' 2>/dev/null || echo 1)
	[[ "$count" -gt 0 ]]
}

apply_mask_browser_prewarm() {
	step "Browser prewarm (reclaim ~1.3 GB idle RAM on 8 GB)"
	if is_prewarm_masked; then
		log "  ok: omarchy-browser-prewarm.service is already masked"
		return 0
	fi
	if [[ "$dry_run" -eq 1 ]]; then
		if hyprland_active && ! chrome_windows_open; then
			dry "Would run: systemctl --user mask --now omarchy-browser-prewarm.service (0 Chrome windows open)"
		else
			dry "Would run: systemctl --user mask omarchy-browser-prewarm.service (preserving any open Chrome windows)"
		fi
		return 0
	fi
	if ! command -v systemctl >/dev/null 2>&1; then
		log "  skip: systemctl not found"
		return 0
	fi
	if hyprland_active && ! chrome_windows_open; then
		systemctl --user mask --now omarchy-browser-prewarm.service
		log "  applied: masked and stopped omarchy-browser-prewarm.service"
	else
		systemctl --user mask omarchy-browser-prewarm.service
		log "  applied: masked omarchy-browser-prewarm.service (left running so open Chrome tabs are untouched; takes effect on next login)"
	fi
}

rollback_mask_browser_prewarm() {
	step "Browser prewarm (unmask omarchy-browser-prewarm.service)"
	if ! is_prewarm_masked; then
		log "  ok: omarchy-browser-prewarm.service is not masked"
		return 0
	fi
	if [[ "$dry_run" -eq 1 ]]; then
		dry "Would run: systemctl --user unmask omarchy-browser-prewarm.service"
		return 0
	fi
	systemctl --user unmask omarchy-browser-prewarm.service
	log "  reverted: unmasked omarchy-browser-prewarm.service"
}

apply_looknfeel() {
	step "Hyprland looknfeel.lua (compact 11.6\" gaps/border + workspace slide animation)"
	local parts=()
	local has_external_gaps=0
	local has_external_ws_anim=0

	if [[ -f "$LOOKNFEEL_FILE" ]]; then
		local outside
		outside=$(remove_marker_block_to_stdout "$LOOKNFEEL_FILE" | sed 's/--.*//')
		if grep -qE 'gaps_in[[:space:]]*=[[:space:]]*3([[:space:],}]|$)' <<<"$outside"; then
			has_external_gaps=1
		fi
		if grep -qE 'leaf[[:space:]]*=[[:space:]]*"workspaces"' <<<"$outside"; then
			has_external_ws_anim=1
		fi
	fi

	if [[ "$has_external_gaps" -eq 0 ]]; then
		parts+=("$(cat <<'EOF'
hl.config({
  general = {
    gaps_in = 3,
    gaps_out = 4,
    border_size = 1,
  },
})
EOF
)")
	fi
	if [[ "$has_external_ws_anim" -eq 0 ]]; then
		parts+=('hl.animation({ leaf = "workspaces", enabled = true, speed = 3, bezier = "easeOutQuint", style = "slide" })')
	fi

	if [[ "${#parts[@]}" -eq 0 ]]; then
		log "  ok: gaps/border and workspace slide animation already configured in $LOOKNFEEL_FILE"
		return 0
	fi

	local body
	body=$(printf '%s\n' "${parts[@]}")
	apply_lua_block "$LOOKNFEEL_FILE" "gaps_in=3, gaps_out=4, border_size=1 + workspace slide animation" "$body"
}

apply_input() {
	step "Hyprland input.lua (touchpad natural scrolling + 1:1 3-finger workspace swipe)"
	local parts=()
	local has_external_natural=0
	local has_external_swipe=0

	if [[ -f "$INPUT_FILE" ]]; then
		local outside
		outside=$(remove_marker_block_to_stdout "$INPUT_FILE" | sed 's/--.*//')
		if grep -qE 'natural_scroll[[:space:]]*=[[:space:]]*true([[:space:],}]|$)' <<<"$outside"; then
			has_external_natural=1
		fi
		if grep -qE 'hl\.gesture\([^)]*fingers[[:space:]]*=[[:space:]]*3[^)]*direction[[:space:]]*=[[:space:]]*"(horizontal|left|right)"' <<<"$outside"; then
			has_external_swipe=1
		fi
	fi

	if [[ "$has_external_natural" -eq 0 && "$has_external_swipe" -eq 0 ]]; then
		parts+=("$(cat <<'EOF'
hl.config({
  input = { touchpad = { natural_scroll = true } },
  gestures = {
    workspace_swipe_invert = true,
    workspace_swipe_distance = 240,
    workspace_swipe_cancel_ratio = 0.5,
    workspace_swipe_create_new = true,
    workspace_swipe_use_r = true,
  },
})
hl.gesture({ fingers = 3, direction = "left", action = "unset" })
hl.gesture({ fingers = 3, direction = "right", action = "unset" })
hl.gesture({ fingers = 3, direction = "horizontal", action = "workspace" })
EOF
)")
	elif [[ "$has_external_natural" -eq 0 ]]; then
		parts+=('hl.config({ input = { touchpad = { natural_scroll = true } } })')
	elif [[ "$has_external_swipe" -eq 0 ]]; then
		parts+=("$(cat <<'EOF'
hl.config({
  gestures = {
    workspace_swipe_invert = true,
    workspace_swipe_distance = 240,
    workspace_swipe_cancel_ratio = 0.5,
    workspace_swipe_create_new = true,
    workspace_swipe_use_r = true,
  },
})
hl.gesture({ fingers = 3, direction = "left", action = "unset" })
hl.gesture({ fingers = 3, direction = "right", action = "unset" })
hl.gesture({ fingers = 3, direction = "horizontal", action = "workspace" })
EOF
)")
	fi

	if [[ "${#parts[@]}" -eq 0 ]]; then
		log "  ok: touchpad natural_scroll and 3-finger workspace swipe already configured in $INPUT_FILE"
		return 0
	fi

	local body
	body=$(printf '%s\n' "${parts[@]}")
	apply_lua_block "$INPUT_FILE" "touchpad natural_scroll + 1:1 macOS-style 3-finger workspace swipe" "$body"
}

apply_bindings() {
	step "Hyprland bindings.lua (Search key + Secure Boot fallback chords)"
	local lines=()
	local desc="XF86Search -> Omarchy Apps"

	# Only include XF86Search if not already bound outside our managed block.
	local has_external_search=0
	if [[ -f "$BINDINGS_FILE" ]] && ! grep -Fxq -e "$MARKER_START" "$BINDINGS_FILE"; then
		if grep -qE '^[[:space:]]*o\.(re)?bind\([[:space:]]*"XF86Search"' "$BINDINGS_FILE"; then
			has_external_search=1
		fi
	fi

	if [[ "$has_external_search" -eq 0 ]]; then
		lines+=('o.bind("XF86Search", "Apps", { ipc = "omarchy.dock.apps" })')
	fi

	if lockdown_integrity_active; then
		desc="$desc + Secure Boot volume/brightness fallbacks (SUPER+F2/F3/F5/F6)"
		lines+=(
			'-- Secure Boot lockdown blocks the MSHW0040 DKMS driver; fallback OSD chords:'
			'o.bind("SUPER + F2", "Volume down", { audio = "lower" }, { locked = true, repeating = true })'
			'o.bind("SUPER + F3", "Volume up", { audio = "raise" }, { locked = true, repeating = true })'
			'o.bind("SUPER + F5", "Brightness down", { brightness = "lower" }, { locked = true, repeating = true })'
			'o.bind("SUPER + F6", "Brightness up", { brightness = "raise" }, { locked = true, repeating = true })'
		)
	fi

	if [[ "${#lines[@]}" -eq 0 ]]; then
		log "  ok: XF86Search already bound in $BINDINGS_FILE and Secure Boot lockdown is off"
		return 0
	fi

	local body
	body=$(printf '%s\n' "${lines[@]}")
	apply_lua_block "$BINDINGS_FILE" "$desc" "$body"
}

apply_foot_padding() {
	step "Terminal padding (~/.config/foot/foot.ini: pad=14x14 -> pad=6x6)"
	if [[ ! -f "$FOOT_FILE" ]]; then
		log "  skip: $FOOT_FILE not found"
		return 0
	fi
	if grep -qE '^[[:space:]]*pad=6x6([[:space:]]|$)' "$FOOT_FILE"; then
		log "  ok: pad=6x6 already configured in $FOOT_FILE"
		return 0
	fi
	if ! grep -qE '^[[:space:]]*pad=14x14([[:space:]]|$)' "$FOOT_FILE"; then
		log "  skip: custom pad= setting in $FOOT_FILE left untouched"
		return 0
	fi
	if [[ "$dry_run" -eq 1 ]]; then
		dry "Would back up $FOOT_FILE and change pad=14x14 -> pad=6x6"
		return 0
	fi
	backup_file "$FOOT_FILE"
	sed -i -E 's/^([[:space:]]*)pad=14x14([[:space:]]*)$/\1pad=6x6\2/' "$FOOT_FILE"
	log "  applied: pad=6x6 in $FOOT_FILE (takes effect in new foot windows)"
}

rollback_foot_padding() {
	step "Terminal padding (~/.config/foot/foot.ini: restore pad=14x14)"
	if [[ ! -f "$FOOT_FILE" ]]; then
		return 0
	fi
	if ! grep -qE '^[[:space:]]*pad=6x6([[:space:]]|$)' "$FOOT_FILE"; then
		log "  ok: pad=6x6 not set in $FOOT_FILE"
		return 0
	fi
	if [[ "$dry_run" -eq 1 ]]; then
		dry "Would back up $FOOT_FILE and restore pad=6x6 -> pad=14x14"
		return 0
	fi
	backup_file "$FOOT_FILE"
	sed -i -E 's/^([[:space:]]*)pad=6x6([[:space:]]*)$/\1pad=14x14\2/' "$FOOT_FILE"
	log "  reverted: pad=14x14 in $FOOT_FILE"
}

apply_vaapi_env() {
	step "UWSM desktop VA-API driver (~/.config/uwsm/env.d/20-surface-vaapi)"
	local content
	content=$(cat <<'EOF'
# Ensure VA-API uses Intel's modern iHD driver (intel-media-driver) on UHD 600.
# Move or remove this file from ~/.config/uwsm/env.d/ to undo (takes effect at next login).
export LIBVA_DRIVER_NAME=iHD
EOF
)
	if [[ -f "$VAAPI_ENV_FILE" ]] && [[ "$(cat "$VAAPI_ENV_FILE")" == "$content" ]]; then
		log "  ok: $VAAPI_ENV_FILE already up to date"
		return 0
	fi
	if [[ "$dry_run" -eq 1 ]]; then
		dry "Would write $VAAPI_ENV_FILE (export LIBVA_DRIVER_NAME=iHD) and check with bash -n / sh -n"
		return 0
	fi
	mkdir -p "$UWSM_ENV_DIR"
	if [[ -f "$VAAPI_ENV_FILE" ]]; then
		backup_file "$VAAPI_ENV_FILE"
	fi
	printf '%s\n' "$content" >"$VAAPI_ENV_FILE"
	bash -n "$VAAPI_ENV_FILE"
	sh -n "$VAAPI_ENV_FILE"
	log "  applied: $VAAPI_ENV_FILE (takes effect at next login)"
}

rollback_vaapi_env() {
	step "UWSM desktop VA-API driver (remove 20-surface-vaapi)"
	if [[ ! -f "$VAAPI_ENV_FILE" ]]; then
		log "  ok: $VAAPI_ENV_FILE already absent"
		return 0
	fi
	if [[ "$dry_run" -eq 1 ]]; then
		dry "Would remove $VAAPI_ENV_FILE"
		return 0
	fi
	rm -f "$VAAPI_ENV_FILE"
	log "  reverted: removed $VAAPI_ENV_FILE"
}

apply_battery_auto_suspend() {
	step "Battery-only 20-min idle auto-suspend ($BATTERY_SVC_NAME)"
	if [[ ! -f "$BATTERY_CONF_SRC" || ! -f "$BATTERY_SVC_SRC" ]]; then
		log "  error: missing templates in $DESKTOP_DIR" >&2
		return 1
	fi
	if [[ "$dry_run" -eq 1 ]]; then
		dry "Would install $BATTERY_CONF_DST and $BATTERY_SVC_DST"
		dry "Would run: systemctl --user daemon-reload && systemctl --user enable --now $BATTERY_SVC_NAME (if hypridle installed)"
		return 0
	fi
	mkdir -p "$HYPR_DIR" "$BATTERY_SVC_DIR"
	if [[ -f "$BATTERY_CONF_DST" ]] && ! cmp -s "$BATTERY_CONF_SRC" "$BATTERY_CONF_DST"; then
		backup_file "$BATTERY_CONF_DST"
	fi
	cp "$BATTERY_CONF_SRC" "$BATTERY_CONF_DST"
	cp "$BATTERY_SVC_SRC" "$BATTERY_SVC_DST"

	if command -v systemctl >/dev/null 2>&1; then
		systemctl --user daemon-reload
		if [[ -x /usr/bin/hypridle ]]; then
			systemctl --user enable --now "$BATTERY_SVC_NAME"
			log "  applied: enabled and started $BATTERY_SVC_NAME (20 min battery-only idle suspend)"
		else
			systemctl --user enable "$BATTERY_SVC_NAME"
			log "  applied: installed & enabled $BATTERY_SVC_NAME (will start once hypridle is installed via setup-system.sh or 'omarchy pkg add hypridle')"
		fi
	else
		log "  applied: wrote $BATTERY_CONF_DST and $BATTERY_SVC_DST (systemctl unavailable)"
	fi
}

rollback_battery_auto_suspend() {
	step "Battery-only idle auto-suspend (disable & remove $BATTERY_SVC_NAME)"
	if [[ ! -f "$BATTERY_CONF_DST" && ! -f "$BATTERY_SVC_DST" ]]; then
		log "  ok: battery auto-suspend service/config already absent"
		return 0
	fi
	if [[ "$dry_run" -eq 1 ]]; then
		dry "Would disable/stop $BATTERY_SVC_NAME and remove $BATTERY_SVC_DST + $BATTERY_CONF_DST"
		return 0
	fi
	if command -v systemctl >/dev/null 2>&1; then
		systemctl --user disable --now "$BATTERY_SVC_NAME" 2>/dev/null || true
	fi
	rm -f "$BATTERY_SVC_DST" "$BATTERY_CONF_DST"
	if command -v systemctl >/dev/null 2>&1; then
		systemctl --user daemon-reload 2>/dev/null || true
	fi
	log "  reverted: removed $BATTERY_SVC_NAME and $BATTERY_CONF_DST"
}

apply_lean_gpu() {
	if [[ ! -f "$LEAN_GPU_SCRIPT" ]]; then
		log "  error: $LEAN_GPU_SCRIPT not found" >&2
		return 1
	fi
	local args=()
	[[ "$dry_run" -eq 1 ]] && args+=(--dry-run)
	bash "$LEAN_GPU_SCRIPT" "${args[@]}"
}

rollback_lean_gpu() {
	if [[ "$lean_gpu" -eq 0 && ! -f "$LEAN_GPU_MARKER" ]]; then
		return 0
	fi
	if [[ ! -f "$LEAN_GPU_SCRIPT" ]]; then
		log "  error: $LEAN_GPU_SCRIPT not found" >&2
		return 1
	fi
	local args=(--rollback)
	[[ "$dry_run" -eq 1 ]] && args+=(--dry-run)
	bash "$LEAN_GPU_SCRIPT" "${args[@]}"
}

validate_live() {
	step "Validation"
	if [[ "$dry_run" -eq 1 ]]; then
		dry "Would syntax-check modified Lua configs (luac -p) and 20-surface-vaapi (bash -n)"
		dry "Would run: hyprctl reload && hyprctl configerrors"
		return 0
	fi

	if command -v luac >/dev/null 2>&1; then
		local f
		for f in "$LOOKNFEEL_FILE" "$INPUT_FILE" "$BINDINGS_FILE"; do
			if [[ -f "$f" ]]; then
				luac -p "$f"
			fi
		done
		log "  ok: Lua syntax valid (luac -p)"
	fi

	if [[ -f "$VAAPI_ENV_FILE" ]]; then
		bash -n "$VAAPI_ENV_FILE"
		sh -n "$VAAPI_ENV_FILE"
		log "  ok: $VAAPI_ENV_FILE syntax valid (bash -n / sh -n)"
	fi

	if hyprland_active; then
		hyprctl reload >/dev/null
		local errs
		errs=$(hyprctl configerrors 2>&1 || true)
		if [[ -n "$errs" ]]; then
			log "  ERROR: hyprctl configerrors reported:"
			log "$errs"
			return 1
		fi
		log "  ok: hyprctl reload && hyprctl configerrors clean (0 errors)"
	else
		log "  note: Hyprland not running in this session; run 'hyprctl reload && hyprctl configerrors' once logged in"
	fi

	log "  next check: run 'omarchy rollcall' to confirm 10/10 hardware health"
}

# --- Main flow ---

if [[ "$rollback" -eq 1 ]]; then
	if [[ "$hotkeys_only" -eq 1 ]]; then
		step "Rolling back Surface Laptop SE hotkeys (user-space)"
		rollback_lua_block "$BINDINGS_FILE" "XF86Search + fallback bindings"
		validate_live
		exit 0
	fi

	step "Rolling back Surface Laptop SE desktop setup (user-space)"
	rollback_lua_block "$LOOKNFEEL_FILE" "gaps/border + workspace slide animation"
	rollback_lua_block "$INPUT_FILE" "touchpad natural_scroll + 3-finger workspace swipe"
	rollback_lua_block "$BINDINGS_FILE" "XF86Search + fallback bindings"
	rollback_foot_padding
	rollback_vaapi_env
	rollback_battery_auto_suspend
	rollback_mask_browser_prewarm
	rollback_clock_format
	rollback_lean_gpu
	validate_live
	exit 0
fi

if [[ "$hotkeys_only" -eq 1 ]]; then
	apply_bindings
	validate_live
	exit 0
fi

apply_monitor_scaling
apply_clock_format
apply_mask_browser_prewarm
apply_looknfeel
apply_input
apply_bindings
apply_foot_padding
apply_vaapi_env
apply_battery_auto_suspend
if [[ "$lean_gpu" -eq 1 ]]; then
	apply_lean_gpu
fi
validate_live
