# 一加 Ace 3 Pro PPS

[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-red.svg)](LICENSE)

适用于 **PJX110 / corvette** 的 KernelSU 模块。在 WebUI 查看实时充电信息，支持**动态模式（不写分区、免重启热切 0 / 33W / 55W + 充电加速）**与 **DTBO 配置**。

> **动态模式与充电加速已全面适配一加 Ace 3 Pro 全部 21 个 ColorOS 15 / 16 / 17 固件版本（`15.0.0.401`–`15.0.0.861`、`16.0.1.301`–`16.0.5.1301`、`17.0.1.200`）。其中 `PJX110_16.0.2.400` 已实机验证，其余 20 个版本已逐一提取并静态校验驱动偏移与 GKI ABI；未知驱动版本自动 fail-closed 拒绝加载。**

## 动态模式与充电加速（推荐）

- **不写分区、免重启热切：** 在内存中按需加载内核模块，完全不刷写 `dtbo` 或任何分区。拔掉充电线后即可免重启在 **原厂 / 33W / 55W** 之间即时切换；重启即 100% 还原原厂状态。
- **充电加速（三档免重启热切）：** 支持在 **关闭 (`0`) / 均衡加速 (`1`) / 极速 (`2`)** 之间即时切换：
  - **均衡加速 (`1`)**：亮屏使用 App 时同时解除 ColorOS `COOL_DOWN` 温控降流与驱动 `LED_ON_VOTER`（`-500 mA`），启用对齐一加 Ace 3 Pro 冰川电池（`silicon_1`）原厂安全电压包络的平滑 12 阶 CC-CV 曲线（常温 `4.565V` / 偏温 `4.560V`，满充上限 `4.570/4.575/4.585V`，末段 `1.5A → 1.2A → 1A` 电压温和收尾至 `4.555V/4.550V`），保留 `LIMIT_FCL_VOTER` 与 41°C 原厂温控。
  - **极速 (`2`)**：在均衡加速基础上进一步拦截 `LIMIT_FCL_VOTER` 提前 60 mV/20 mV 限流（5A 满速直抵 `4.565V`），切至独立的 12 阶满血曲线（`5A → 4.6A → 4.2A → … → 1.2A @ 4.565V/4.560V`，`1A @ 4.570V/4.565V` 退出以大幅缩短末段 2.8W FFC 拖尾，85–95% 高电量插充起步提升至 `4.2A`），并将 41–43°C 高温降流从 33W 沿用的 `3A/3A/2A` 平滑调整为 55W 比例的 `4.5A/4A/3A`。
  - 44°C+ 电池高温保护、接口过温（`BTB_TEMP_OVER_VOTER`）、过流（`IBAT_OVER_VOTER`）、低温冷充与 `4.585V` 硬件满充兜底在全部档位均完整保留。
- **开机自动应用与熔断保护：** 开启后在系统开机完成后自动应用所选档位与加速设置。加载前写入保护标记并在成功后清除；若某次加载未正常完成，下次开机自动熔断并关闭开机自启，防止循环重启。
- **全版本动态适配：** 单一通用内核模块配合 21 版本驱动校验表（`ko/zeroflash_profiles.tsv`），启动前严格核对 `/vendor_dlkm/lib/modules/oplus_chg_v2.ko` SHA256 与 Android 14 GKI 6.1 ABI，不匹配时拒绝写入任何内存。
- **与 DTBO 配置互斥：** 若当前已刷入 DTBO 模式的 33W/55W 镜像，请先恢复原厂 DTBO 并重启后再使用动态模式。

## 动态模式实现原理

一加 Ace 3 Pro 出厂的充电驱动 `oplus_chg_v2.ko` 本身完整保留了 `oplus_chg_adsp_pps`、`oplus_virtual_pps` 和 `oplus_pps` 三层 PPS 协议栈代码，只是原厂 DTBO 中没有声明对应的三个设备树节点，且协议仲裁器（`oplus_cpa`）与虚拟电荷泵（`oplus_virtual_cp`）默认未放行 PPS。动态模式通过一个轻量级内核模块 `ko/pjx110_pps_runtime.ko` 在运行时把原厂驱动里现成的 PPS 能力安全接通，整个过程不触碰任何块设备：

1. **单一通用 GKI 6.1 内核模块（跨 ColorOS 15 / 16 / 17 免重编）**
   - 一加 Ace 3 Pro 全部 21 个版本（`6.1.75` / `6.1.118` / `6.1.141` / `6.1.157`）共享冻结的 Android 14 GKI 6.1 核心导出表（17 个核心内核符号的 `__versions` CRC 全版本一致）。
   - `pjx110_pps_runtime.ko` 不直接静态导入会随版本改变 CRC 的 `oplus_chg_v2` 符号，而是通过 `kprobe` 取得 `kallsyms_lookup_name`，运行时动态解析 `devm_oplus_chg_ic_register`、`oplus_chg_adsp_pps_get_func`、`oplus_chg_adsp_pps_init`、`oplus_mms_get_by_name`、`find_votable`、`vote` 等符号，并在调用前逐一核对 **ARM64 kCFI 函数签名哈希**（全部 21 版本一致），任一不符立即中止。

2. **内存中动态补丁 FDT 与设备树挂载**
   - 全部 21 个固件的 55W PPS 节点属性完全一致，差异仅在于引用的 `phandle`。
   - 加载时，模块读取当前实时设备树中 `/soc/oplus,ufcs_virtual_cp` 与 `/soc/oplus,virtual_dpdm_switch` 的真实 `phandle`，并在 `devtree_lock` 保护下遍历实时设备树求出当前最大 `phandle`，自动分配 `max + 1`、`max + 2` 作为无冲突的新 `phandle`。
   - 将内嵌的 55W FDT 载荷拷贝至模块常驻内存，修补上述 4 处 `phandle` 引用后调用 `of_fdt_unflatten_tree()` 在内存中展开节点，逐项回读验证无误后，挂载到 `/soc/qcom,pmic_glink/qcom,battery_charger/oplus,adsp_pps`、`/soc/oplus,virtual_pps` 与 `/soc/oplus,pps_charge`。

3. **按序拉起原厂 PPS 驱动链**
   - 先交叉校验 `qcom,battery_charger` 设备私有数据与驱动全局指针 `g_bcdev` 一致，再调用原厂 `devm_oplus_chg_ic_register` 与 `oplus_chg_adsp_pps_init` 注册 ADSP PPS IC。
   - 随后通过 `of_platform_device_create` 依次创建 `oplus,virtual_pps` 与 `oplus,pps_charge` 平台设备，由原厂 `oplus_chg_v2.ko` 自动完成 probe 与 votable 初始化。

4. **多版本偏移表校验与免重启热切换（0 / 33W / 55W）**
   - 控制器脚本 `bin/zeroflash_control.sh` 在加载前校验 `.ko` 与 `ko/zeroflash_profiles.tsv` 自身 SHA256，再计算设备 `/vendor_dlkm/lib/modules/oplus_chg_v2.ko` 的 SHA256，匹配对应固件的结构体偏移（自动兼容 ColorOS 15 的 12 字节 CPA 槽位 / 无锁 Virtual CP，以及 ColorOS 16/17 的 16 字节 CPA 槽位 / `0xc0` 互斥锁）。
   - 模块在写入任何结构体前先执行多点内存指纹检查（如原厂 `default=0x1b`、`supported=0x3b`、5 协议槽位完整且槽位 5 为空、Virtual CP 初始上限为 `3000 mA`），并确认当前未处于快充状态（否则返回 `-EBUSY` 拒绝切换）。
   - 激活后通过 `/sys/module/pjx110_pps_runtime/parameters/{profile,pps_first,boost}` 实现免重启热切：
     - **33W / 55W**：按所选档位更新 CPA 优先级表（`33000 mW` 或 `55000 mW`）、Virtual CP 输入电流上限（`3000 mA` 或 `5000 mA`），并通过原生 `PPS_CURR`（`MAX_VOTER`）与 `PPS_DISABLE`（`USER_VOTER`）生效。
     - **原厂 (`0`)**：将 CPA 表与掩码按加载前快照逐字还原、Virtual CP 恢复 `3000 mA`，并投 `PPS_DISABLE=1` 热停用 PPS。

5. **充电加速原理与安全边界**
   - **亮屏不降流与投票过滤**：向原厂 `COOL_DOWN`（Min votable）投 `PPS_BOOST_VOTER = 0`（对应 `15000 mA` 不限流档），并通过原厂 `votable_add_check_func()` 为 `PPS_CURR` 注册 kCFI 签名校验通过的回调滤波器：`boost=1` 时拦截 `LED_ON_VOTER` 亮屏 `-500 mA` 限流；`boost=2`（极速）时额外拦截 `LIMIT_FCL_VOTER` 的近满充提前 60 mV/20 mV 预降流并按指纹校验将 41–43°C 高温降流表平滑为 `4500/4000/3000 mA`。关闭加速或切回原厂时自动全部还原。
   - **双策略 12 阶 `silicon_1` CC-CV 曲线免重启热切**：一加 Ace 3 Pro 全系 21 个版本均采用 6100 mAh `silicon_1` 冰川电池（原厂 UFCS / SuperVOOC 安全满充包络为常温 `4565 mV` / 偏温 `4560 mV`，截止 `4570/4575/4585 mV`）。模块内嵌 `pps_charge_oplus_strategy`（`boost=1` 均衡加速，末段电压温和收尾至 `4555/4550 mV`）与 `pps_charge_turbo_strategy`（`boost=2` 极速，通过原厂 `oplus_chg_strategy_alloc_by_node` 经 kCFI 校验动态分配，末段 `4570/4565 mV` 退出并缩短 2.8W FFC 拖尾），并同步对齐 20–43°C `lcf_strategy`；热切时仅更新 `third_strategy` 指针与满充阈值（`4570/4575/4585 mV`），关闭加速或切回原厂时完整还原原指针与原电压。
   - **硬件安全边界 100% 保留**：44°C+ 高温（`warm` 曲线）、低温冷充（`little_cold` / `cool`）、接口过温（`BTB_TEMP_OVER_VOTER`）、过流保护（`IBAT_OVER_VOTER`）、`4585 mV` 硬件满充上限与 `STEP_VOTER` 均完整生效。

6. **钉驻内存与开机熔断**
   - 由于内核 `CONFIG_OF_DYNAMIC=n` 且原厂 `oplus_pps_remove` 存在卸载风险，激活成功后模块通过 `__module_get` 自钉在内存中直到关机重启，不执行危险的运行期 `rmmod` 拆卸；因为从未改动任何分区，重启即干净回到原厂。
   - 启用「开机自动应用」时，每次 `insmod` 前先持久化写入 `zeroflash.pending`，待模块完成自检并确认 `status=2` 后再删除；若某次加载中途异常中断，下次开机 `service.sh` 检测到残留标记即自动写入 `zeroflash.fuse` 并关闭自启，避免无限重启。

## 使用

1. Bootloader 必须保持真实解锁，先准备当前固件原厂 DTBO 的电脑副本。
2. 在 KernelSU 安装模块 ZIP 并重启，打开模块 WebUI。不要刷入 GitHub 的源码 ZIP。
3. 原厂 DTBO（已适配的全部 21 个 ColorOS 15/16/17 版本）可直接在「动态模式」卡片免重启切换 33W/55W 及「充电加速」；如需持久化分区方式或遇到未收录驱动版本，可在下方「DTBO 配置」卡片先选管理模式并确认，校验通过后选 33W 或 55W 并重启。

55W 需要支持对应 5A PPS 档位的充电器与线材。档位不是实时功率，实际充电受电量、温度及充电设备限制。

## UFCS 控制

在 WebUI 打开“关闭 UFCS”即刻生效，不刷写分区；关闭此开关则恢复系统默认。勾选“重启后保持关闭”可保存设置，开机后自动应用。页面显示接口的实际状态。

UFCS 关闭已在 400 设备上确认生效；其他固件和重启自动应用待验证。关闭后不保证使用 PPS，可能降低充电速度。**补丁模式仍未实机验证。**

## DTBO 配置的两种模式

- **全分区：** 使用官方完整镜像集（覆盖 ColorOS 15/16/17 共 21 个固件，含 `PJX110_17.0.1.200`）。**模块包不再内置 DTBO 镜像**（节省 72 MiB 空间）；安装时完全离线，仅在 WebUI 或 OnePPS 点击「全分区模式」时，按当前 DTBO SHA256 从 GitHub `dtbo-images` Release 按需下载对应固件压缩包（约 1 MB，直连优先、失败自动回退公共代理镜像），强制校验三档 64 位 SHA256、AVB footer 与结构后缓存至 `/data/adb/PJX110_PPS_KSU/images/`（跨模块升级持久复用）。未知 DTBO 禁止使用全分区模式。
- **补丁：** 先检测原厂 DTBO、驱动与 AVB，验证备份及救援快照后启用；切换档位时按需生成镜像，全程离线可用。检测不通过则禁止启用。

**切换档位会写入当前槽的完整 DTBO；切换管理模式不写分区。** 两种模式不能混用。33W/55W 下请先恢复原厂；原厂哈希、镜像和驱动校验通过后，可手动在全分区与补丁模式之间切换。

原厂 DTBO 不默认选中任何模式。先选「补丁模式」或「全分区模式」并完成校验，才能选 33W/55W。旧版已刷 PPS 但没有模式记录时，只能先恢复原厂；选择记录不跨槽位或固件版本沿用。

## OTA 后

OTA 升级到其他受支持的官方固件后，点击「全分区模式」即可按需从 GitHub 下载新固件对应镜像集（约 1 MB）；如果换入新版本原厂 DTBO，且页面开放“检测并使用补丁”，也可离线手动重新检测并登记。不会自动切换模式或沿用旧版本备份。

## 安全与恢复

- 只读写可信活动槽的 `dtbo_a` 或 `dtbo_b`，绝不操作其他分区。
- 必须保留完整 AVB footer 和 VBMeta；禁止删除、截断或绕过校验。写入前验证镜像结构、SHA256 和分区大小，写入后校验完整回读。不确定或校验失败时拒绝写入。
- 卸载前先在 WebUI 恢复原厂，重启确认正常后再卸载。
- 卡开机时，禁用或删除模块不会撤销已写入的 DTBO，按 [恢复指南](RECOVERY.md) 使用 Recovery 或 fastboot 恢复。

独立救援目录：`/data/adb/PJX110_PPS_KSU/rescue/`。生成后请保存电脑副本；清除 `/data` 会丢失手机内的备份。

## 文档

- [支持固件与完整 SHA256](FIRMWARES.md)
- [启动失败恢复指南](RECOVERY.md)
- [第三方来源与声明](THIRD_PARTY_NOTICES.md)
- [许可证（MITNC-1.0）](LICENSE)
- [内核模块许可证（GPL-2.0-only）](LICENSES/GPL-2.0-only.txt)

## 许可协议

- 本项目用户态部分（WebUI、Shell 控制脚本、`onepps_ctld` 免 Root 守护进程、偏移表、构建与测试脚本及文档）采用 **[MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)**（`LicenseRef-MITNC-1.0`）发布。
- Linux 内核模块源码与产物（`src/zeroflash/` 与 `ko/pjx110_pps_runtime.ko`）因对接 Linux 内核 `EXPORT_SYMBOL_GPL` 接口，单独适用 **[GPL-2.0-only](LICENSES/GPL-2.0-only.txt)**（与模块 `.modinfo` 中 `license=GPL` 声明一致）。
- 第三方组件与参考声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
