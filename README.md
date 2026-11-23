# Fluorescein

Fluorescein shows a Mac's vital signs from the menu bar: CPU and GPU load, temperatures, memory, the heaviest apps, disk space, fans, power draw and battery. The menu bar holds one small drop until a reading passes a limit you set; then that reading appears beside it, and leaves when it recovers.

When something is wrong, the popover says what, in plain words, and offers the fix: "Memory is running short. iOS Simulators holds 11 GB across 4 devices." with a **Shut Down Simulators** button.

The same readings and findings are available to scripts and agents through the `fluorescein` command.

## Highlights

- One glyph while everything is within limits; `CPU 96% 91°` beside it when something isn't.
- A limit per reading: CPU usage, GPU usage, memory used, CPU temperature, GPU temperature, free disk space.
- Findings with one-click fixes: a full startup disk, memory pressure and who holds the memory, overheating and the app behind it, fans flat out under a light load, one app saturating the CPU.
- Heaviest apps by CPU or memory, with every helper counted under its app and system processes under names people know ("iOS Simulators", "Spotlight indexing", "Time Machine").
- Thermal state, memory pressure, fans, power draw, every mounted disk, battery charge and health.
- No helper, no daemon, no privileges.

## Command line

Install the link from Settings, or run the tool inside the app bundle at `Contents/Resources/fluorescein`.

```
fluorescein                      # everything, as text
fluorescein --json               # everything, as JSON (°C and bytes)
fluorescein diagnose             # what is wrong, why, and the command that fixes it
fluorescein top -n 15 --memory   # heaviest apps
fluorescein temps                # every temperature sensor
fluorescein check                # exit 1 when a reading is past its limit
fluorescein watch --json         # one JSON object per line until interrupted
fluorescein thresholds           # the limits
fluorescein set cpu-usage 90     # change one; the app follows at once
fluorescein set gpu-temperature off
```

## How it reads the machine

- **Pushed by the system, never polled:** thermal state, memory pressure, power source and battery, volumes mounting and unmounting, display sleep, settings changes.
- **Sampled, because they exist only as counters:** CPU, GPU, memory and temperatures. Every 2 seconds while the popover is open; every 10 seconds while it is closed, reading only what the enabled limits need; every 30 in Low Power Mode; never while the displays are asleep or with every limit off.
- Temperatures, fans and power come from the SMC; GPU load from the I/O Registry; per-app figures from `libproc`.
- Other users' processes (WindowServer, Spotlight, Time Machine) are closed to `libproc`, and `sysmond` refuses clients without Apple's entitlement, so their figures come from one `ps` call per sample, asked only for those processes. The kernel's own task is visible to neither.
- `Diagnostician` is a pure function from one set of vitals to findings; `ProcessCatalog` holds the names, descriptions and fixes of process families.

## Layout

| Path | What |
|---|---|
| `Kit/` | `FluoresceinKit`: readers, the `Sampler` actor, thresholds, the settings file. Shared by the app and the tool. |
| `Fluorescein/` | The menu-bar app: `VitalsStore`, `SettingsStore`, the popover, Settings. |
| `CLI/` | The `fluorescein` tool. |
| `project.yml` | The XcodeGen spec `Fluorescein.xcodeproj` is generated from. |

```
xcodegen generate
xcodebuild -project Fluorescein.xcodeproj -scheme Fluorescein build
cd Kit && swift test
```

A Debug build launched with `-FLUORESCEIN_STAGE <directory>` shows the popover in two plain windows, light and dark, and writes the status item's states to PNG files in that directory.

## Notes

- macOS 26+.
- Settings live in `~/Library/Application Support/Fluorescein/settings.json`.
- Popover components come from [Propofol](https://github.com/kageroumado/propofol).
