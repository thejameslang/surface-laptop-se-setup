#!/bin/bash
# Install, upgrade, or uninstall the Surface Laptop SE EC hotkey DKMS driver
# (surface_laptop_se_buttons) on Omarchy / Arch Linux.
#
# Usage:
#   sudo bash hotkeys/install.sh [--dry-run] [--uninstall] [-h|--help]
#
# Exit codes:
#   0  Installed (or uninstalled, or dry-run succeeded)
#   1  Error
#   2  Skipped cleanly because Secure Boot kernel lockdown is active
#      (linux-omarchy rejects locally built DKMS modules under lockdown=integrity)
set -euo pipefail

N=surface_laptop_se_buttons
SRC="$(dirname "$(readlink -f "$0")")/dkms"
V=$(sed -n 's/^PACKAGE_VERSION="\(.*\)"/\1/p' "$SRC/dkms.conf")
KERNEL=$(uname -r)
MODLOAD_CONF=/etc/modules-load.d/surface-laptop-se-buttons.conf

DRY_RUN=0
UNINSTALL=0

usage() {
	cat <<'EOF'
Usage: hotkeys/install.sh [OPTIONS]

Install, upgrade, or uninstall the surface_laptop_se_buttons DKMS driver
(enables physical Volume, Brightness, and EC Power keys on Surface Laptop SE).

Options:
  --dry-run     Print what would be done without modifying the system (no root needed)
  --uninstall   Unload and remove the DKMS driver and modules-load drop-in
  -h, --help    Show this help message

Exit codes:
  0  Success
  1  Error
  2  Skipped cleanly because kernel lockdown (Secure Boot) blocks DKMS modules
EOF
}

for arg in "$@"; do
	case "$arg" in
	--dry-run) DRY_RUN=1 ;;
	--uninstall) UNINSTALL=1 ;;
	-h | --help)
		usage
		exit 0
		;;
	*)
		echo "Unknown option: $arg (try --help)" >&2
		exit 1
		;;
	esac
done

is_lockdown_active() {
	if [ -r /sys/kernel/security/lockdown ] &&
		grep -qE '\[(integrity|confidentiality)\]' /sys/kernel/security/lockdown 2>/dev/null; then
		return 0
	fi
	if [ -r /proc/cmdline ] &&
		grep -qE '(^| )lockdown=(integrity|confidentiality)( |$)' /proc/cmdline 2>/dev/null; then
		return 0
	fi
	return 1
}

headers_package() {
	local base="/usr/lib/modules/$KERNEL/pkgbase"
	if [ -r "$base" ]; then
		printf '%s-headers\n' "$(cat "$base")"
	fi
}

list_dkms_versions() {
	local dkms_status
	dkms_status=$(dkms status 2>/dev/null || true)
	{
		echo "$dkms_status" | sed -n -E "s#^$N(/|, )([^,:]+).*#\2#p"
		for d in /usr/src/"$N"-* /usr/src/surface-laptop-se-buttons-*; do
			[ -d "$d" ] || continue
			local bn
			bn=$(basename "$d")
			bn=${bn#"$N"-}
			bn=${bn#surface-laptop-se-buttons-}
			echo "$bn"
		done
	} | sort -u
}

do_uninstall() {
	if [ "$DRY_RUN" -eq 1 ]; then
		echo "[dry-run] Would unload $N if loaded"
		echo "[dry-run] Would remove $MODLOAD_CONF"
		echo "[dry-run] Would run dkms remove for any installed $N versions and clean /usr/src/${N}-*"
		exit 0
	fi

	[ "$(id -u)" -eq 0 ] || {
		echo "Run with sudo to uninstall $N." >&2
		exit 1
	}

	if lsmod | grep -q "^${N} "; then
		modprobe -r "$N" || true
	fi

	rm -f "$MODLOAD_CONF"

	if command -v dkms >/dev/null 2>&1; then
		local ver
		while IFS= read -r ver; do
			[ -n "$ver" ] || continue
			dkms remove -m "$N" -v "$ver" --all 2>/dev/null || true
		done < <(list_dkms_versions)
	fi

	rm -rf /usr/src/"$N"-* /usr/src/surface-laptop-se-buttons-*
	echo ">>> Uninstalled $N (if present) and removed $MODLOAD_CONF."
	exit 0
}

if [ "$UNINSTALL" -eq 1 ]; then
	do_uninstall
fi

# Check Secure Boot / kernel lockdown before doing any work.
# Under Omarchy Secure Boot (systemd-boot + linux-omarchy + lockdown=integrity),
# CONFIG_INTEGRITY_MACHINE_KEYRING (MOK) is disabled and locally built DKMS
# modules are always rejected by the kernel. Exit 2 so setup-system.sh treats
# this as a clean skip and lets setup-user.sh configure fallback Hyprland keys.
if is_lockdown_active; then
	cat <<'EOF'
==> Hotkeys (DKMS): skipped — Secure Boot kernel lockdown (lockdown=integrity) is active.
    linux-omarchy rejects locally built DKMS modules while Secure Boot lockdown is enabled
    (mokutil/MOK is not supported on systemd-boot + linux-omarchy).
    - Keeping Secure Boot ON (required for Fortnite / Easy Anti-Cheat):
      Fallback volume/brightness shortcuts + XF86Search will be configured in Hyprland instead.
    - Want native physical Volume/Brightness keys today (without Fortnite/EAC)?
      Disable Secure Boot in UEFI and run 'omarchy setup security' ("Turn off Secure Boot"),
      then re-run './setup.sh --hotkeys-only'. See README.md for details.
EOF
	exit 2
fi

[ -n "$V" ] || {
	echo "Could not read PACKAGE_VERSION from $SRC/dkms.conf." >&2
	exit 1
}

if [ "$DRY_RUN" -eq 1 ]; then
	hdr=$(headers_package || true)
	echo "[dry-run] Kernel lockdown is OFF; would install $N $V via DKMS for kernel $KERNEL"
	echo "[dry-run] Would ensure packages installed: dkms${hdr:+ $hdr}"
	echo "[dry-run] Would stage /usr/src/$N-$V, run dkms add/build/install, write $MODLOAD_CONF, and modprobe $N"
	exit 0
fi

[ "$(id -u)" -eq 0 ] || {
	echo "Run with sudo." >&2
	exit 1
}

# After a kernel update, pacman removes the running kernel's modules.
[ -d "/lib/modules/$KERNEL" ] || {
	echo "The running kernel ($KERNEL) is no longer installed (likely after a kernel update)." >&2
	echo "Reboot into the updated kernel, then run this again." >&2
	exit 1
}

# Ensure dkms and matching kernel headers are installed on Arch/Omarchy.
if command -v pacman >/dev/null 2>&1; then
	pkgs_needed=()
	pacman -Q dkms >/dev/null 2>&1 || pkgs_needed+=(dkms)
	hdr=$(headers_package || true)
	if [ -n "$hdr" ] && ! pacman -Q "$hdr" >/dev/null 2>&1; then
		pkgs_needed+=("$hdr")
	fi
	if [ "${#pkgs_needed[@]}" -gt 0 ]; then
		echo "==> Installing required packages: ${pkgs_needed[*]}"
		pacman -S --needed --noconfirm "${pkgs_needed[@]}"
	fi
fi

command -v dkms >/dev/null 2>&1 || {
	echo "dkms is not installed. Install it with: omarchy pkg add dkms" >&2
	exit 1
}

KBUILD="/lib/modules/$KERNEL/build"
[ -d "$KBUILD" ] || {
	hdr=$(headers_package || true)
	echo "No kernel headers for the running kernel ($KERNEL): $KBUILD is missing." >&2
	if [ -n "$hdr" ]; then
		echo "Install them with: sudo pacman -S --needed $hdr (or run 'omarchy update' and reboot)." >&2
	fi
	exit 1
}

# Enumerate all currently registered/staged versions of this module.
dkms_status=$(dkms status 2>/dev/null || true)
old_versions=$(list_dkms_versions)
installed_here=$(
	echo "$dkms_status" |
		sed -n -E "s#^$N(/|, )([^,:]+), ([^,:]+), [^:]*: installed.*#\2 \3#p" |
		while read -r ver kern; do
			[ "$kern" = "$KERNEL" ] && echo "$ver"
		done
)

same_registered=0
v_was_installed=0
others=()
others_installed=()

for ov in $old_versions; do
	if [ "$ov" = "$V" ]; then
		same_registered=1
	else
		others+=("$ov")
	fi
done
for iv in $installed_here; do
	if [ "$iv" = "$V" ]; then
		v_was_installed=1
	else
		others_installed+=("$iv")
	fi
done

# 1. Stage and build the new version before removing older versions.
if [ "$same_registered" -eq 1 ]; then
	echo "==> Version $V is already registered; removing it to rebuild cleanly..."
	dkms remove -m "$N" -v "$V" --all 2>/dev/null || true
fi

mkdir -p "/usr/src/$N-$V"
cp "$SRC"/{surface_laptop_se_buttons.c,Makefile,dkms.conf} "/usr/src/$N-$V/"
dkms add -m "$N" -v "$V"

rc=0
dkms build -m "$N" -v "$V" || rc=$?
if [ "$rc" -ne 0 ]; then
	log="/var/lib/dkms/$N/$V/build/make.log"
	if [ "$rc" -ne 77 ] && [ -f "$log" ]; then
		echo "Last lines of $log:" >&2
		tail -n 20 "$log" >&2
	fi
	dkms remove -m "$N" -v "$V" --all 2>/dev/null || true
	rm -rf "/usr/src/$N-$V"
	if [ "$rc" -eq 77 ]; then
		echo "Kernel $KERNEL is older than 6.7, which this driver doesn't support." >&2
	elif [ "${#others_installed[@]}" -gt 0 ]; then
		echo "Build failed; your existing driver version remains installed." >&2
	elif [ "$same_registered" -eq 1 ] && [ "$v_was_installed" -eq 1 ]; then
		echo "Build failed after removing $V for rebuild; no driver is installed now." >&2
	else
		echo "Build failed; nothing was installed." >&2
	fi
	exit 1
fi

# 2. Build succeeded; remove older versions and install the new one.
for ov in "${others[@]}"; do
	dkms remove -m "$N" -v "$ov" --all 2>/dev/null || true
	rm -rf "/usr/src/$N-$ov"
done

if ! dkms install -m "$N" -v "$V"; then
	echo "dkms install failed. Re-run after resolving the error above." >&2
	exit 1
fi

# Ensure module auto-loads cleanly on every boot.
install -D -m 0644 /dev/stdin "$MODLOAD_CONF" <<EOF
# Surface Laptop SE EC volume/brightness/power hotkey driver
$N
EOF

rmmod "$N" 2>/dev/null || true
if ! modprobe "$N"; then
	echo "modprobe $N failed. Check: journalctl -b -k | tail -n 30" >&2
	exit 1
fi

dkms status "$N"
grep -E 'N: Name="Surface Laptop SE' /proc/bus/input/devices ||
	echo "Warning: $N loaded but no Surface Laptop SE input device appeared. Check: journalctl -b -k | grep -i $N"
echo ">>> Installed $N $V ($MODLOAD_CONF). Rebuilds automatically on kernel updates."
