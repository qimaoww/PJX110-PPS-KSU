# PJX110-PPS-KSU

[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-red.svg)](LICENSE)

一加 Ace 3 Pro（**PJX110 / corvette**）专属 KernelSU 模块，全面适配 **ColorOS 15 / 16 / 17 全部 21 个官方固件**（`15.0.0.401`–`15.0.0.861`、`16.0.1.301`–`16.0.5.1301`、`17.0.1.200`）。支持 **动态模式 PPS 快充与三档充电加速**、**电池解容**、**UFCS 控制**、**DTBO 模式**、**OnePPS KSU 联动** 与 **KernelSU 在线自动更新**。

> `PJX110_16.0.2.400` 已完整实机验证，其余 20 个版本均已完成驱动偏移、符号 CRC 与 kCFI 静态校验；未适配版本自动 fail-closed 拒绝加载。

## 核心功能

### 1. 动态模式与充电加速（推荐）
- **免重启热切 `原厂 / 33W / 55W`**：单一通用 GKI 6.1 模块 `ko/pjx110_pps_runtime.ko` 配合 21 固件偏移表（`ko/zeroflash_profiles.tsv`），在内存中挂载原厂 PPS 驱动链并按指纹校验，不写任何分区，重启即恢复原厂。
- **三档充电加速**（仅作用于 PPS，完整保留 44°C+ 高温、接口过温、过流、低温冷充与 `4.585V` 硬件兜底）：
  - **关闭 (`0`)**：系统默认策略。
  - **均衡加速 (`1`)**：解除 `COOL_DOWN` 与亮屏 `LED_ON_VOTER`（`-500 mA`）限流，启用冰川电池 12 阶安全 CC-CV 曲线（`4.565V / 4.560V`），保留 `LIMIT_FCL_VOTER` 与 41°C 原厂温控。
  - **极速 (`2`)**：在均衡基础上拦截 `LIMIT_FCL_VOTER` 提前限流，切至满血 12 阶曲线缩短末段拖尾，并将 41–43°C 降流平滑调整为 `4.5A / 4A / 3A`。
- **开机自启与防砖熔断**：加载前写入持久 pending 标记、成功后清除；异常中断下次开机自动熔断关闭自启。与 DTBO 模式互斥。

### 2. 电池解容
- 内置零结构体偏移通用 GKI 6.1 解容驱动 `ko/oplus_batt_unlock.ko`（SHA-256 与 kCFI 硬校验），通过原厂投票器实时控制电池解容参数，不修改系统分区。
- 支持 **原厂 / 标准 / 自定义** 三档切换：
  - **标准挡位**：`GAUGE_TERM_VOLTAGE = 2850 mV`、`GAUGE_SHUTDOWN_VOLTAGE = 2800 mV`、`FV_MAX = 4520 mV`，`FV_MIN` 自动跟随上限并保留硬件 `OVER_FV_VOTER` 过压保护。
  - **自定义**：5 项参数独立配置（截止电压、关机电压、浮充上限、浮充下限、`dec_delta`）。
- 同步支持 **开机自动保持**（独立防砖熔断哨兵）、**解除 3% 预留电量**（`reserve_soc`）与 **重置深放计数**（`deep_dischg_counts`），所有挡位与敏感开关均带二次确认。

### 3. UFCS 控制
- 支持即刻开关「关闭 UFCS」（不写分区）与「重启后保持关闭」，实时回显驱动实际生效状态。

### 4. DTBO 模式（可选持久化）
- **全分区模式**：覆盖全部 21 个官方固件。模块包不再内置 72 MiB 镜像，点击启用时按当前 DTBO SHA-256 从 [`dtbo-images`](https://github.com/qimaoww/PJX110-PPS-KSU/releases/tag/dtbo-images) 按需下载对应固件镜像（约 1 MB，直连优先、失败自动回退公共镜像），强制校验三档 SHA-256 与 AVB 后持久缓存至 `/data/adb/PJX110_PPS_KSU/images/`。
- **补丁模式**：全程离线检测原厂 DTBO、驱动与 AVB，校验通过后按需生成镜像（未实机验证）。
- 仅读写当前活动槽 `dtbo_a/b`，保留完整 AVB footer 与 VBMeta，写入前后全量哈希回读校验；两种模式互斥，切换前须先恢复原厂。

### 5. KSU 联动、内置 WebUI 与在线更新
- **OnePPS KSU 联动**：内置静态零依赖 ARM64 守护进程 `bin/onepps_ctld`（`@onepps_ctl`、`SO_PEERCRED` 校验与 18 项白名单），推荐搭配 [OnePPS](https://github.com/qimaoww/OnePPS/releases) `v1.3.1+` 统一控制动态 PPS、加速、UFCS、电池解容与 DTBO。
- **内置 WebUI**：不装 APP 也可在 KernelSU 管理器直接打开模块页面完成全部操作。
- **KernelSU 在线更新**：已配置官方 `updateJson`，后续版本可直接在 KernelSU 管理器内检测并更新。

## 安装与使用

1. 保持 Bootloader 解锁；若计划使用 DTBO 模式，建议先备份当前原厂 DTBO 至电脑。
2. 从 [Releases](https://github.com/qimaoww/PJX110-PPS-KSU/releases) 下载模块 ZIP（勿刷源码 ZIP），在 KernelSU 管理器刷入并重启。
3. 安装 [OnePPS](https://github.com/qimaoww/OnePPS/releases) 或打开模块 WebUI，拔掉充电线后即可切换动态 PPS、充电加速与电池解容。
4. OTA 升级到其他受支持固件后，动态模式自动按新驱动匹配；全分区 DTBO 重新点击即可按需拉取新固件镜像。

> 55W 需支持 5A PPS 的充电器与线材；实际功率受电量、温度与充电器规格限制。

## 安全与恢复

- 卸载模块前若已写入 DTBO 33W/55W，请先恢复原厂 DTBO 并重启后再卸载。
- 如遇 DTBO 启动异常，禁用模块不会撤销已刷分区，请按 [恢复指南](RECOVERY.md) 使用 `/data/adb/PJX110_PPS_KSU/rescue/` 救援备份或 fastboot 恢复。

## 文档与许可协议

- 文档：[支持固件与 SHA-256](FIRMWARES.md) · [恢复指南](RECOVERY.md) · [第三方声明](THIRD_PARTY_NOTICES.md)
- **用户态部分**（WebUI、Shell 脚本、`onepps_ctld` 守护进程、偏移表、构建与测试脚本、文档）：**[MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)**（`LicenseRef-MITNC-1.0`）。
- **Linux 内核模块**（`src/zeroflash/`、`ko/pjx110_pps_runtime.ko`、`src/batt_unlock/`、`ko/oplus_batt_unlock.ko`）：因对接 `EXPORT_SYMBOL_GPL` 接口，单独适用 **[GPL-2.0-only](LICENSES/GPL-2.0-only.txt)**。
