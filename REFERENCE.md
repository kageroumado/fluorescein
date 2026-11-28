# Reference

## Command line

Install the link from Settings, or run the tool inside the app bundle at `Contents/Resources/fluorescein`.

```
fluorescein                      # everything, as text
fluorescein --json               # everything, as JSON (°C and bytes)
fluorescein diagnose             # what is wrong, why, and the command that fixes it
fluorescein history --days 7     # what went wrong, load, heaviest apps, busiest hours
fluorescein top -n 15 --memory   # heaviest apps
fluorescein temps                # every temperature sensor
fluorescein check                # exit 1 when a reading is past its limit
fluorescein watch --json         # one JSON object per line until interrupted
fluorescein thresholds           # the limits
fluorescein set cpu-usage 90     # change one; the app follows at once
fluorescein set gpu-temperature off
```

## How it reads the machine

- **Pushed by the system:** thermal state, memory pressure, power source and battery, volumes, display sleep, settings changes.
- **Sampled:** CPU, GPU, memory and temperatures. Every 2 seconds while the popover is open; every 10 while it is closed (30 in Low Power Mode); once a minute while the displays sleep, for the history.
- Temperatures, fans and power come from the SMC; GPU load from the I/O Registry.
- Per-app CPU and disk writes come from the kernel's resource coalitions. launchd starts each app, daemon and XPC service in a coalition, and everything a process starts joins it. The kernel keeps each coalition's totals, exited tasks included, so a compiler that ran for half a second between two samples still counts for the app that started it.
- Memory is read per process through `libproc`. Other users' processes are closed to it; the helper reads them exactly, and without it their resident size comes from one `ps` call per sample.

## History

30 days in `~/Library/Application Support/Fluorescein/history.sqlite`: readings by the minute, each app's CPU time, memory and disk writes by the hour, every problem from when it was found to when it cleared, fixes and restarts. The History window and `fluorescein history` read it; Settings switches it off or clears it. It records only while the app runs, so the popover offers to open it at login.

## The helper

An on-demand launch daemon, allowed under System Settings › Login Items & Extensions. It runs as root because the kernel gives other users' process counters to root alone.

- It answers one request, "the counters of these pids", and has none that writes, kills or runs anything.
- Connections from outside the signing team are dropped by the system; each message must come from the app or the tool by signing identifier.
- Every request has a 750 ms deadline; the helper exits after 30 seconds with no request.

## Building

```
xcodebuild -project Fluorescein.xcodeproj -scheme Fluorescein build
cd Kit && swift test
```

`Kit/` is the shared library (readers, diagnosis, history, helper protocol), `Fluorescein/` the app, `CLI/` the tool, `Helper/` the daemon's entry point. A Debug build launched with `-FLUORESCEIN_STAGE <directory>` shows the popover in two plain windows and writes the status item's states to PNG files.
