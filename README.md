# Surface Laptop SE setup for Linux

One script that sets up a Microsoft Surface Laptop SE on Linux:

- **Thermal fix:** turns Intel turbo boost off, now and at every boot. The
  laptop has no fan, and with turbo on it overheats.
- **Hotkeys:** installs a small kernel driver (with DKMS) that makes the
  volume, brightness and power keys work.

## Install

```sh
git clone https://github.com/thejameslang/surface-laptop-se-setup
cd surface-laptop-se-setup
sudo bash setup.sh
```

It works on Debian-based distros (Linux Mint, Ubuntu, Pop!_OS, Debian, LMDE)
and needs kernel 6.7 or newer for the hotkeys. It was tested on Linux Mint
22.3.

The script installs what it needs (`dkms`, the kernel headers that match your
kernel, `sysfsutils`, `lm-sensors`), applies both fixes and prints a summary.
The two fixes are independent: if one fails, the other is still applied. You
can run it again at any time.

| Option | What it does |
|---|---|
| `--thermal-only` | Only turn turbo boost off |
| `--hotkeys-only` | Only install the hotkey driver |
| `--force` | Run even if the firmware doesn't report a Surface Laptop SE |

### With Secure Boot on

The hotkey driver has to be signed with a Machine Owner Key (MOK) that you
enrol once. If the driver can't load because of this, the script prints the
exact command for your key. It looks like this:

```sh
sudo mokutil --import /var/lib/shim-signed/mok/MOK.der
```

Set a one-time password when asked and reboot. On the blue MOK Manager screen
choose **Enroll MOK → Continue → Yes** and enter that password. The driver
then loads by itself at every boot, so you don't need to run the script again.

The thermal fix doesn't depend on Secure Boot.

## Check that it worked

```sh
cat /sys/devices/system/cpu/intel_pstate/no_turbo   # 1 means turbo is off
sudo dkms status surface_laptop_se_buttons          # should say "installed"
sensors                                             # temperatures
```

Check `no_turbo` again after a reboot to confirm the setting persists.

## What it changes

| Change | Where |
|---|---|
| Turbo off at boot | A `devices/system/cpu/intel_pstate/no_turbo = 1` line in `/etc/sysfs.conf`, applied by `sysfsutils` |
| Hotkey driver | `/usr/src/surface_laptop_se_buttons-0.4`, built and installed by DKMS, rebuilt on every kernel update |

## Uninstall

```sh
# Turbo back on
sudo sed -i '/intel_pstate\/no_turbo/d' /etc/sysfs.conf
echo 0 | sudo tee /sys/devices/system/cpu/intel_pstate/no_turbo

# Hotkey driver
sudo modprobe -r surface_laptop_se_buttons
sudo dkms remove -m surface_laptop_se_buttons -v 0.4 --all
sudo rm -rf /usr/src/surface_laptop_se_buttons-0.4
```

Remove the hotkey driver once you run a kernel whose own `surfacepro3_button`
driver supports the Laptop SE. Both match the same device, so you don't want
both.

## Notes

- **Search key:** it already works in the kernel as `XF86Search`. Bind it in
  your desktop's keyboard shortcut settings.
- **Wake from sleep:** only the Power key wakes the laptop. Volume and
  brightness presses are ignored while it's asleep, so it doesn't wake up in a
  bag.

## Files

| Path | What it is |
|---|---|
| `setup.sh` | The one script: installs packages, applies the thermal fix, runs the hotkey installer |
| `hotkeys/install.sh` | DKMS installer and upgrader for the driver |
| `hotkeys/dkms/` | Driver source, `Makefile`, `dkms.conf` |

The investigation behind the hotkey driver (EC traces, DSDT, upstream kernel
patch) is in
[surface-laptop-se-hotkeys](https://github.com/thejameslang/surface-laptop-se-hotkeys).
