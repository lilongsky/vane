# Vane (`v0.9.0-beta.1`)

**Clean-Room Native Swift & C Apple Silicon / Intel Mac Thermal Controller**

English | [简体中文](README.zh-CN.md)

[![macOS CI](https://github.com/lilongsky/vane/actions/workflows/ci.yml/badge.svg)](https://github.com/lilongsky/vane/actions/workflows/ci.yml)
[![License: PolyForm Noncommercial 1.0.0](https://img.shields.io/badge/License-PolyForm%20Noncommercial%201.0.0-blue.svg)](LICENSE)
[![Source-Available](https://img.shields.io/badge/Source--Available-Personal%20%26%20Noncommercial%20Free-2ea44f.svg)](COMMERCIAL-LICENSE.md)
[![Platform: macOS 13+](https://img.shields.io/badge/macOS-13%2B%20(Apple%20Silicon%20%26%20Intel)-lightgrey.svg)](Package.swift)

Vane is a **100% clean-room**, **source-available** macOS fan and thermal management utility (`v0.9.0-beta.1`) built natively in **Swift, AppKit, CoreGraphics, and C**. Engineered specifically for Apple Silicon's bursty thermal behavior (with experimental Intel Mac support), Vane replaces heavy cross-platform wrappers with a native `LSUIElement` menu-bar experience, topology-aware control across 5 Mac hardware classes, and a minimal auditable root helper (`build=r4`) with a 30-second dead-man watchdog.

---

## Resource Efficiency & Benchmarks (vs. Macs Fan Control)

Measured live on **`Mac18,5`** (Apple M6, 12-core, 80 AppleSMC sensors, 1 fan) paired with the live pre-existing `v1` root helper daemon; bundled `r4` helper verification (`--selftest`) and `swift test` simulation coverage are reported separately:

| Component / Metric | Vane (Measured) | Macs Fan Control (Same-Machine Baseline) | Notes |
| :--- | :---: | :---: | :--- |
| **`Vane.app` Idle Memory** | **`14–15 MB` `phys_footprint`** (`~80–82 MB` `RSS`*) | `~35 MB` idle `RSS` / `~146 MB` active `RSS` | Lazy Console release (`windowWillClose -> nil`); `vanectl`: `1.97–1.98 MB` `phys_footprint` / `6.41–6.44 MB` `RSS` |
| **`Vane.app` CPU & Sample Latency** | **`0.0–0.1%` `ps %CPU`** (`~0.80–0.83%` of 1 core / `~0.07%` system-wide), **`10.13–10.79 ms`** / 80 SMC keys | — | Caches SMC key metadata at init (`CSMCKit`) to minimize per-tick allocations |
| **`Vane.app` Disk Bundle Size** | **`2.09 MB`** (`2,085,449 B` / `2,064 KB` on disk, `~1.01 MB` zipped, native arch) | `~53 MB` (`54,636 KB`) | **`~96%` smaller** on disk (native AppKit + CoreGraphics icon, embeds `vanectl` & universal `r4` helper) |
| **Privileged Helper (`vane-smc-helper`)** | **Bundled `r4`**: `131 KB` (`134,224 B`) universal `arm64 + x86_64`, `--selftest` OK<br/>**Live `v1` daemon**: `~5.2 MB` `RSS`, `0.0%` CPU | — | Single-file auditable C LaunchDaemon (`com.lilongsky.vane.smc-helper`); `r4` adds `Ftst`/mode `-1` hardening & C `--selftest` Intel `FS! `/`fpe2` coverage and awaits supervised root upgrade on `Mac18,5` |
| **Unit & Topology Sim Tests** | **`48/48` passed** (`0.123s`) | — | Swift Testing simulation across all 5 Mac topologies (`SMCHardwareProvider` / `ThermalEngine`); live hardware verified on `Mac18,5` |

> \* **Memory metric note**: On macOS, `phys_footprint` (`footprint` / Activity Monitor *Memory* column = `14 MB` for `Vane`) measures actual dirty/compressed private process memory, whereas `ps RSS` (`80,976–81,728 KB`, `79.72 MB` in `vanectl benchmark`) also counts shared read-only system framework mappings (AppKit, `CoreGlyphs.bundle`, dyld). Macs Fan Control's baseline (`36,080 KB` idle `RSS`, `~146 MB` active `RSS`) was measured via `ps RSS` on the same `Mac18,5` host.
>
> **Why Vane stays tiny**: `ConsoleWindowController` and its CoreGraphics curve/sparkline canvases are allocated **lazily** only when opened and completely torn down (`windowWillClose` -> `nil`) when closed. The background 1 Hz telemetry loop caches AppleSMC key metadata once at initialization in [`Sources/CSMCKit`](Sources/CSMCKit) (`IOKit` AppleSMC read-only + `IOHIDEventSystemClient` / `IOHIDServiceClient` thermal fallback + `IOPowerSources`) to minimize per-tick allocations.

---

## Screenshots (Light & Dark Mode)

High-DPI 2× Retina **Aqua (Light)** and **DarkAqua (Dark)** previews rendered natively with AppKit & CoreGraphics:

| View | Light Mode (Aqua) | Dark Mode (DarkAqua) |
| :--- | :---: | :---: |
| **Menu Bar Popover** | ![Popover Light](docs/images/popover-light.png) | ![Popover Dark](docs/images/popover-dark.png) |
| **Console · Dashboard** | ![Dashboard Light](docs/images/dashboard-light.png) | ![Dashboard Dark](docs/images/dashboard-dark.png) |
| **Console · Curves & Profiles** | ![Curves Light](docs/images/curves-light.png) | ![Curves Dark](docs/images/curves-dark.png) |
| **Console · 24h Schedule** | ![Schedule Light](docs/images/schedule-light.png) | ![Schedule Dark](docs/images/schedule-dark.png) |
| **Console · Hardware & Safety** | ![Settings Light](docs/images/settings-light.png) | ![Settings Dark](docs/images/settings-dark.png) |

---

## Architecture

Vane cleanly separates unprivileged UI/control logic from minimal privileged AppleSMC writes:

```mermaid
flowchart LR
    subgraph UserSpace["User Space (Unprivileged)"]
        App["VaneApp (AppKit LSUIElement)<br/>Menu Bar + Lazy 4-Page Console"]
        CLI["vanectl (Swift CLI)<br/>status / sensors / override / benchmark"]
        Core["VaneCore (Swift)<br/>ThermalEngine · TopologyProfiles<br/>ControlLoopRunner (1 Hz) · ConfigStore"]
        CSMC["CSMCKit (Zero-Alloc C)<br/>AppleSMC Read + IOHID Fallback + IOPM"]
        Client["HelperClient (AF_UNIX)"]
    end

    subgraph RootDaemon["Root LaunchDaemon"]
        Helper["com.lilongsky.vane.smc-helper<br/>(vane_smc_helper.c)<br/>getpeereid UID check · [F*Mn, F*Mx] clamp · 30s watchdog"]
    end

    HW[("AppleSMC / IOKit<br/>Fans & Thermal Sensors")]

    App --> Core
    CLI --> Core
    Core --> CSMC
    Core --> Client
    CSMC -->|Read-only IOKit / IOHID| HW
    Client <-->|"/var/run/com.lilongsky.vane.helper.sock (0600)"| Helper
    Helper -->|Whitelisted fan writes| HW
```

```text
+-------------------------------------------------------------------------+
| User Space (Unprivileged)                                               |
|   VaneApp (AppKit LSUIElement)  <--sync-->  vanectl (CLI)               |
|               \                               /                         |
|                v                             v                          |
|         VaneCore (ThermalEngine + 5 Topologies + ControlLoopRunner)     |
|            |                                       |                    |
|            v                                       v                    |
|   CSMCKit (C, 0-alloc/tick)               HelperClient (AF_UNIX)        |
|   AppleSMC read + IOHID + IOPM                     |                    |
+----------------------------------------------------|--------------------+
                                                     v
+-------------------------------------------------------------------------+
| Root LaunchDaemon (/var/run/com.lilongsky.vane.helper.sock, chmod 0600) |
|   com.lilongsky.vane.smc-helper (Sources/Helper/vane_smc_helper.c)      |
|   - getpeereid(2) UID check   - [F*Mn, F*Mx] hardware RPM clamp         |
|   - 30s dead-man watchdog (auto-restores Apple automatic mode)          |
+-------------------------------------------------------------------------+
```

---

## 5-Topology Mac Intelligence

Vane automatically inspects `hw.model`, `fanCount`, battery presence, and AppleSMC key signatures (`F*Mn`, `F*Mx`, `F*md`, `FS! `) to classify Macs into 5 thermal topologies (and allows manual override in Settings). Live physical hardware verification has been completed on **`Mac18,5`** (`compactSingleFanDesktop`, using the pre-existing `v1` daemon while `r4` awaits supervised root upgrade). The other 4 topologies (`fanlessPassive`, `singleFanLaptop`, `dualFanAsymmetricLaptop`, `multiFanWorkstation`) are **implemented and simulation-tested** (`swift test` across `SMCHardwareProvider` / `ThermalEngine`), and Intel `FS! ` / `fpe2` key handling is covered by `com.lilongsky.vane.smc-helper --selftest` + `SMCHardwareProvider` / `ThermalEngine` logic—all **unverified on physical hardware (experimental opt-in)**:

| Topology (`MacTopology`) | Representative Macs | Control Strategy |
| :--- | :--- | :--- |
| **`fanlessPassive`** | MacBook Air (M1–M4+) | Passive thermal monitoring & cooling headroom estimation; never issues fan RPM writes. |
| **`compactSingleFanDesktop`** | Mac mini (M1–M6), 24" iMac | Hotspot-first fusion (`TVDC`/`TVDG`/`TPDX`/`TH0x`), `day_balanced`, `evening_quiet`, `night_silent`, `performance` scaled to real `[F0Mn, F0Mx]`. |
| **`singleFanLaptop`** | MacBook Pro 13"/14" (single-fan) | Supports `0-RPM` acoustic hold with start/stop hysteresis, AC vs. Battery quiet offset, and battery/palm-rest skin limits. |
| **`dualFanAsymmetricLaptop`** | MacBook Pro 14"/16" Pro/Max & Dual-Fan Intel | Independent Left (`CPU+PMU`) / Right (`GPU+SSD`) curves, `0.80` vapor-chamber cross-coupling, and `12%` normalized beat-frequency delta clamp. |
| **`multiFanWorkstation`** | Mac Studio, iMac Pro, Mac Pro | High thermal-mass smoothing, continuous quiet tabletop baseline, and multi-blower normalized tracking. |

---

## Thermal Control Features

- **3-Second `dT/dt` Derivative Feedforward**: Rejects brief 1-second micro-spikes while detecting sustained 90°C single-core bursts and initiating fan ramp-up in **< 2 seconds**.
- **90-Second Thermal Soak Estimator**: Tracks sustained heat saturation via `TVS0` chassis skin temperature and continuous load duration so long renders or compilations stay cool before throttling.
- **5°C Safety Override Hysteresis**: Latches emergency cooling when CPU, GPU, PMU, Battery, or Chassis Skin reaches safety thresholds (`cpuStartC`, `gpuStartC`, `pmuStartC`, `batteryMaxC`, `skinMaxC`), and does **not** release until temperatures drop at least `5.0°C` below threshold—eliminating fan hunting/chatter.
- **0-RPM Laptop Start/Stop Hysteresis**: On `supportsZeroRPM` laptops, holds `0 RPM` silently below the start threshold, leaps cleanly to minimum mechanical spin speed above it, and enforces a `>= 10s` cool-down hold before returning the fan to `0 RPM`.
- **Dual-Fan Beat-Frequency Clamp**: Normalizes `0%–100%` across asymmetric `[minRPM, maxRPM]` fan pairs (`F0Mx != F1Mx`), blends cross-domain heat (`0.80` factor), and caps normalized inter-fan divergence at `12%` to prevent acoustic beat humming.
- **24-Hour Smart Schedule**: Weekday, weekend, and all-day rules with overnight wraparound support (e.g., `23:30 -> 08:00` silent night window), plus instant timed overrides (`1h`, `2h`, custom minutes).
- **Ambient & Synergy Compensation**: Compensates for warm intake air (`TA0P` above 22°C baseline), boosts cooling during simultaneous CPU + GPU loads, applies asymmetric EWMA (`alphaUp` / `alphaDown`) + slew-rate limiting, and automatically recovers cleanly from sleep/wake or unexpected external `F*md = 0` resets.
- **Fail-Safe Dead-Man Watchdog (`build=r4`)**: Graceful quit restores Apple automatic fan control immediately via `AUTO ALL`. If `Vane.app` crashes, hangs, or is killed (`SIGKILL`), the root helper (`OK VANE_HELPER 2 build=r4`) requires a `HEARTBEAT` every 15 seconds and restores Apple automatic control within **`~30–32s`** (`> 30s` expiry checked on the helper's `1s–2s` poll loop). `Vane.app` checks `PING` (`version == 2`, `build=r4`) and flags `upgrade_recommended` if an older helper daemon is installed.

---

## CLI Usage (`vanectl`)

`vanectl` is embedded inside `Vane.app/Contents/MacOS/vanectl` (and built at `.build/release/vanectl`).

```bash
# Live thermal & control status (add --json for machine-readable output)
vanectl status
vanectl status --json

# Read all fused domains & raw AppleSMC/IOHID sensors
vanectl sensors
vanectl sensors --json

# Inspect hardware fan bounds, actual/target RPM, and control mode
vanectl fans [--json]

# List available profiles for the active Mac topology
vanectl profiles

# Set a temporary timed profile or fixed RPM override (optional duration in minutes)
vanectl override performance 60
vanectl override fixed:2400 30

# Clear any temporary override and resume Vane's 24h Smart Schedule
vanectl resume

# Hand control back to Apple's native automatic fan controller
vanectl auto

# Inspect the active 24-hour schedule rules
vanectl schedule

# Run live hardware sampling timing & footprint benchmark
vanectl benchmark
```

---

## Build & Install

### Requirements & Code Signing Note
- macOS 13.0 (Ventura) or later (Apple Silicon & Intel; prebuilt GitHub Releases are published as separate `arm64` and `x86_64` (Intel, experimental) builds plus a combined `universal` (`arm64 + x86_64`) bundle, and the embedded privileged helper `com.lilongsky.vane.smc-helper` is always compiled universal `arm64 + x86_64`).
- Swift 5.9+ package compatibility (`Package.swift`); **Xcode 16+ / Swift 6.0+ toolchain** is required to run the `Swift Testing` (`import Testing`) test suite via `swift test`.
- **Gatekeeper / Ad-Hoc Signing**: Source-built and CI-built `Vane.app` bundles use ad-hoc signing (`codesign --sign -`) without a paid Apple Developer ID notarization ticket, so `spctl --assess` reports an unnotarized / ad-hoc binary. Keep macOS Gatekeeper enabled: build from source locally or explicitly allow your built copy in **System Settings → Privacy & Security** (notarized `SMAppService` + XPC is the target path for Developer-ID distribution).

### Build & Test from Source
```bash
git clone https://github.com/lilongsky/vane.git
cd vane

# Run release build and full unit + multi-topology simulation test suite
swift build -c release
swift test

# Package Vane.app (defaults to host arch; pass --arch arm64, x86_64, or universal)
chmod +x scripts/build_app.sh
./scripts/build_app.sh --arch universal
```

### Install Privileged Helper (Optional — Required for Fan Speed Control)
Without the helper, Vane runs safely in read-only telemetry mode. To enable fan speed control:
```bash
chmod +x scripts/install_helper.sh
./scripts/install_helper.sh
```
You can also install, uninstall, or restore Apple Automatic Mode directly from the **Menu Bar Popover** banner or inside **Vane Console → Dashboard** (`Install Helper` / `Uninstall` / `Restore Apple Auto`).

To completely uninstall the privileged helper and restore Apple automatic fan control:
```bash
chmod +x scripts/uninstall_helper.sh
./scripts/uninstall_helper.sh
```

---

## License & Commercial Use

- **License**: Copyright © 2026 Changtian Li ([@lilongsky](https://github.com/lilongsky)). **Source-available** under the **[PolyForm Noncommercial License 1.0.0](LICENSE)** (`https://polyformproject.org/licenses/noncommercial/1.0.0`), which is the sole binding license text.
- **100% Free** for personal, academic, educational, research, and non-commercial use.
- **Commercial / Enterprise / OEM Use**: Requires a separate commercial license. See [COMMERCIAL-LICENSE.md](COMMERCIAL-LICENSE.md) for details and contact information.

## Acknowledgments

Vane is a 100% clean-room implementation. We gratefully acknowledge **Macs Fan Control** (CrystalIDEA), **Stats** (`exelban/stats`), **smcFanControl** (`hholtmann/smcFanControl`), and **Asahi Linux** for inspiring our Apple Silicon thermal research and documenting AppleSMC conventions. Read the full details in [ACKNOWLEDGMENTS.md](ACKNOWLEDGMENTS.md).
