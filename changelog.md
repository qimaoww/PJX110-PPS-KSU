## PJX110-PPS-KSU v1.3.0-rc15 (Pre-release)

### 新增与改进
- **内置零偏移电池解容驱动（`oplus_batt_unlock.ko`）**：免修改系统分区，支持原厂 / 标准（`2850 / 2800 / 4520 mV`，`FV_MIN` 自动跟随并保留过压保护）/ 自定义 5 项电压参数实时热切、开机自动保持（带防砖熔断与跨通道状态快照）、3% 预留电量开关与深放计数归零；
- **升级 `@onepps_ctl` 免 Root 联动通道**：`onepps_ctld` 与 `onepps_bridge.sh` 扩展至 18 项严格白名单动作，搭配 OnePPS APK 可在免 Root 模式下直接控制电池解容；
- **KSU WebUI 新增「电池解容」卡片**：与 OnePPS 原生端对齐，全部切换与敏感操作均配二次确认或参数编辑弹窗；
- **配置 KernelSU 官方 `updateJson` 自动更新**：支持在 KernelSU 管理器内直接检查与更新模块，发布新版本时由 GitHub Actions 自动同步 `update.json` 与 `changelog.md`。
