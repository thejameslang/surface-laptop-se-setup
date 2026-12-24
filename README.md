# Surface Laptop SE Setup for Omarchy (4.6.2+)

Clone-and-run provisioning for the **Microsoft Surface Laptop SE** (Intel Celeron N4120, UHD Graphics 600, 8 GB RAM, 128 GB eMMC, 11.6" 1366×768) running [Omarchy Linux](https://omarchy.org/) (`linux-omarchy` 7.3+ on `systemd-boot`).

Designed to be safe, idempotent, snapshot-protected, and repeatable across multiple identical Surface Laptop SEs.

## Quickstart

```sh
git clone https://github.com/thejameslang/surface-laptop-se-setup
cd surface-laptop-se-setup

# Preview everything without sudo or touching any files
./setup.sh --dry-run

# Apply (run as your normal user — sudo is used only for the system layer)
./setup.sh
```

Reboot once after applying so Intel HuC firmware (embedded in the initramfs via `omarchy-boot-rebuild`) and the cold-boot `thermald` RAPL fix take effect.

> **Why `./setup.sh` instead of `sudo ./setup.sh`?**
> Running as your normal user guarantees `~/.config/` files are never owned by root and lets `omarchy` / `hyprctl` / `systemctl --user` talk directly to your active Hyprland session. (`sudo ./setup.sh` also works — it drops privileges via `runuser` for the user layer.)

## CLI Options

| Option | What it does |
|---|---|
| `--dry-run` | Preview both system and user layers without `sudo` or modifying any files |
| `--rollback` | Cleanly revert all system and user changes (rebuilds boot image if needed) |
| `--lean-gpu` | **Opt-in:** delegates to `./lean-gpu.sh` to disable global blur, window transparency, and visual screensaver (~0.4–1.0 W & UHD 600 memory-bandwidth savings; off by default to preserve Omarchy's visual flair) |
| `--system-only` | Run only `scripts/setup-system.sh` |
| `--user-only` | Run only `scripts/setup-user.sh` (no `sudo`) |
| `--thermal-only` | Apply/revert only the `thermald` 75 °C limit + cold-boot RAPL race fix |
| `--hotkeys-only` | Apply/revert only the EC hotkey DKMS driver + Hyprland Search/fallback bindings |
| `--no-snapshot` | Skip automatic `omarchy snapshot create` before system changes |
| `--force` | Override the `Surface Laptop SE` DMI check |

## What It Configures

### 1. System Layer (`scripts/setup-system.sh` — `sudo`, takes `omarchy snapshot create` first)

| Change | Destination | Why |
|---|---|---|
| **`thermald` 75 °C limit + RAPL boot-race fix** | `/etc/thermald/thermal-conf.xml`, `/etc/modules-load.d/intel-rapl.conf`, `/etc/systemd/system/thermald.service.d/20-surface-se-rapl.conf` | Surface SE firmware cuts power at ~86–88 °C and exposes no usable ACPI trip points. On Omarchy, `thermald` also races `intel_rapl_msr` at boot (`NO RAPL sysfs present`). Loading RAPL early + waiting on sysfs + a 75 °C passive trip holds sustained loads at ~75 °C while keeping full 2.6 GHz bursts. |
| **UPower clean critical shutdown** | `/etc/UPower/UPower.conf.d/50-surface-se-battery.conf` | Sets `CriticalPowerAction=PowerOff` (keeping UPower's stock 2% / 5% / 20% thresholds). Under Omarchy `lockdown=integrity`, UPower's default `Auto` fails hibernation and falls back to `suspend` at 2%, draining the battery flat instead of shutting down cleanly. |
| **Functional `power-saver` profile** | `/usr/local/bin/surface-se-power-profile`, `/etc/systemd/system/surface-se-power-profile.service` | Celeron N4120 lacks HWP and ACPI `platform_profile`, making `power-profiles-daemon` a no-op. This event-driven D-Bus watcher caps `intel_pstate/max_perf_pct` to `75` (~1.95 GHz) in `power-saver` and `100` in `balanced` without conflicting with the Omarchy bar. |
| **Intel UHD 600 HuC firmware** | `/etc/modprobe.d/i915-glk-huc.conf` (`options i915 enable_guc=2`) + `omarchy-boot-rebuild` | Enables HuC firmware authentication (`glk_huc_4.0.0.bin`) for low-power HEVC/VP9 hardware media pipelines under `intel-media-driver` (`iHD`). |
| **eMMC writeback smoothing** | `/etc/sysctl.d/99-z-emmc-dirty.conf` (`16M` / `64M`) | Sorts after `99-omarchy-sysctl.conf` (`64M` / `256M`) to eliminate multi-second UI stalls during heavy writes on eMMC + LUKS + Btrfs. |
| **`hypridle` package** | `pacman -S --needed hypridle` | Enables the battery-only idle auto-suspend unit in the user layer. |
| **EC hotkey DKMS driver** | `hotkeys/install.sh` → `surface_laptop_se_buttons` v0.4 + `/etc/modules-load.d/surface-laptop-se-buttons.conf` | Binds ACPI `MSHW0040` (`\_SB_.BIND`) for physical Volume, Brightness, and EC Power keys when Secure Boot lockdown is OFF (cleanly skipped with exit code `2` when Secure Boot lockdown is ON). |

### 2. User Layer (`scripts/setup-user.sh` — non-root, `.bak` backups, preserves visual flair by default)

| Change | Where | Why |
|---|---|---|
| **Fix `GDK_SCALE=2 → 1`** | `omarchy hyprland monitor scaling --monitor eDP-1 1` | Stock Omarchy defaults `GDK_SCALE=2` until monitor scaling is saved, rendering XWayland/GTK apps at 2× on 1366×768. |
| **11.6" screen ergonomics & slide animation** | `~/.config/hypr/looknfeel.lua` (`gaps_in=3, gaps_out=4, border_size=1` + workspace `slide` animation), `~/.config/foot/foot.ini` (`pad=6x6`), `omarchy bar set omarchy.clock format "ddd h:mm AP"` (e.g. `Wed 8:25 PM`) | Reclaims vertical/horizontal chrome on 1366×768 with a compact 12-hour clock and smooth workspace slide transitions while keeping Omarchy's styling intact. |
| **Touchpad ergonomics** | `~/.config/hypr/input.lua` (`natural_scroll = true` + 1:1 finger-tracking 3-finger workspace swipe with `workspace_swipe_use_r = true`) | macOS-style natural scrolling and live 1:1 workspace dragging across numbered/empty workspaces (4-finger window throw stays at Omarchy's default; `tap-to-click` and `disable_while_typing` are already configured). |
| **Search key + Secure Boot fallback chords** | `~/.config/hypr/bindings.lua` | Binds physical `XF86Search` to the Omarchy App Grid (`{ ipc = "omarchy.dock.apps" }`). When Secure Boot lockdown blocks the DKMS driver, also adds `SUPER + F2/F3` (volume) and `SUPER + F5/F6` (brightness) using Omarchy's native OSD actions. |
| **Reclaim ~1.3 GB idle RAM** | `systemctl --user mask [--now] omarchy-browser-prewarm.service` | Stops Chrome from staying hidden in RAM with zero windows open (skips `--now` if Chrome windows are currently open). |
| **Explicit Intel VA-API (`iHD`)** | `~/.config/uwsm/env.d/20-surface-vaapi` (`export LIBVA_DRIVER_NAME=iHD`) | Ensures browsers, Electron, and `mpv` consistently select `intel-media-driver`. |
| **Battery-only 20-min idle auto-suspend** | `~/.config/hypr/surface-se-battery-suspend.conf` + `surface-se-battery-suspend.service` | Omarchy blanks the display at 305 s but does not auto-suspend on idle. Suspends to S3 `deep` sleep after 20 min only when `BAT1` is discharging and `stay-awake` is not active. |
| **Optional `--lean-gpu` mode** *(off by default)* | Delegates to `./lean-gpu.sh` (`omarchy dock background none`, `omarchy hyprland window transparency opaque`, `omarchy toggle screensaver`) | Opt-in battery/GPU mode: removes global 2-pass blur, terminal alpha compositing, and the 150 s visual screensaver (~0.4–1.0 W savings on UHD 600). |

## Optional Maximum Performance / Battery Mode (`./lean-gpu.sh`)

`./setup.sh` preserves Omarchy's visual flair (blur, terminal transparency, animations, screensaver) by default. Whenever you want to squeeze out maximum battery life and UHD 600 / 8 GB RAM headroom — either during setup (`./setup.sh --lean-gpu`) or anytime later — use the standalone, reversible `./lean-gpu.sh` script (no `sudo` required):

```sh
./lean-gpu.sh --status                              # inspect current visual/RAM state
./lean-gpu.sh --dry-run                             # preview default lean-gpu tweaks
./lean-gpu.sh                                       # disable blur, terminal opacity, visual screensaver
./lean-gpu.sh --no-animations --no-fcitx5           # maximum lean mode (+disable animations, +mask fcitx5/Xwayland)
./lean-gpu.sh --rollback                            # restore Omarchy's full visual flair & unmask fcitx5
```

| Flag | Effect | Trade-off |
|---|---|---|
| *(default)* | `omarchy dock background none`, `omarchy hyprland window transparency opaque`, `omarchy toggle screensaver` (keeps `screensaver.py` D-Bus inhibitor) | Saves ~0.4–1.0 W and UHD 600 bandwidth + ~90 MB screensaver RSS; removes glass blur & translucency |
| `--no-animations` | `omarchy toggle animations off` | Eliminates window fade/popin frame work on UHD 600 |
| `--no-fcitx5` | Masks `omarchy-fcitx5.service` | Frees ~92 MB RAM (stops `fcitx5` ~33 MB and keeps `Xwayland` ~59 MB dormant until an X11 app launches); **English-only laptops** — skip if you use CJK IME or `Shift+CapsLock` XCompose |
| `--status` | Prints current blur, transparency, screensaver, animations, and `fcitx5` states | Read-only |
| `--dry-run` / `--rollback` | Preview or cleanly revert all changes | Safe & idempotent |

## Optional Battery Gauge Guard (`./battery-guard.sh`)

Some Surface Laptop SE units have a worn or miscalibrated battery gauge that jumps straight from ~3% to 0%, cutting power before UPower's default 2% clean shutdown. Because healthy units don't need an earlier shutdown, `./setup.sh` leaves UPower at its stock 2% / 5% thresholds (while fixing `CriticalPowerAction=PowerOff`).

For any individual laptop showing a 3%→0% drop, run the standalone, reversible `./battery-guard.sh` script to install `power/60-surface-se-battery-guard.conf` → `/etc/UPower/UPower.conf.d/60-surface-se-battery-guard.conf` (`PercentageLow=20.0`, `PercentageCritical=10.0`, `PercentageAction=6.0`, `CriticalPowerAction=PowerOff`):

```sh
./battery-guard.sh --status          # check whether the guard is installed & effective UPower settings (no sudo)
./battery-guard.sh --dry-run         # preview changes without sudo
./battery-guard.sh                   # take omarchy snapshot, install 60-surface-se-battery-guard.conf, restart upower
./battery-guard.sh --rollback        # remove 60-surface-se-battery-guard.conf and restore stock 2%/5% thresholds
```

*(Also supports `--no-snapshot` and `-h`/`--help`; live apply/rollback auto-elevates via `sudo`.)*

## Secure Boot vs. EC Hotkeys vs. Fortnite / Easy Anti-Cheat

The Surface Laptop SE reports physical Volume, Brightness, and EC Power keys via `ACPI_DEVICE_NOTIFY` (`0xc0`–`0xcd`) on `\_SB_.BIND` (`MSHW0040`). Upstream `surfacepro3_button` still refuses to bind non-`VGBI` devices on kernel 7.3, and ACPICA drops unbound device notifications silently (so no userspace `acpid`/netlink workaround is possible).

Under **Omarchy Secure Boot** (`systemd-boot` + `linux-omarchy` + `lockdown=integrity`), `CONFIG_INTEGRITY_MACHINE_KEYRING` (MOK) is not enabled and UEFI `db` keys (`sbctl`) do not verify `.ko` modules — **`linux-omarchy` rejects all locally built DKMS modules** (and `mokutil` cannot bypass this).

Choose the path that fits each laptop in your fleet:

1. **Keeping Secure Boot ON (required for Fortnite / Easy Anti-Cheat):**
   - Just run `./setup.sh`. `hotkeys/install.sh` detects `lockdown=integrity`, exits cleanly with code `2`, and skips DKMS without aborting.
   - `scripts/setup-user.sh` automatically binds **`XF86Search`** (works natively with Secure Boot ON) plus **`SUPER + F2/F3`** (volume) and **`SUPER + F5/F6`** (brightness).
   - Long-term: once the ~25-line `\_SB_.BIND` quirk is merged into mainline `surfacepro3_button.c` or `omacom/omarchy-pkgs` (`linux-omarchy`), physical keys will work natively with Secure Boot ON.
2. **Need physical Volume/Brightness keys today (no Fortnite / EAC needed):**
   - Omarchy's passphrase-based LUKS encryption is **not** bound to TPM PCR 7 — disabling Secure Boot does **not** break disk encryption, UFW, or `omarchy update`.
   - Disable Secure Boot in UEFI settings, boot Omarchy, and run `omarchy setup security` → **Turn off Secure Boot** (or `sudo omarchy-boot-secure disable --yes`).
   - Run `./setup.sh --hotkeys-only`. `surface_laptop_se_buttons` v0.4 builds cleanly on `linux-omarchy 7.3+` via DKMS and auto-rebuilds on kernel updates.
   - When the fix lands upstream in `linux-omarchy`, run `sudo bash hotkeys/install.sh --uninstall` and re-enable Secure Boot via `omarchy setup security`.

## Why the Thermal Fix Is Needed

The firmware cuts power when the CPU package reaches ~86–88 °C (showing a thermometer icon if turned straight back on) and exposes no usable ACPI trip points, leaving `thermald` inactive until ~105 °C.

15-minute runs of `thermal/stress-test.sh` (all CPU cores + UHD 600 GPU) on Omarchy:

| | No fix | Turbo boost off | `thermald` limit at 75 °C |
|---|---|---|---|
| Result | Shut down at 4 min 43 s | Shut down at 7 min 11 s | Ran the full 15 minutes |
| CPU temperature | 86–88 °C at the end | 84–86 °C at the end | Held at 74–76 °C, peak 78 °C |
| CPU speed under load | about 1890 MHz | 1094 MHz | about 1400 MHz |

Longer runs of the same combined CPU+GPU test with the 75 °C limit held without drift (board sensors peaked at 67 °C):

| Run | Result | CPU temperature | CPU speed | Power limit |
|---|---|---|---|---|
| 1 hour | Ran the full 60 minutes | 74.9 °C average, peak 78 °C | about 1370 MHz | about 6.0 W |
| 2 hours | Ran the full 120 minutes | 74.9 °C average, peak 78 °C | about 1330 MHz | about 5.8 W |

Turning turbo boost off isn't enough because it slows CPU cores without capping the shared-package GPU. `thermald` lowers package RAPL PL1 (from 10 W down to ~5.8–6.0 W) only when hot, so interactive work keeps full 2.6 GHz bursts. Pairing `/etc/thermald/thermal-conf.xml` with `intel-rapl.conf` + `20-surface-se-rapl.conf` ensures `thermald` binds RAPL on every cold boot.

## Verification

After applying and rebooting:

```sh
omarchy rollcall                                          # expect all checks passing
hyprctl configerrors                                      # expect empty output
journalctl -u thermald -b | grep -iE 'config|RAPL'        # expect thermal-conf.xml loaded, NO "NO RAPL sysfs present"
journalctl -b -k | grep -iE 'guc|huc'                     # expect HuC firmware authenticated
systemctl is-active thermald surface-se-power-profile     # active
systemctl --user is-active surface-se-battery-suspend     # active
```

*(Note: `thermald` logs a benign `XML zone: invalid sensor type []` line when reading `thermal-conf.xml`; throttling still works as verified above.)*

Optional thermal stress test (auto-stops at 83 °C; logs to `~/.cache/thermal-test/`):

```sh
omarchy pkg add stress-ng glmark2
bash thermal/stress-test.sh        # 15 minutes (or pass custom minutes)
```

## Rollback & Recovery

```sh
./setup.sh --rollback --dry-run    # preview rollback
./setup.sh --rollback              # revert system + user changes (reboot after)
```

- **Emergency boot fallback (if HuC ever causes GPU issues):** Select the pre-change snapshot from the `systemd-boot` menu (created automatically by `omarchy snapshot create`), or disable Secure Boot / pass `i915.enable_guc=0`.
- **Wake from sleep (with DKMS driver):** Only the Power key wakes the laptop from S3 sleep; volume and brightness presses are ignored while suspended so it won't wake in a bag.

## Files

| Path | What it is |
|---|---|
| `setup.sh` | Top-level clone-and-run wrapper (orchestrates system + user layers) |
| `lean-gpu.sh` | Standalone reversible opt-in script for maximum UHD 600 / battery / RAM lean mode |
| `battery-guard.sh` | Standalone reversible opt-in script for units with a 3%→0% battery gauge drop |
| `scripts/setup-system.sh` | Root/system provisioning & rollback script |
| `scripts/setup-user.sh` | Non-root Omarchy/Hyprland user-space provisioning & rollback script |
| `power/` | `thermald` RAPL fix, `50-surface-se-battery.conf` (`CriticalPowerAction=PowerOff`), `60-surface-se-battery-guard.conf` (opt-in 6%/10% guard), `power-saver` D-Bus helper, `i915` HuC modprobe, eMMC sysctl |
| `desktop/` | Battery-only 20-min `hypridle` auto-suspend config & user unit (`surface-se-battery-suspend.{conf,service}`) |
| `thermal/thermal-conf.xml` | `thermald` 75 °C passive limit config |
| `thermal/stress-test.sh` | Combined CPU + GPU stress test with 83 °C safety cutoff |
| `hotkeys/install.sh` | Omarchy-aware DKMS installer/uninstaller (cleanly skips under Secure Boot lockdown) |
| `hotkeys/dkms/` | `surface_laptop_se_buttons` v0.4 driver source, `Makefile`, `dkms.conf` |

The ACPI/EC investigation behind the hotkey driver is documented in [surface-laptop-se-hotkeys](https://github.com/thejameslang/surface-laptop-se-hotkeys).
