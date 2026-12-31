## PJX110-PPS-KSU v1.3.0-rc15 (Pre-release)

### 修复与改进
- **新增「电池解容」完整支持（内置驱动 + `@onepps_ctl` 免 Root 联动 + WebUI）**：
  - 内置零偏移通用 GKI 6.1 解容驱动 `ko/oplus_batt_unlock.ko`（SHA-256 硬校验），通过官方投票器实时控制 `GAUGE_TERM_VOLTAGE`、`GAUGE_SHUTDOWN_VOLTAGE`、`FV_MAX`、`FV_MIN` 与 `dec_delta`，支持 `reserve_soc`（3% 预留电量）与 `deep_dischg_counts` 归零；
  - 扩展 `onepps_ctld` 与 `onepps_bridge.sh` 白名单至 18 项严格校验动作，支持 OnePPS 免 Root 联动控制电池解容；`service.sh` 接入独立开机保持与防砖熔断哨兵，开启时自动快照实时参数并清理旧版独立钩子防双通道冲突；
  - 模块 WebUI 在 `UFCS 协议` 卡下方新增「电池解容」卡片（原厂 / 标准 `2850 / 2800 / 4520 mV` 且 `FV_MIN` 自动跟随保留过压保护 / 自定义 5 项参数弹窗），所有挡位切换、3% 预留开关与深放清零均带二次确认弹窗；
- **配置 KernelSU 官方 `updateJson` 自动更新**：
  - `module.prop` 新增 `updateJson=https://raw.githubusercontent.com/qimaoww/PJX110-PPS-KSU/main/update.json`，仓库根目录新增标准 `update.json`、`changelog.md` 及 `.github/workflows/update-json.yml`（每次发布 `v*` Release 自动同步更新清单，自动跳过 `dtbo-images` 标签）；
- **推荐搭配**：[OnePPS](https://github.com/qimaoww/OnePPS/releases) `v1.3.0+`（免 Root 联动控制动态 PPS、DTBO、UFCS 与电池解容）。

### 校验信息
- 已通过 49 项 Node 状态/安全/解容与 `updateJson` 规范测试、14 项多固件动态运行时测试、UFCS 运行时回归测试及全部补丁安全注入测试（全部 PASS）。
- `PJX110-PPS-KSU-v1.3.0-rc15.zip` SHA-256：`daf8da1fd95d899a4d6b9c5e48bc0967a93e54d4342fe100ded9ced020e698b9`
