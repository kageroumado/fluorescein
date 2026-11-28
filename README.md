# Fluorescein

Fluorescein shows a Mac's vital signs from the menu bar: CPU and GPU load, temperatures, memory, the heaviest apps, disk space, fans, power draw and battery. The menu bar holds one small drop until a reading passes a limit you set; then that reading appears beside it, and leaves when it recovers.

When something is wrong, the popover says what, in plain words, and offers the fix: "Memory is running short. iOS Simulators holds 11 GB across 4 devices." with a **Shut Down Simulators** button.

The same readings and findings are available to scripts and agents through the `fluorescein` command.

## Highlights

- One glyph while everything is within limits; `CPU 96% 91°` beside it when something isn't.
- A limit per reading: CPU usage, GPU usage, memory used, CPU temperature, GPU temperature, free disk space.
- Findings with one-click fixes: a full startup disk, memory pressure and who holds the memory, overheating and the app behind it, fans flat out under a light load, one app saturating the CPU.
- Heaviest apps by CPU or memory. Each app counts with everything it started, its helpers and the tools it ran (a build run by Claude counts for Claude). macOS's own processes are grouped by what they do, each with a real icon ("Spotlight indexing", "Siri and Apple Intelligence", "Wi-Fi and network").
- Thermal state, memory pressure, fans, power draw, every mounted disk, battery charge and health.
- Works with no privileges. An optional read-only helper adds exact memory figures for macOS's own processes and the kernel.

## Command line

Install the link from Settings, or run the tool inside the app bundle at `Contents/Resources/fluorescein`.

```
fluorescein                      # everything, as text
fluorescein --json               # everything, as JSON (°C and bytes)
fluorescein diagnose             # what is wrong, why, and the command that fixes it
fluorescein history --days 7      # what went wrong, load, heaviest apps, busiest hours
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
- Temperatures, fans and power come from the SMC; GPU load from the I/O Registry.
- Per-app CPU and disk writes come from the kernel's resource coalitions. launchd starts each app, daemon and XPC service in a coalition, and everything a process starts joins it, so a coalition is an app with all its helpers and the tools it ran. The kernel keeps each coalition's totals, including tasks that have already exited, so a compiler that ran for half a second between two samples still counts for the app that started it. Any user may read them.
- Memory is read per process through `libproc`. Other users' processes (WindowServer, Spotlight, Time Machine) are closed to it, and `sysmond` refuses clients without Apple's entitlement. With the helper installed they are read exactly; without it their resident memory comes from one `ps` call per sample, asked only for those processes.
- `Diagnostician` is a pure function from one set of vitals to findings; `ProcessCatalog` holds the names, descriptions and fixes of process families.

## History

The app keeps 30 days in `~/Library/Application Support/Fluorescein/history.sqlite`: one row of readings a minute, each app's CPU time, memory and disk writes by the hour, every problem from when it was first found to when it cleared (with the fix applied, if any), and restarts. The History window (the clock in the popover) and `fluorescein history` read it. Settings switches it off or clears it.

Recording costs one small write a minute. With the popover closed it reads every 10 seconds and walks the processes once a minute; while the displays sleep, once a minute. It records only while the app runs, so the popover offers to open the app at login.

## The helper

A launch daemon. The popover offers it until it is turned on or declined (Settings has the same switch); macOS then lists Fluorescein under System Settings › Login Items & Extensions, where the user allows it. The app re-reads the helper's standing each time the popover opens and starts using it at once. It runs as root because the kernel gives another user's process counters to root alone.

- **One request:** "the counters of these pids". A pid is only ever looked up; nothing in a request reaches a file, a shell or another process. There is no request that writes, kills or runs anything.
- **Who it answers:** the system drops connections from outside the signing team before the helper sees them (`XPCListener(service:requirement:)`), and each message must come from the app or the tool by signing identifier (`senderSatisfies`). Anyone else gets an empty reply. The client in turn accepts only this team's helper.
- **When it runs:** launchd starts it when a client connects, and it exits after 30 seconds with no request.
- **It never holds the app up:** every request has a deadline of 750 ms. While the helper is starting, or if it stops answering, that sample comes from `ps` and the helper is used from the first sample after it answers.
- **What it adds:** exact CPU and memory for every process, the kernel's own task, and bytes written to disk per process.

## Layout

| Path | What |
|---|---|
| `Kit/` | `FluoresceinKit`: readers, the `Sampler` actor, thresholds, the settings file. Shared by the app and the tool. |
| `Fluorescein/` | The menu-bar app: `VitalsStore`, `SettingsStore`, the popover, Settings. |
| `CLI/` | The `fluorescein` tool. |
| `Helper/` | The daemon's entry point and launchd property list. Its behavior is `HelperService` in the Kit. |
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
