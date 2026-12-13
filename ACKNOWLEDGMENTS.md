# Acknowledgments / 致谢

Vane is a **100% clean-room native Swift & C implementation** written from scratch. While Vane shares zero source code or binary artifacts with any existing fan-control application, its engineering decisions and Apple Silicon thermal modeling were deeply informed by the Mac hardware and open-source community. We sincerely thank the following projects and contributors:

---

## 1. Macs Fan Control (CrystalIDEA)

- **Role in Vane's Journey**: Macs Fan Control served as our initial thermal testbed on Apple Silicon hardware (specifically our `Mac18,5` desktop testbed). Observing how traditional desktop average-sensor rules behaved during transient Apple Silicon P-core bursts, GPU+CPU combined workloads, and overnight quiet-hour transitions revealed the exact pain points Vane was built to solve:
  - Why single average sensors miss rapid 90°C Apple Silicon single-core bursts (motivating Vane's 3-second sliding `dT/dt` derivative feedforward and hotspot-first fusion).
  - Why static curves without thermal-soak awareness or 5°C hysteresis chatter around thresholds (motivating Vane's 90s `TVS0` soak estimator and latched safety hysteresis).
  - Why a 24-hour weekday/weekend schedule and native ultra-low-RSS AppKit architecture (`< 30 MB` target) matter for an always-on menu-bar daemon.
- **Clean-Room Statement**: Vane contains **zero** source code, reverse-engineered logic, or binary blobs from Macs Fan Control. All SMC access, control algorithms, helper IPC, and Swift/AppKit UI in Vane were designed and implemented independently from scratch.

---

## 2. Stats (`exelban/stats`, MIT License)

- **Repository**: [https://github.com/exelban/stats](https://github.com/exelban/stats)
- **Contributions Referenced**: An invaluable MIT-licensed community reference for modern Swift macOS menu-bar telemetry architecture, AppleSMC sensor key conventions on Apple Silicon (`Tp*`, `Te*`, `Tg*`, `TV*`), and `IOHIDEventSystemClient` / `IOHIDServiceClient` fallback patterns when specific SMC keys are absent or differently mapped across Mac generations.

---

## 3. smcFanControl (`hholtmann/smcFanControl`, GPL)

- **Repository**: [https://github.com/hholtmann/smcFanControl](https://github.com/hholtmann/smcFanControl)
- **Contributions Referenced**: Pioneering GPL-licensed macOS SMC documentation establishing the foundational AppleSMC fan key contract used across generations of Macs:
  - `FNum` (fan count)
  - `F*Mn` / `F*Mx` (hardware minimum and maximum RPM bounds)
  - `F*Ac` / `F*Tg` (actual and target RPM)
  - `FS! ` (legacy fan manual mode bitmask, complemented on Apple Silicon by per-fan `F*md` / `F*Md` keys)

---

## 4. Asahi Linux (AppleSMC & Apple Silicon Thermal Documentation)

- **Project**: [https://asahilinux.org](https://asahilinux.org)
- **Contributions Referenced**: Deep hardware documentation and community research into Apple Silicon SMC numeric types (`flt ` IEEE-754 float alongside legacy `sp78` / `fpe2` / `ui8 ` / `ui16`), Apple Silicon thermal sensor taxonomy across CPU performance/efficiency clusters, GPU, PMU, NAND/SSD, chassis skin (`TVS0`), and intake (`TA0P`) domains.

---

*Note: References above acknowledge community documentation and architectural inspiration; Vane itself is source-available under the [PolyForm Noncommercial License 1.0.0](LICENSE).*
