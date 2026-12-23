#!/bin/bash
# Stress test for the thermal fix: loads all CPU cores and the graphics chip
# together and logs temperatures every 2 seconds.
#
# Usage: bash thermal/stress-test.sh [minutes]     (default 15, no sudo needed)
#
# It stops by itself if the CPU reaches 83 C, a few degrees below the point
# where the firmware cuts power. The log is synced to disk after every line,
# so it survives a power cut: ~/.cache/thermal-test/log-<date>.csv
#
# Pass:  the CPU levels off around 75 C and the test runs to the end.
# Fail:  the safety stop triggers, or the laptop shuts down.

MINUTES=${1:-15}
DUR=$((MINUTES * 60))
STOP_AT=83
DIR=~/.cache/thermal-test
LOG=$DIR/log-$(date +%m%d-%H%M).csv
RAPL=/sys/class/powercap/intel-rapl:0/constraint_0_power_limit_uw

missing=
for tool in stress-ng glmark2-wayland; do
	command -v "$tool" >/dev/null || missing="$missing $tool"
done
if [ -n "$missing" ]; then
	echo "Missing:$missing. Install with: sudo pacman -S --needed stress-ng glmark2"
	exit 1
fi

# The CPU package sensor's zone number isn't fixed, so look it up.
pkg=
for z in /sys/class/thermal/thermal_zone*; do
	[ "$(cat "$z/type")" = x86_pkg_temp ] && pkg=$z/temp
done
[ -n "$pkg" ] || { echo "No x86_pkg_temp thermal zone found."; exit 1; }

mkdir -p "$DIR"
echo "time,cpu_c,board_c_max,mhz_avg,power_limit_w" > "$LOG"
echo "Running for $MINUTES minutes. Log: $LOG"

stress-ng --cpu "$(nproc)" --timeout "${DUR}s" >/dev/null 2>&1 &
cpu_job=$!
timeout "$DUR" glmark2-wayland --run-forever -s 1280x720 >/dev/null 2>&1 &
gpu_job=$!
stop_load() {
	kill "$cpu_job" "$gpu_job" 2>/dev/null
	pkill -P "$cpu_job" 2>/dev/null
}
trap 'stop_load; exit 130' INT TERM

result="PASS: ran the full $MINUTES minutes"
peak=0
end=$((SECONDS + DUR))
while [ "$SECONDS" -lt "$end" ]; do
	cpu=$(($(cat "$pkg") / 1000))
	board=0
	for z in /sys/class/thermal/thermal_zone*; do
		if [ "$(cat "$z/type")" = acpitz ]; then
			t=$(($(cat "$z/temp") / 1000))
			[ "$t" -gt "$board" ] && board=$t
		fi
	done
	mhz=$(awk '/MHz/ { s += $4; n++ } END { printf "%d", s / n }' /proc/cpuinfo)
	limit=$(awk '{ printf "%.1f", $1 / 1000000 }' "$RAPL" 2>/dev/null)
	echo "$(date +%T),$cpu,$board,$mhz,$limit" >> "$LOG"
	sync "$LOG"
	[ "$cpu" -gt "$peak" ] && peak=$cpu
	if [ "$cpu" -ge "$STOP_AT" ]; then
		result="FAIL: safety stop at $cpu C after $((SECONDS - end + DUR)) seconds"
		break
	fi
	sleep 2
done
stop_load
echo "$result (peak $peak C)" | tee -a "$LOG"
case "$result" in PASS*) exit 0 ;; *) exit 1 ;; esac
