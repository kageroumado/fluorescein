# Fluorescein

Fluorescein answers "why is my Mac slow?" from the menu bar. It stays a small drop while everything is fine; when something isn't, it names the cause in plain words and offers the fix: "Memory is running short. iOS Simulator holds 11 GB across 4 devices", with a **Shut Down Simulators** button.

<a href="https://kagerou.glass/get/fluorescein?from=readme"><img src=".github/download.svg" alt="Download Fluorescein for Mac" width="360" height="80"></a>

<img src=".github/fluorescein-popover.png" alt="Fluorescein's popover: CPU, GPU, temperature and memory, the heaviest apps with their icons, disks, fans and power draw" width="322">

## Highlights

- Find the cause: full disk, memory pressure, overheating, fans flat out under a light load, one app saturating the CPU.
- See each app with everything it started: a build run from a terminal or an agent counts for that app. macOS's own processes appear by what they do: Spotlight indexing, Siri and Apple Intelligence, Wi-Fi and network.
- Look back over 30 days of readings, problems and app activity.

## Notes

- Apple silicon · macOS 26+ · an optional read-only helper adds exact memory figures for system processes.
- Homebrew: `brew install --cask kageroumado/tap/fluorescein`.
- [Command line, how it reads the machine, and the helper](REFERENCE.md).
