#!/bin/bash
# One-step setup for a Microsoft Surface Laptop SE on a fresh Omarchy install:
#
#   1. Thermal fix: tells thermald to start throttling at 75 C, so the fanless
#      laptop slows down under heavy load instead of having its firmware cut
#      the power.
#   2. Hotkeys: installs the DKMS driver that makes the volume, brightness and
#      power keys work, and binds the Search key to the app launcher.
#
# Usage: sudo bash setup.sh [--thermal-only | --hotkeys-only] [--force]
#
# For Omarchy (and other Arch-based systems with pacman). Safe to run again.
# The two steps are independent, so if one fails the other is still applied,
# and the summary at the end says which is which.

HERE="$(dirname "$(readlink -f "$0")")"
KERNEL=$(uname -r)
THERMAL_SRC="$HERE/thermal/thermal-conf.xml"
THERMAL_DST=/etc/thermald/thermal-conf.xml
MODULE=surface_laptop_se_buttons
SEARCH_BINDING='o.bind("XF86Search", "Apps", { ipc = "omarchy.dock.apps" })'

do_thermal=1
do_hotkeys=1
force=0
for arg in "$@"; do
	case "$arg" in
	--thermal-only) do_hotkeys=0 ;;
	--hotkeys-only) do_thermal=0 ;;
	--force) force=1 ;;
	-h | --help)
		sed -n '2,15s/^# \{0,1\}//p' "$0"
		exit 0
		;;
	*)
		echo "Unknown option: $arg (try --help)"
		exit 2
		;;
	esac
done
if [ "$do_thermal" = 0 ] && [ "$do_hotkeys" = 0 ]; then
	echo "--thermal-only and --hotkeys-only can't be used together. Leave both out to do both."
	exit 2
fi

# Check everything before changing anything.
[ "$(id -u)" -eq 0 ] || { echo "Please run with sudo: sudo bash $0"; exit 1; }
command -v pacman >/dev/null || {
	echo "This script needs pacman (Omarchy or another Arch-based system)."
	exit 1
}
product=$(cat /sys/class/dmi/id/product_name 2>/dev/null)
if [ "$product" != "Surface Laptop SE" ] && [ "$force" = 0 ]; then
	echo "This doesn't look like a Surface Laptop SE (the firmware says: ${product:-unknown})."
	echo "Nothing was changed. To run it anyway: sudo bash $0 --force"
	exit 1
fi

step() { echo; echo "==> $*"; }

# The headers package for the running kernel. Arch kernels name their package
# in a pkgbase file (linux-omarchy, linux, linux-lts, ...). A custom kernel may
# not have one.
headers_package() {
	local base=/usr/lib/modules/$KERNEL/pkgbase
	if [ -r "$base" ]; then
		echo "$(cat "$base")-headers"
	fi
}

install_packages() {
	local packages=()
	[ "$do_thermal" = 1 ] && packages+=(thermald lm_sensors)
	if [ "$do_hotkeys" = 1 ]; then
		packages+=(dkms)
		# shellcheck disable=SC2207  # one package name, or nothing
		packages+=($(headers_package))
	fi
	step "Installing packages: ${packages[*]}"
	pacman -S --needed --noconfirm "${packages[@]}"
}

# thermald runs on Omarchy already, but this laptop's firmware gives it no trip
# points, so it only acts near 105 C. The firmware cuts the power at about
# 86-88 C. The config sets thermald's own limit at 75 C.
thermal_fix() {
	step "Thermal fix: setting a 75 C limit in thermald"
	command -v thermald >/dev/null || {
		echo "thermald isn't installed."
		return 1
	}
	if [ -f "$THERMAL_DST" ] && ! cmp -s "$THERMAL_SRC" "$THERMAL_DST"; then
		local backup
		backup="$THERMAL_DST.bak.$(date +%s)"
		cp "$THERMAL_DST" "$backup" || return 1
		echo "Kept your existing config as $backup."
	fi
	install -D -m 644 "$THERMAL_SRC" "$THERMAL_DST" || return 1
	systemctl enable thermald >/dev/null 2>&1 || true
	systemctl restart thermald || return 1
	sleep 2
	systemctl is-active --quiet thermald || {
		echo "thermald didn't stay running. Check: journalctl -u thermald -b"
		return 1
	}
	echo "thermald is running with the 75 C limit ($THERMAL_DST)."
}

# The user who ran sudo (or pkexec), whose Hyprland config gets the binding.
invoking_user() {
	if [ -n "$SUDO_USER" ] && [ "$SUDO_USER" != root ]; then
		echo "$SUDO_USER"
	elif [ -n "$PKEXEC_UID" ] && [ "$PKEXEC_UID" != 0 ]; then
		id -un "$PKEXEC_UID"
	fi
}

# The Search key already reaches Hyprland as XF86Search, but Omarchy binds
# nothing to it. Hyprland reloads its config when the file is saved. $1 is the
# user's bindings.lua.
bind_search_key() {
	local file=$1 user
	if [ ! -f "$file" ]; then
		echo "No $file, so the Search key was left unbound."
		return 0
	fi
	if grep -q 'XF86Search' "$file"; then
		echo "The Search key is already bound in $file."
		return 0
	fi
	user=$(stat -c %U "$file")
	# Written as the file's owner, so root never owns anything in their home.
	printf '\n-- Surface Laptop SE Search key opens the app launcher.\n%s\n' "$SEARCH_BINDING" |
		runuser -u "$user" -- tee -a "$file" >/dev/null || return 1
	echo "Bound the Search key to the app launcher in $file."
}

hotkeys_fix() {
	step "Hotkeys: installing the $MODULE driver with DKMS"
	bash "$HERE/hotkeys/install.sh" || return 1
	local user home
	user=$(invoking_user)
	if [ -z "$user" ]; then
		echo "Couldn't tell which user ran this, so the Search key was left unbound."
		return 0
	fi
	home=$(getent passwd "$user" | cut -d: -f6)
	bind_search_key "$home/.config/hypr/bindings.lua" ||
		echo "Warning: couldn't bind the Search key. The other keys still work."
}

thermal_result=skipped
hotkeys_result=skipped

if ! install_packages; then
	echo
	echo "Package installation failed. If pacman couldn't download a package, run"
	echo "'omarchy update', reboot, and run this again."
	echo "Trying the steps anyway, in case what they need is already installed."
fi
if [ "$do_thermal" = 1 ]; then
	if thermal_fix; then thermal_result=ok; else thermal_result=FAILED; fi
fi
if [ "$do_hotkeys" = 1 ]; then
	if hotkeys_fix; then hotkeys_result=ok; else hotkeys_result=FAILED; fi
fi

step "Summary"
case "$thermal_result" in
ok) echo "Thermal fix: done. thermald throttles the laptop at 75 C." ;;
FAILED) echo "Thermal fix: FAILED. See the messages above." ;;
skipped) echo "Thermal fix: skipped." ;;
esac
case "$hotkeys_result" in
ok) echo "Hotkeys:     done. Volume, brightness, power and Search keys work now." ;;
FAILED)
	if dkms status "$MODULE" 2>/dev/null | grep -q installed; then
		echo "Hotkeys:     the driver is installed but NOT LOADED yet. Follow the steps above."
	else
		echo "Hotkeys:     FAILED. See the messages above."
	fi
	;;
skipped) echo "Hotkeys:     skipped." ;;
esac

if [ "$thermal_result" = FAILED ] || [ "$hotkeys_result" = FAILED ]; then
	exit 1
fi
