# Surface Laptop SE setup for Omarchy

One script to run on a fresh [Omarchy](https://omarchy.org/) install on a
Microsoft Surface Laptop SE:

- **Thermal fix:** tells `thermald` to start throttling at 75 °C. The laptop
  has no fan, and without this its firmware cuts the power under heavy load.
- **Hotkeys:** installs a small kernel driver (with DKMS) that makes the
  volume, brightness and power keys work, and binds the Search key to the app
  launcher.

## Install

```sh
git clone https://github.com/thejameslang/surface-laptop-se-setup
cd surface-laptop-se-setup
sudo bash setup.sh
```

It was tested on Omarchy with kernel 7.3 and Secure Boot off. It should work
on other Arch-based systems, apart from the Search key binding, which is
Omarchy's. The hotkey driver needs kernel 6.7 or newer.

The script installs what it needs (`thermald`, `lm_sensors`, `dkms` and the
headers for your kernel; Omarchy ships most of these already), applies both
fixes and prints a summary. The two fixes are independent: if one fails, the
other is still applied. You can run it again at any time.

| Option | What it does |
|---|---|
| `--thermal-only` | Only set the `thermald` limit |
| `--hotkeys-only` | Only install the hotkey driver and bind the Search key |
| `--force` | Run even if the firmware doesn't report a Surface Laptop SE |

### With Secure Boot on

This is untested. The hotkey driver would have to be signed with a key the
firmware trusts. DKMS signs it with `/var/lib/dkms/mok.pub`; with `mokutil`
installed, the script tells you whether that key is enrolled and how to enrol
it. The thermal fix doesn't depend on Secure Boot.

## Why the thermal fix is needed

The firmware cuts the power when the CPU reaches about 86–88 °C, and shows a
thermometer symbol if you turn the laptop straight back on. It gives Linux no
usable trip points, so `thermald` would only act near the CPU's own 105 °C
limit, which the laptop never reaches.

These are 15-minute runs of `thermal/stress-test.sh` (all CPU cores plus the
graphics chip) on Omarchy:

| | No fix | Turbo boost off | `thermald` limit at 75 °C |
|---|---|---|---|
| Result | Shut down at 4 min 43 s | Shut down at 7 min 11 s | Ran the full 15 minutes |
| CPU temperature | 86–88 °C at the end | 84–86 °C at the end | Held at 74–76 °C, peak 78 °C |
| CPU speed under load | about 1890 MHz | 1094 MHz | about 1400 MHz |

With the `thermald` limit, longer runs of the same test held too:

| Run | Result | CPU temperature | CPU speed | Power limit |
|---|---|---|---|---|
| 1 hour | Ran the full 60 minutes | 74.9 °C average, peak 78 °C | about 1370 MHz | about 6.0 W |
| 2 hours | Ran the full 120 minutes | 74.9 °C average, peak 78 °C | about 1330 MHz | about 5.8 W |

The temperature didn't drift: every half hour of the two-hour run averaged
74.9–75.0 °C, and the board sensors peaked at 67 °C.

Turning turbo boost off, which an earlier version of this repo did, isn't
enough: it slows the CPU cores but not the graphics chip in the same package.
`thermald` lowers the power limit of the whole package instead (from 10 W to
5–7 W while hot), and only while it's hot, so the laptop runs at full speed
the rest of the time.

Lighter loads never got near the limit. Minecraft Java ran at about 71 °C.

## Check that it worked

```sh
systemctl is-active thermald                 # active
journalctl -u thermald -b | grep 'config'    # Using config file /etc/thermald/thermal-conf.xml
sudo dkms status surface_laptop_se_buttons   # should say "installed"
sensors                                      # temperatures
```

`thermald` also logs `XML zone: invalid sensor type []` when it reads the
config. The limit works anyway.

To test the thermal fix under load:

```sh
sudo pacman -S --needed stress-ng glmark2
bash thermal/stress-test.sh        # 15 minutes; or pass a number of minutes
```

It logs temperatures to `~/.cache/thermal-test/` and stops by itself if the
CPU reaches 83 °C, so a failing fix doesn't cut the power. Save your work
first anyway.

## What it changes

| Change | Where |
|---|---|
| `thermald` limit | `/etc/thermald/thermal-conf.xml` (an existing, different file is kept as `thermal-conf.xml.bak.<time>`) |
| Hotkey driver | `/usr/src/surface_laptop_se_buttons-0.4`, built and installed by DKMS, rebuilt on every kernel update |
| Search key | One `o.bind("XF86Search", ...)` line at the end of `~/.config/hypr/bindings.lua`, unless the file already mentions `XF86Search` |

## Uninstall

```sh
# thermald limit
sudo rm /etc/thermald/thermal-conf.xml
sudo systemctl restart thermald

# Hotkey driver
sudo modprobe -r surface_laptop_se_buttons
sudo dkms remove -m surface_laptop_se_buttons -v 0.4 --all
sudo rm -rf /usr/src/surface_laptop_se_buttons-0.4
```

Remove the Search key line from `~/.config/hypr/bindings.lua` by hand.

Remove the hotkey driver once you run a kernel whose own `surfacepro3_button`
driver supports the Laptop SE. Both match the same device, so you don't want
both.

## Notes

- **Wake from sleep:** only the Power key wakes the laptop. Volume and
  brightness presses are ignored while it's asleep, so it doesn't wake up in a
  bag.
- **Battery:** treat the last 5% as empty. The gauge can jump from 3% to 0%,
  and the battery then cuts out before the system's clean shutdown at 2%.
  Omarchy's only warning is one 30-second notification at 10%.

## Files

| Path | What it is |
|---|---|
| `setup.sh` | The one script: installs packages, applies the thermal fix, runs the hotkey installer, binds the Search key |
| `thermal/thermal-conf.xml` | The `thermald` config with the 75 °C limit |
| `thermal/stress-test.sh` | CPU and graphics stress test with temperature logging |
| `hotkeys/install.sh` | DKMS installer and upgrader for the driver |
| `hotkeys/dkms/` | Driver source, `Makefile`, `dkms.conf` |

The investigation behind the hotkey driver (EC traces, DSDT, upstream kernel
patch) is in
[surface-laptop-se-hotkeys](https://github.com/thejameslang/surface-laptop-se-hotkeys).
