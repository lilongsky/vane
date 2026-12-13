# Commercial Licensing & Clean-Room Architecture / 商业授权与净室架构说明

> **Notice**: This document is an informational summary only. The binding license terms for Vane are solely those in [`LICENSE`](LICENSE) (**PolyForm Noncommercial License 1.0.0**), which controls over any summary or examples below.
>
> **提示**：本文档仅作说明性摘要；具有法律约束力的授权条款以 [`LICENSE`](LICENSE)（**PolyForm Noncommercial License 1.0.0**）正文为准。

---

## English

### Source-Available · Free for Personal & Non-Commercial Use
**Vane** is **source-available** and **100% free for personal, academic, educational, research, and other non-commercial uses** under the **[PolyForm Noncommercial License 1.0.0](LICENSE)** (`https://polyformproject.org/licenses/noncommercial/1.0.0`).

Under the PolyForm Noncommercial License 1.0.0, you are permitted to:
- Download, build, run, and modify Vane on your personal Macs for non-commercial purposes.
- Use Vane in educational institutions, academic laboratories, public research organizations, and qualifying non-profit or government institutions as specified in [`LICENSE`](LICENSE).
- Study, fork, and distribute non-commercial modifications provided you retain all required notices and a copy of [`LICENSE`](LICENSE).

### When a Commercial License Is Required
A separate **Commercial License** from the copyright holder is required if you or your organization intend to use Vane for commercial purposes, including:
- Bundling, pre-installing, or redistributing Vane (or a derivative work) with commercial hardware, OEM images, or commercial software suites.
- Deploying Vane across a commercial enterprise, managed IT fleet, render farm, commercial Mac mini CI cluster, or paid hosting/cloud infrastructure.
- Integrating Vane's `CSMCKit`, `VaneCore`, or `vane_smc_helper` components into a commercial product or paid service.

### How to Obtain a Commercial License
Please contact the author, **Changtian Li (@lilongsky)**:
- **GitHub**: [https://github.com/lilongsky](https://github.com/lilongsky)
- **Licensing Inquiries**: Open an issue in the repository labeled `[Commercial License]` or reach out directly via GitHub profile contact channels.

---

### Clean-Room Implementation & Independent Privileged Helper
1. **100% Clean-Room Codebase**: Vane is written entirely from scratch in native Swift and C using Apple's `IOKit`, `CoreFoundation`, `AppKit`, and `IOPowerSources` frameworks alongside `IOHIDEventSystemClient` / `IOHIDServiceClient` thermal sensor fallback and community-documented AppleSMC key conventions. Vane contains **zero** source code, binaries, or proprietary assets from any commercial or third-party closed-source fan-control software.
2. **Independent Privileged Helper Architecture**:
   - All thermal sensor telemetry reads (`Sources/CSMCKit/csmc.c`) run **unprivileged** in user space via `AppleSMC` read-only keys and `IOHID` fallback.
   - Only fan mode/RPM writes are isolated inside a minimal, auditable C daemon ([`Sources/Helper/vane_smc_helper.c`](Sources/Helper/vane_smc_helper.c), `com.lilongsky.vane.smc-helper`).
   - The helper communicates over a local `AF_UNIX` stream socket (`/var/run/com.lilongsky.vane.helper.sock`, mode `0600`), verifies every peer's UID via `getpeereid(2)`, strictly whitelists fan commands (`PING`, `INFO`, `SET`, `AUTO`, `HEARTBEAT`, `WATCHDOG`, protocol `v2 build=r4`), clamps every RPM write to the hardware's `[F*Mn, F*Mx]` bounds, restores Apple firmware control immediately on graceful quit, and enforces a **30-second dead-man watchdog** that restores Apple automatic control within `~30–32s` (`> 30s` expiry at `1s–2s` daemon poll) if the client crashes, hangs, or stops heartbeating.

---

## 简体中文

### 源码可见 · 个人与非商业用途完全免费
**Vane** 采用 **源码可见（Source-Available）** 模式，基于 **[PolyForm Noncommercial License 1.0.0](LICENSE)**（`https://polyformproject.org/licenses/noncommercial/1.0.0`）发布。对于**个人自用、学术研究、教学实验、公共科研机构及其他非商业用途**，Vane **100% 免费使用**。

在 PolyForm Noncommercial License 1.0.0 条款范围内，您可以：
- 在个人 Mac 设备上下载、编译、运行及修改 Vane 用于非商业用途。
- 在高校教学、科研实验室、公共研究机构、慈善及政府机构（以 [`LICENSE`](LICENSE) 英文原条款界定为准）中使用 Vane。
- 研究源码、派生非商业修改版本并传播，同时须完整保留版权声明与 [`LICENSE`](LICENSE) 协议文本。

### 何时需要商业授权
如果您或您的组织计划将 Vane（或其衍生作品、核心模块）用于商业用途，必须事先向版权人申请独立的**商业授权（Commercial License）**，典型场景包括：
- 商业硬件 OEM 预装、商业软件套装捆绑或商业再分发。
- 在商业公司办公设备集群、企业 IT 托管终端、渲染农场、商业 Mac mini CI 集群或付费云主机/算力租赁环境中部署。
- 将 `CSMCKit`、`VaneCore` 或 `vane_smc_helper` 集成至任何商业产品或付费 SaaS/技术服务中。

### 商业授权联系方式
请联系作者 **Changtian Li (@lilongsky)**：
- **GitHub 主页**：[https://github.com/lilongsky](https://github.com/lilongsky)
- **授权咨询**：请在项目仓库提交标题带有 `[Commercial License]` 的 Issue，或通过作者 GitHub 主页提供的联系方式直接联系。

---

### 净室实现与独立提权 Helper 架构说明
1. **100% 净室（Clean-Room）原创代码**：Vane 完全基于 Swift 与 C 语言从零编写，使用 Apple 系统的 `IOKit`、`CoreFoundation`、`AppKit`、`IOPowerSources` 框架以及 `IOHIDEventSystemClient` / `IOHIDServiceClient` 温感回退接口，并结合社区公开的 AppleSMC 键规范实现，**不包含任何第三方闭源或商业温控软件的源码、二进制片段或私有资产**。
2. **独立、最小权限的 Privileged Helper 架构**：
   - 所有传感器采样（`Sources/CSMCKit/csmc.c`）均在**普通用户态**无特权运行。
   - 仅将写入风扇模式与转速的操作隔离在单文件、可审计的极简 C 守护进程中（[`Sources/Helper/vane_smc_helper.c`](Sources/Helper/vane_smc_helper.c)，`com.lilongsky.vane.smc-helper`）。
   - 该 Helper 通过权限为 `0600` 的本地 UNIX 域套接字（`/var/run/com.lilongsky.vane.helper.sock`）通信，每次连接均通过 `getpeereid(2)` 校验对端 UID，仅允许白名单风扇指令（协议 `v2 build=r4`），所有写入转速强制钳位在硬件 `[F*Mn, F*Mx]` 安全区间内；主程序正常退出时立即恢复苹果自动温控，若主程序意外崩溃、卡死或停止心跳，内置的 **30 秒失联看门狗（Dead-man Watchdog）** 会在 **约 30–32 秒内**（超过 30 秒阈值且按 `1–2 秒` 轮询触发）自动将所有风扇交还苹果系统接管。
