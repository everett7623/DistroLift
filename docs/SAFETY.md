# Safety Boundaries

本项目按以下边界处理高风险系统操作：

- APT/dpkg 锁只能等待释放，不直接删除。
- `dpkg --configure -a`、损坏依赖修复和最终 `dpkg --audit` 必须在切换软件源前成功。
- 已存在的 `/etc/apt/sources.list` 必须成功备份后才能覆盖；文件原本不存在时允许创建。
- APT 签名验证失败时必须停止，不自动写入 `trusted=yes` 或以其他方式绕过签名检查。
- 第三方源先备份再禁用，恢复由管理员逐项确认。
- `dist-upgrade` 事务内不写引导扇区：升级前把 `grub-pc` 预设为空 `install_devices` + `install_devices_empty=true`，`grub-pc` 的 postinst 只重建 `grub.cfg`，`grub-install` 失败不会中断升级事务。
- 升级完成后由 `verify_boot_loader` 只对唯一明确的 BIOS 引导盘做一次受控、全程记录日志的 `grub-install`。磁盘解析使用 `lsblk` raw 输出且只接受绝对 `/dev/` 路径，避免树形显示字符污染设备名；无法确定磁盘、架构不支持或写入失败时不阻断脚本，只置位待处理标记、要求显式 `--fix-grub`，并阻止自动 / 快速重启，升级路径以非零码退出。
- `grub-install` 只出现在升级后的 `verify_boot_loader` 受控步骤和显式 `--fix-grub`；`--fix-grub` 检查其真实退出码，失败不假报成功。
- 网络配置只备份和检查，不自动改名或重启。
- 升级完成后不自动 `autoremove`。
- 默认不自动重启；只有显式 `--auto-reboot` 才会在升级成功后重启。
- 所有升级必须是相邻大版本（Debian 11–13、Ubuntu LTS 20.04–26.04、Alpine 3.19–3.23、Rocky/AlmaLinux 8–10）。
- APT 升级先执行 `--download-only` 预下载再解包安装，并统一抑制 `needrestart`、`ucf` 与 `apt-listchanges` 的非交互副作用；生成的 `.list` 与 Deb822 `.sources` 绝不含 `deb-src`、`[trusted=yes]` 或 `Trusted: yes`。
- Rocky / AlmaLinux 跨大版本严禁执行裸 `dnf distro-sync`，只能通过官方 ELevate / Leapp 离线升级并在 `leapp preupgrade` 存在阻塞项（Inhibitor）时硬停止。
- Alpine 升级必须先备份 `/etc/apk/repositories`，且绝不使用 `--allow-untrusted`。
- 诊断报告 `--report` 输出前必须对 URL 凭据、密码、令牌字段执行脱敏。
- 测试版升级必须显式启用并二次确认。
- 稳定版相邻升级默认自动继续；需要人工确认时使用 `--require-confirm`。
- 低内存 / NAT VPS 必须先通过资源门槛；过低物理内存、根分区或 `/boot` 空间不足时停止。
- 临时 Swap 只用于低内存但仍合理的升级场景，脚本退出时关闭并删除。
- 自更新必须校验固定标签的双源内容和版本元数据；当前脚本备份失败时不得覆盖。

`--force` 只跳过交互确认，不代表操作无风险，也不应替代快照和控制台访问。`--auto-reboot` 只适合已确认控制台、快照和维护窗口的场景。
