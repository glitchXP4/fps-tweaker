# FPS Tweaker

A Windows + Fortnite optimization utility focused on **minimum input delay, low network latency, and high FPS**.

It ships as a single **standalone `.exe`** with a GUI where you **individually pick** each tweak. Every change is **backed up before it is applied** and can be undone with one click. Nothing destructive is done — Windows Defender, system files, and security settings are never touched.

![Status](https://github.com/glitchXP4/fps-tweaker/actions/workflows/build.yml/badge.svg)

---

## Download

1. Go to the **Actions** tab → latest **Build FpsTweaker.exe** run → download the **`FpsTweaker-exe`** artifact, **or** grab `FpsTweaker.exe` from the latest [Release](../../releases).
2. Right-click `FpsTweaker.exe` → **Run as administrator** (it also self-elevates if you forget).

> SmartScreen may warn because the exe is unsigned. Click *More info → Run anyway*, or build it yourself (see below).

---

## What it does

Tweaks are grouped and **individually selectable**. Tags: `[moderate]` = changes default behavior, `[AGGRESSIVE]` = disables a background feature/service, `(reboot)` = needs a restart to take effect.

### Windows — Input
- **Disable Mouse Acceleration** — 1:1 mouse movement for consistent aim
- **Remove Menu Show Delay**
- **Visual Effects: Best Performance** — kills animations that cost frames

### Windows — Scheduling / GPU
- **Win32PrioritySeparation** — bias CPU toward the foreground game
- **Boost "Games" Task Priority (MMCSS)**
- **Hardware-Accelerated GPU Scheduling (HAGS)** `(reboot)`
- **Increase GPU TDR Delay** `[moderate]`

### Windows — Network
- **Disable Network Throttling + Max System Responsiveness**
- **Disable Nagle's Algorithm** (per active adapter) `[moderate]`

### Windows — Power
- **Activate Ultimate / High Performance Power Plan**
- **Disable USB Selective Suspend**
- **Disable CPU Power Throttling**

### Windows — Game DVR / Game Mode
- **Disable Game DVR / Background Recording**
- **Enable Windows Game Mode**
- **Force Fullscreen Exclusive (disable FSE optimizations)** `[moderate]`

### Windows — Aggressive (off by default)
- **Disable Telemetry Service (DiagTrack)** `[AGGRESSIVE]`
- **Disable SysMain (Superfetch)** `[AGGRESSIVE]`
- **Set Telemetry Level to Minimum** `[AGGRESSIVE]`

### Fortnite
- **Apply Low-Latency GameUserSettings** — backs up `GameUserSettings.ini`, disables VSync/dynamic resolution, lowers shadows/post/effects, sets a 240 FPS limit
- **Disable Fullscreen Optimizations for FortniteClient**
- **Run Client at High CPU Priority** `[moderate]`

> Fortnite tweaks need the game installed (and launched once so `GameUserSettings.ini` exists). The tool auto-detects the Epic install path.

---

## Safety & reverting

- **Backups:** registry values, the Fortnite `.ini`, and service states are recorded to `%LOCALAPPDATA%\FpsTweaker\applied-state.json` before any change.
- **Restore point:** a System Restore Point is created before applying (toggle in the GUI).
- **Revert:** select applied tweaks → **Revert Selected**, or **Revert ALL Applied**. Reverting restores the exact previous value (or removes the key if it didn't exist).
- A log is written to `%LOCALAPPDATA%\FpsTweaker\fpstweaker.log`.

Reboot after applying scheduling/GPU tweaks (the ones tagged `(reboot)`).

---

## Build it yourself

Requires Windows + PowerShell 5.1 or 7+.

```powershell
pwsh -ExecutionPolicy Bypass -File build/Build-Exe.ps1
# -> dist/FpsTweaker.exe   (self-elevating, no console window)
```

The build uses [`ps2exe`](https://github.com/MScholtes/PS2EXE) (installed automatically).

## Command-line / scripting

The same script runs headless (useful for automation or testing):

```powershell
# List every tweak and its id
powershell -ExecutionPolicy Bypass -File src/FpsTweaker.ps1 -ListTweaks

# Apply specific tweaks by id
... -Apply mouse-accel,net-throttle,fn-performance-ini

# Revert specific tweaks, or everything
... -Revert mouse-accel
... -RevertAll
```

## Disclaimer

These are well-known community tweaks. Results vary by hardware. Use at your own risk — but everything here is reversible via the built-in Revert.
