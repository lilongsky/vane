# Vane（风标 · `v0.9.0-beta.1`）

**净室（Clean-Room）原生 Swift & C 编写的 Apple Silicon / Intel Mac 智能温控与风扇管理软件**

[English](README.md) | 简体中文

[![macOS CI](https://github.com/lilongsky/vane/actions/workflows/ci.yml/badge.svg)](https://github.com/lilongsky/vane/actions/workflows/ci.yml)
[![License: PolyForm Noncommercial 1.0.0](https://img.shields.io/badge/License-PolyForm%20Noncommercial%201.0.0-blue.svg)](LICENSE)
[![Source-Available](https://img.shields.io/badge/Source--Available-个人与非商业免费-2ea44f.svg)](COMMERCIAL-LICENSE.md)
[![Platform: macOS 13+](https://img.shields.io/badge/macOS-13%2B%20(Apple%20Silicon%20%26%20Intel)-lightgrey.svg)](Package.swift)

**Vane**（`v0.9.0-beta.1`）是一款从零净室重写、**源码可见（Source-Available）** 的超轻量 macOS 原生温控工具，基于 **Swift、AppKit、CoreGraphics 与 C** 打造。针对 Apple Silicon 芯片瞬时单核爆发功耗高、热惯性短的特点重新设计控制引擎（同时提供实验性 Intel Mac 支持），提供符合 Apple HIG 规范的原生明暗双色界面、覆盖 5 大 Mac 散热拓扑的智能调度，以及带 30 秒看门狗的独立极简提权 Helper（`build=r4`）。

---

## 资源占用与实测对比（vs. Macs Fan Control）

以下真机数据均在 **`Mac18,5`**（Apple M6，12 核，80 个 AppleSMC 传感器，单风扇）搭配原有常驻 `v1` root Helper 实机测得；随包编译的 `r4` Helper 自检（`--selftest`）与 `swift test` 仿真测试分开列明：

| 组件 / 指标 | Vane（实测） | Macs Fan Control（同机实测基准） | 说明 / 优势 |
| :--- | :---: | :---: | :--- |
| **`Vane.app` 菜单栏常驻内存** | **`14–15 MB` `phys_footprint`**（`~80–82 MB` `RSS`*） | `~35 MB` 闲置 `RSS` / `~146 MB` 活跃 `RSS` | 控制台关闭即销毁 (`windowWillClose -> nil`)；`vanectl`：`1.97–1.98 MB` `phys_footprint` / `6.41–6.44 MB` `RSS` |
| **`Vane.app` CPU 与采样耗时** | **`0.0–0.1%` `ps %CPU`**（单核 `~0.80–0.83%` / 整机 `~0.07%`），80 键平均 **`10.13–10.79 ms`** | — | 初始化阶段缓存 SMC 键元信息（`CSMCKit`）以尽量减少每秒轮询分配 |
| **`Vane.app` 安装包体积** | **`2.09 MB`**（`2,085,449 B` / 磁盘占用 `2,064 KB`，压缩后 `~1.01 MB`，本机架构） | `~53 MB`（`54,636 KB`） | **磁盘体积缩小 `~96%`**（纯原生 AppKit + CoreGraphics 图标，内嵌 `vanectl` 与通用 `r4` Helper） |
| **提权 Helper (`vane-smc-helper`)** | **随包 `r4`**：`131 KB`（`134,224 B`）通用二进制 `arm64 + x86_64`，`--selftest` 通过<br/>**常驻 `v1` 进程**：`~5.2 MB` `RSS`，`0.0%` CPU | — | 单文件可审计极简 C LaunchDaemon (`com.lilongsky.vane.smc-helper`)；`r4` 新增 `Ftst`/mode `-1` 加固与 C `--selftest` Intel `FS! `/`fpe2` 自检，待 `Mac18,5` 人工监督升级 |
| **单元测试与多拓扑仿真** | **`48/48` 全部通过**（`0.123s`） | — | Swift Testing 覆盖 5 大 Mac 拓扑（`SMCHardwareProvider` / `ThermalEngine`）；`Mac18,5` 已真机验证 |

> \* **内存指标透明说明**：在 macOS 上，`phys_footprint`（即 `footprint` 与“活动监视器”中的**内存**列，`Vane` 为 `14 MB`）反映进程真实独占物理/压缩内存；而 `ps RSS`（`80,976–81,728 KB`，`vanectl benchmark` 读数 `79.72 MB`）会将 AppKit、`CoreGlyphs.bundle`、dyld 等只读系统共享库映射一并计入。Macs Fan Control 的同机对比基线（闲置 `36,080 KB` `RSS`、活跃 `~146 MB` `RSS`）由 `ps RSS` 测得。
>
> **为什么 Vane 如此省资源**：`ConsoleWindowController` 与 CoreGraphics 曲线/实时图画布仅在用户打开控制台时按需懒加载，关闭窗口（`windowWillClose`）立即销毁控制器与定时器；后台 1 Hz 采样层 [`Sources/CSMCKit`](Sources/CSMCKit)（基于 `IOKit` 只读 AppleSMC + `IOHIDEventSystemClient` / `IOHIDServiceClient` 温感回退 + `IOPowerSources`）在初始化阶段缓存全部键元信息，尽量减少每秒轮询的内存分配。

---

## 界面预览（浅色 Aqua / 深色 DarkAqua）

基于原生 AppKit 与 CoreGraphics 渲染的 2× Retina 高清浅色（Aqua）与深色（DarkAqua）界面预览：

| 界面视图 | 浅色模式 (Light) | 深色模式 (Dark) |
| :--- | :---: | :---: |
| **菜单栏弹出面板 (Popover)** | ![Popover Light](docs/images/popover-light.png) | ![Popover Dark](docs/images/popover-dark.png) |
| **控制台 · 概览 (Dashboard)** | ![Dashboard Light](docs/images/dashboard-light.png) | ![Dashboard Dark](docs/images/dashboard-dark.png) |
| **控制台 · 曲线与档位 (Curves)** | ![Curves Light](docs/images/curves-light.png) | ![Curves Dark](docs/images/curves-dark.png) |
| **控制台 · 24h 分时段日程** | ![Schedule Light](docs/images/schedule-light.png) | ![Schedule Dark](docs/images/schedule-dark.png) |
| **控制台 · 硬件、安全与系统** | ![Settings Light](docs/images/settings-light.png) | ![Settings Dark](docs/images/settings-dark.png) |

---

## 系统架构

Vane 将无特权的采集/UI/控制逻辑与极简的 root 风扇写入守护进程严格隔离：

```mermaid
flowchart LR
    subgraph UserSpace["用户态（无特权）"]
        App["VaneApp (AppKit LSUIElement)<br/>菜单栏 + 懒加载 4 页控制台"]
        CLI["vanectl (Swift CLI)<br/>status / sensors / override / benchmark"]
        Core["VaneCore (Swift)<br/>ThermalEngine · TopologyProfiles<br/>ControlLoopRunner (1 Hz) · ConfigStore"]
        CSMC["CSMCKit (零分配 C 桥接)<br/>AppleSMC 只读 + IOHID 回退 + IOPM"]
        Client["HelperClient (AF_UNIX)"]
    end

    subgraph RootDaemon["Root LaunchDaemon"]
        Helper["com.lilongsky.vane.smc-helper<br/>(vane_smc_helper.c)<br/>getpeereid UID 校验 · [F*Mn, F*Mx] 钳位 · 30s 看门狗"]
    end

    HW[("AppleSMC / IOKit<br/>风扇与温度传感器")]

    App --> Core
    CLI --> Core
    Core --> CSMC
    Core --> Client
    CSMC -->|只读 IOKit / IOHID| HW
    Client <-->|"/var/run/com.lilongsky.vane.helper.sock (0600)"| Helper
    Helper -->|白名单风扇写入| HW
```

---

## 5 大 Mac 散热拓扑自适应

Vane 自动读取 `hw.model`、`fanCount`、电池存在状态及 AppleSMC 键格式（`F*Mn`、`F*Mx`、`F*md`、`FS! `），自动分类至以下 5 类散热拓扑（并支持在设置中手动覆盖）。其中 **`Mac18,5`**（`compactSingleFanDesktop`）已完成真机闭环实测（夜间复用既有 `v1` root Helper，`r4` 待人工监督升级验证）；其余 4 类拓扑已通过 `swift test`（`SMCHardwareProvider` / `ThermalEngine`）仿真测试，Intel `FS! ` / `fpe2` 键读写由 `com.lilongsky.vane.smc-helper --selftest` 及 `SMCHardwareProvider` / `ThermalEngine` 逻辑覆盖，均**尚未在对应真机上实测验证（实验性可选）**：

| 拓扑模式 (`MacTopology`) | 代表机型 | 控制策略 |
| :--- | :--- | :--- |
| **`fanlessPassive`** | MacBook Air (M1–M4+) | 纯被动热监控与散热余量（Headroom）评估，绝不发送风扇写入指令。 |
| **`compactSingleFanDesktop`** | Mac mini (M1–M6)、24" iMac | 热点优先融合（`TVDC`/`TVDG`/`TPDX`/`TH0x`），按真实 `[F0Mn, F0Mx]` 动态缩放白日均衡 / 夜间静音 / 性能档位。 |
| **`singleFanLaptop`** | MacBook Pro 13"/14"（单风扇） | 支持 `0-RPM` 停转静音滞回、AC 插电与电池模式降噪偏置、电池及掌托温度上限保护。 |
| **`dualFanAsymmetricLaptop`** | MacBook Pro 14"/16" Pro/Max 及双风扇 Intel | 左右独立风道曲线（`CPU+PMU` vs `GPU+SSD`）、`0.80` 均热板交叉耦合，以及 `12%` 归一化差速钳位防止声学拍频嗡鸣。 |
| **`multiFanWorkstation`** | Mac Studio、iMac Pro、Mac Pro | 高热容平滑滤波、连续静音桌面基线、多鼓风机归一化协同控制。 |

---

## 核心温控特性

- **3 秒 `dT/dt` 温升微分前馈**：过滤 1 秒级无意义毛刺，同时在 90°C 单核持续爆发时于 **< 2 秒**内提前拉升转速。
- **90 秒热饱和（Thermal Soak）估算**：结合 `TVS0` 机身表面温度与持续负载时长，提前应对长时间渲染、编译导致的整机蓄热。
- **5°C 安全超限滞回保护**：CPU、GPU、PMU、电池或掌托触发安全阈值时立即强冷保护，必须回落至阈值下方 **`5.0°C`** 才允许退出，彻底消除临界点转速反复横跳。
- **笔记本 0-RPM 启停滞回**：针对支持停转（`supportsZeroRPM`）的 MacBook，低于启动阈值保持绝对静音 `0 RPM`，越过阈值平稳跃升至机械最低转速，回落后保持 `>= 10s` 冷却再停转。
- **双风扇声学拍频抑制**：即使两把风扇硬件上限不同（`F0Mx != F1Mx`），仍按 `[minRPM, maxRPM]` 归一化并限制两侧相对转速差不超过 `12%`。
- **24 小时智能分时段日程**：支持工作日/周末独立规则与跨夜时段（如 `23:30 -> 08:00` 夜间静音），并支持一键定时临时覆盖（1 小时 / 2 小时 / 自定义分钟）。
- **进风室温补偿、休眠唤醒与异常自愈**：根据 `TA0P` 进风温度自动补偿，CPU+GPU 并发时激活联合协同加成，配备非对称 EWMA 平滑与加减速斜率限制；休眠唤醒或系统/外部意外重置 `F*md=0` 时自动清空滤波器并重同步 SMC。
- **30 秒死人开关看门狗 (`build=r4`)**：正常退出 `Vane.app` 时立即通过 `AUTO ALL` 交还苹果系统自动温控；若主控发生崩溃、卡死或被强杀（`SIGKILL`），提权 Helper（`OK VANE_HELPER 2 build=r4`）会在未收到 15 秒周期 `HEARTBEAT`、超过 30 秒超时后的 **`~30–32 秒`**内（按 `1–2 秒` 轮询周期检查）自动恢复苹果原生自动温控。`Vane.app` 会校验 `PING` 中的 `version == 2` 与 `build=r4` 标记，若检测到旧版 Helper 会提示升级。

---

## 命令行工具 (`vanectl`)

`vanectl` 内置于 `Vane.app/Contents/MacOS/vanectl`（源码构建位于 `.build/release/vanectl`）。

```bash
# 查看实时温控状态与决策拆解（支持 --json）
vanectl status
vanectl status --json

# 查看分域融合温度及原始 AppleSMC / IOHID 传感器读数
vanectl sensors [--json]

# 查看各风扇硬件上下限、实时/目标转速与控制模式
vanectl fans [--json]

# 列出当前 Mac 拓扑下的所有档位
vanectl profiles

# 临时切换档位或锁定固定转速（可选有效期分钟数）
vanectl override performance 60
vanectl override fixed:2400 30

# 清除临时覆盖，恢复 Vane 24 小时智能日程控制
vanectl resume

# 将风扇交还苹果系统原生自动温控
vanectl auto

# 查看 24 小时分时段日程规则
vanectl schedule

# 运行实时传感器采样耗时与内存占用基准测试
vanectl benchmark
```

---

## 编译与安装

### 环境要求与签名说明
- macOS 13.0 (Ventura) 或更高版本（支持 Apple Silicon 与 Intel；GitHub Releases 同时提供独立的 `arm64`、`x86_64`（Intel，实验性）以及二合一 `universal`（`arm64 + x86_64`）压缩包，所有包内嵌的提权 Helper `com.lilongsky.vane.smc-helper` 均为 `arm64 + x86_64` 通用二进制）
- `Package.swift` 保持 Swift 5.9+ 兼容；运行基于 `Swift Testing`（`import Testing`）的 `swift test` 需 **Xcode 16+ / Swift 6.0+ 工具链**
- **Gatekeeper 与临时签名（Ad-Hoc Signing）说明**：从源码或 CI 构建的 `Vane.app` 使用本地临时签名（`codesign --sign -`），不含付费 Apple Developer ID 公证票据，因此 `spctl --assess` 会提示未公证的临时签名应用。请勿全局关闭 Gatekeeper：建议在本机从源码编译使用，或在 **系统设置 → 隐私与安全性** 中针对您自己构建的应用单独放行（若未来进行 Developer ID 公证分发，将迁移至 `SMAppService` + XPC 架构）。

### 从源码构建与测试
```bash
git clone https://github.com/lilongsky/vane.git
cd vane

# 发布模式编译并运行全套单元测试与多拓扑仿真测试
swift build -c release
swift test

# 打包 Vane.app（默认按本机架构构建；支持传入 --arch arm64 | x86_64 | universal）
chmod +x scripts/build_app.sh
./scripts/build_app.sh --arch universal
```

### 安装与卸载提权 Helper
未安装 Helper 时，Vane 将以安全的只读监控模式运行。执行以下命令即可启用风扇调速：
```bash
chmod +x scripts/install_helper.sh
./scripts/install_helper.sh
```
也可以直接在 **菜单栏弹出面板** 提示条或 **Vane 控制台 → 概览** 页面中点击 `安装 Helper` / `卸载 Helper` / `恢复苹果自动`。

如需彻底卸载提权 Helper 并恢复系统默认风扇控制：
```bash
chmod +x scripts/uninstall_helper.sh
./scripts/uninstall_helper.sh
```

---

## 授权协议与商业授权

- **授权协议**：Copyright © 2026 Changtian Li ([@lilongsky](https://github.com/lilongsky))，采用 **源码可见（Source-Available）** 模式，依据 **[PolyForm Noncommercial License 1.0.0](LICENSE)**（`https://polyformproject.org/licenses/noncommercial/1.0.0`）发布，具法律约束力的条款以英文 [`LICENSE`](LICENSE) 原文为准。
- **个人、学术、教学与非商业用途 100% 免费**。
- **商业用途 / 企业部署 / OEM 预装**：需另行获取商业授权。详情与联系方式请参阅 [COMMERCIAL-LICENSE.md](COMMERCIAL-LICENSE.md)。

## 致谢

Vane 为 100% 净室独立实现。由衷感谢 **Macs Fan Control**（CrystalIDEA）、**Stats**（`exelban/stats`）、**smcFanControl**（`hholtmann/smcFanControl`）以及 **Asahi Linux** 对 Apple Silicon 温控研究与 AppleSMC 规范文档的贡献。完整致谢内容请参阅 [ACKNOWLEDGMENTS.md](ACKNOWLEDGMENTS.md)。
