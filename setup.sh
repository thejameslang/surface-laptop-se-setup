#!/bin/bash
# One-step Linux setup for the Microsoft Surface Laptop SE:
#
#   1. Thermal fix: turns Intel turbo boost off now and at every boot, so the
#      fanless laptop stops overheating.
#   2. Hotkeys: installs the DKMS driver that makes the volume, brightness and
#      power keys work.
#
# Usage: sudo bash setup.sh [--thermal-only | --hotkeys-only] [--force]
#
# For Debian-based distros (Linux Mint, Ubuntu, Pop!_OS, Debian, LMDE). Safe to
# run again: it replaces its own settings instead of adding to them. The two
# steps are independent, so if one fails the other is still applied, and the
# summary at the end says which is which.

HERE="$(dirname "$(readlink -f "$0")")"
KERNEL=$(uname -r)
NO_TURBO=/sys/devices/system/cpu/intel_pstate/no_turbo
SYSFS_CONF=/etc/sysfs.conf
SYSFS_LINE="devices/system/cpu/intel_pstate/no_turbo = 1"
MODULE=surface_laptop_se_buttons

do_thermal=1
do_hotkeys=1
force=0
for arg in "$@"; do
	case "$arg" in
	--thermal-only) do_hotkeys=0 ;;
	--hotkeys-only) do_thermal=0 ;;
	--force) force=1 ;;
	-h | --help)
		sed -n '2,14s/^# \{0,1\}//p' "$0"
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
command -v apt-get >/dev/null || {
	echo "This script needs apt (Mint, Ubuntu, Pop!_OS, Debian, LMDE)."
	exit 1
}
product=$(cat /sys/class/dmi/id/product_name 2>/dev/null)
if [ "$product" != "Surface Laptop SE" ] && [ "$force" = 0 ]; then
	echo "This doesn't look like a Surface Laptop SE (the firmware says: ${product:-unknown})."
	echo "Nothing was changed. To run it anyway: sudo bash $0 --force"
	exit 1
fi

step() { echo; echo "==> $*"; }

# The headers packages for the kernel in use. Ubuntu and Mint can run either
# the plain or the HWE kernel, and the headers metapackage has to match the
# image metapackage (linux-image-generic-hwe-24.04 needs
# linux-headers-generic-hwe-24.04). The metapackage follows kernel updates, so
# DKMS can rebuild the driver for each new kernel. It only pulls in headers for
# the newest kernel, so the running kernel's own headers are added too.
headers_packages() {
	local pkg meta=
	# shellcheck disable=SC2016  # ${...} is dpkg-query's format, not ours
	pkg=$(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 'linux-image-generic-hwe-*' 2>/dev/null |
		awk '$1 == "ii" { print $2; exit }')
	if [ -n "$pkg" ]; then
		meta="linux-headers-${pkg#linux-image-}"
	elif dpkg-query -W -f='${db:Status-Abbrev}\n' linux-image-generic 2>/dev/null | grep -q '^ii'; then
		meta=linux-headers-generic
	elif dpkg-query -W -f='${db:Status-Abbrev}\n' linux-image-amd64 2>/dev/null | grep -q '^ii'; then
		meta=linux-headers-amd64
	fi
	# A custom kernel may have no headers package under this name.
	if apt-cache show "linux-headers-$KERNEL" >/dev/null 2>&1; then
		echo "linux-headers-$KERNEL"
	fi
	echo "$meta"
}

install_packages() {
	local packages=
	[ "$do_thermal" = 1 ] && packages="sysfsutils lm-sensors"
	if [ "$do_hotkeys" = 1 ]; then
		packages="$packages dkms $(headers_packages | tr '\n' ' ')"
	fi
	step "Installing packages:" $packages
	# A broken third-party repo shouldn't stop the setup, so only warn.
	apt-get update || echo "Warning: apt-get update reported errors. Carrying on."
	# shellcheck disable=SC2086  # the list is meant to be split into words
	apt-get install -y $packages
}

# Turbo boost off now, and at every boot through sysfsutils, which applies
# /etc/sysfs.conf during startup.
thermal_fix() {
	step "Thermal fix: turning turbo boost off"
	if [ ! -w "$NO_TURBO" ]; then
		echo "$NO_TURBO not found. intel_pstate isn't active, so turbo can't be turned off this way."
		return 1
	fi
	command -v systool >/dev/null || {
		echo "sysfsutils isn't installed, so the setting wouldn't survive a reboot."
		return 1
	}
	# Replace any existing no_turbo line with ours.
	if [ -f "$SYSFS_CONF" ]; then
		sed -i '/intel_pstate\/no_turbo/d' "$SYSFS_CONF" || return 1
	fi
	echo "$SYSFS_LINE" >> "$SYSFS_CONF" || return 1
	systemctl enable sysfsutils >/dev/null 2>&1 || true
	echo 1 > "$NO_TURBO" || return 1
	[ "$(cat "$NO_TURBO")" = 1 ] || { echo "Turbo is still on after writing to $NO_TURBO."; return 1; }
	echo "Turbo boost is off, and stays off after a reboot ($SYSFS_CONF)."
}

hotkeys_fix() {
	step "Hotkeys: installing the $MODULE driver with DKMS"
	bash "$HERE/hotkeys/install.sh"
}

thermal_result=skipped
hotkeys_result=skipped

if ! install_packages; then
	echo
	echo "Package installation failed. Fix the apt error above and run this again."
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
ok) echo "Thermal fix: done. Turbo boost is off (no_turbo = $(cat "$NO_TURBO"))." ;;
FAILED) echo "Thermal fix: FAILED. See the messages above." ;;
skipped) echo "Thermal fix: skipped." ;;
esac
case "$hotkeys_result" in
ok) echo "Hotkeys:     done. Volume, brightness and power keys work now." ;;
FAILED)
	if dkms status "$MODULE" 2>/dev/null | grep -q installed; then
		echo "Hotkeys:     the driver is installed but NOT LOADED yet. Follow the steps above"
		echo "             (with Secure Boot on: enrol the key, then reboot). You don't need to"
		echo "             run this again afterwards; the driver loads by itself at boot."
	else
		echo "Hotkeys:     FAILED. See the messages above."
	fi
	;;
skipped) echo "Hotkeys:     skipped." ;;
esac

if [ "$thermal_result" = FAILED ] || [ "$hotkeys_result" = FAILED ]; then
	exit 1
fi
