# omarchy-ascii-monitor

A btop-style system monitor for [Omarchy](https://omarchy.org), drawn on the desktop in the bottom-right corner. It sits above the wallpaper and below every window, takes no clicks, and follows the current theme's colors, so it changes with `omarchy theme set`.

![ASCII Monitor on the White Hawk theme](screenshots/monitor.png)

- **cpu**: total usage with the package temperature, a history of the last ~80 seconds as vertical bars on a fixed 0–100% scale, usage by core type (P-cores, E-cores and low-power E-cores on hybrid Intel CPUs, or one row on other CPUs), load average, battery and clock speed.
- **mem**: RAM, swap and the root disk, used and total, plus uptime.
- **net**: download and upload speed and totals for the interface that carries the default route, with its name and local IP address.

Bars turn the theme's warning color past 70% and its urgent color past 85%.

## Install

```sh
omarchy plugin add https://github.com/roberbravo/omarchy-ascii-monitor.git --enable
omarchy restart shell
```

## Update

```sh
omarchy plugin update omarchy-ascii-monitor
omarchy restart shell
```

The shell caches a service plugin's QML once it has loaded it, so saving, reloading or toggling the plugin does not pick up a new version. Restart the shell after every update or local edit.

## Remove

```sh
omarchy plugin disable omarchy-ascii-monitor
omarchy plugin remove omarchy-ascii-monitor
```

## How it works

Everything is read locally, every 2 seconds:

| Data | Source |
| --- | --- |
| CPU usage, per thread | `/proc/stat` |
| Core types | `/sys/devices/cpu_core/cpus`, `/sys/devices/cpu_atom/cpus`, each thread's `cpuinfo_max_freq` |
| Clock speed | `/proc/cpuinfo` |
| Temperature | the `coretemp`, `k10temp`, `zenpower` or `cpu_thermal` hwmon sensor, else `thermal_zone0` |
| Memory and swap | `/proc/meminfo` |
| Disk (every 30 s) | `df /` |
| Network | `/proc/net/dev`; interface and IP from `ip route get 1.1.1.1` (every 30 s), a routing-table lookup that sends no traffic |
| Battery | the first `/sys/class/power_supply/BAT*` |

The plugin makes no network connections and stores nothing.

**Privacy note:** the monitor shows your local IP address on the desktop, so it appears in screenshots and screen shares.

## Languages

English and Spanish. A missing language falls back to English; add a catalog under `i18n/` to translate it.

## License

[MIT](LICENSE)
