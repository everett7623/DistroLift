# 🚀 DistroLift

> 面向 Debian、Ubuntu LTS、Alpine Linux 与 Rocky/AlmaLinux 的多发行版 VPS 智能逐级升级工具，支持模块化构建单文件分发、预下载解耦、原生 Deb822、仪表盘预检与保守安全边界

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](https://opensource.org/licenses/MIT)
[![CI](https://github.com/everett7623/DistroLift/actions/workflows/ci.yml/badge.svg)](https://github.com/everett7623/DistroLift/actions/workflows/ci.yml)
[![Debian](https://img.shields.io/badge/Debian-11--14%2Fsid-red.svg)](https://www.debian.org/)
[![Ubuntu](https://img.shields.io/badge/Ubuntu-20.04--27.04-orange.svg)](https://ubuntu.com/)
[![Alpine](https://img.shields.io/badge/Alpine-3.19--3.25%2Fedge-0D597F.svg)](https://alpinelinux.org/)
[![EL](https://img.shields.io/badge/Rocky%2FAlma-8--10-10B981.svg)](https://rockylinux.org/)
[![Bash](https://img.shields.io/badge/Language-Bash-green.svg)](https://www.gnu.org/software/bash/)
[![Version](https://img.shields.io/badge/Version-4.1.0-brightgreen.svg)](https://github.com/everett7623/DistroLift/releases)

**DistroLift** 是面向 Debian、Ubuntu LTS、Alpine Linux 与 Rocky / AlmaLinux 的多发行版自动化升级脚本，支持从旧版本安全逐级升级到最新受支持版本。针对 VPS / NAT VPS 与容器环境深度优化，失败时会停止流程、保留日志并给出修复方向。

> ⚠️ 默认执行升级时，第一屏会先在 SSH 中显示 DistroLift 脚本信息、用途、项目提示和风险清单，并要求输入 `YES` 确认。确认后才开始系统检查，稳定版升级会尽量自动完成，减少后续交互。请先创建整机快照、单独备份业务数据，并准备云厂商控制台、VNC 或串口控制台。

## ✨ 功能特性

- 🔄 **多系统逐级升级** — 主脚本支持 Debian 11–13、Ubuntu LTS 20.04–26.04、Alpine 3.19–3.23 与 Rocky / AlmaLinux 8–10（ELevate / Leapp），严格相邻升级不跨代
- 🧩 **预下载解耦与原生 Deb822** — APT 升级先 `--download-only` 预下载再安装，断网零半升级；Debian 13+ / Ubuntu 24.04+ 支持原生 Deb822 `.sources`（`Signed-By`）
- 🌍 **智能镜像测速** — 支持阿里云 / 清华 / 中科大 / `--mirror auto` 自动测速选优与 `--ipv4` / `--ipv6` 强制协议栈
- 🎛️ **现代终端体验** — 自适应宽度左引导线 UI、仪表盘检查、阶段计时、升级总结卡片、交互式 `--menu`、`--dry-run` 模拟与脱敏诊断报告 `--report`
- 📡 **安全自更新** — 固定版本标签并比对 GitHub / jsDelivr 内容，备份成功后才原子替换
- 🔧 **APT 源安全处理** — 同时识别 `.list` 与 Deb822 `.sources`，升级前备份并暂时禁用附加源
- 🔒 **APT 锁安全等待** — 等待 APT/dpkg 锁正常释放，不直接删除仍被进程占用的锁文件
- 💾 **配置完整备份** — 升级前自动备份网络配置、APT 源等关键文件
- 🖥️ **GRUB 保守处理** — 升级事务内只重建配置、不写引导扇区；升级完成后对唯一明确的 BIOS 引导盘做一次受控 `grub-install`，失败只告警并要求 `--fix-grub`
- 🏗️ **多架构兼容** — 支持 x86_64 和 ARM64 (aarch64)，自动选择正确的 GRUB 包和目标
- 🐳 **容器智能识别** — 自动检测 OpenVZ / LXC / Docker 环境，跳过 GRUB 和 /boot 相关操作
- 🤖 **确认后自动化** — 默认第一屏输入 `YES` 后，稳定版相邻升级尽量自动继续；`--require-confirm` 可恢复每次升级前人工确认
- 🧭 **第一屏风险确认** — 默认运行后先集中提示脚本信息、用途、备份要求和失败风险，确认一次后稳定版流程尽量自动完成
- 🧠 **低内存 VPS 保护** — 检查内存、Swap、根分区和 `/boot`，合理时自动创建临时 Swap，过低配置停止升级
- 📊 **彩色日志输出** — 带时间戳的分级日志，`--debug` 模式输出完整诊断信息
- 🔍 **升级前后验证** — 自动校验升级结果，失败时停止流程、保留诊断日志并提示修复方向
- ⚠️ **风险分级确认** — 默认入口先输入一次 `YES`，Debian testing 路径仍需额外确认

## 🎯 支持的升级路径

| 源版本 | 目标版本 | 状态 | 安全性 | 说明 |
|---|---|---|---|---|
| Debian 8 (Jessie) | Debian 9 (Stretch) | 📚 历史脚本 | ⚠️ 谨慎 | 仅供迁移研究，不属于主脚本支持范围 |
| Debian 9 (Stretch) | Debian 10 (Buster) | 📚 历史脚本 | ⚠️ 谨慎 | 仅供迁移研究，不属于主脚本支持范围 |
| Debian 10 (Buster) | Debian 11 (Bullseye) | 📚 历史脚本 | ⚠️ 谨慎 | 仅供迁移研究，不属于主脚本支持范围 |
| Debian 11 (Bullseye) | Debian 12 (Bookworm) | ✅ 支持 | 🔒 稳定 | 主脚本支持 |
| Debian 12 (Bookworm) | Debian 13 (Trixie) | ✅ 支持 | 🔒 稳定 | **当前推荐**，直接升级无需额外参数 |
| Debian 13 (Trixie) | Debian 14 (Forky) | ⚠️ 实验性 | 🧪 谨慎 | 需 `--allow-beta` / `--allow-testing`，不建议生产环境 |
| Debian 14 (Forky) | Debian sid (Unstable) | ⚠️ 滚动开发 | 🧪 高风险 | 需 `--allow-beta` / `--allow-testing`，仅测试/尝鲜 |
| Ubuntu 20.04 (Focal) | Ubuntu 22.04 (Jammy) | ✅ 支持 | 🔒 稳定 | LTS 相邻升级 |
| Ubuntu 22.04 (Jammy) | Ubuntu 24.04 (Noble) | ✅ 支持 | 🔒 稳定 | LTS 相邻升级（支持原生 Deb822 `.sources`） |
| Ubuntu 24.04 (Noble) | Ubuntu 26.04 (Resolute) | ✅ 支持 | 🔒 稳定 | LTS 相邻升级（支持原生 Deb822 `.sources`） |
| Ubuntu 24.10–26.04 | 25.04–26.10 (Stonking) → 27.04 (Tenacious) | ⚠️ 过渡/Beta | 🧪 谨慎 | 需 `--allow-beta` / `--allow-testing`，默认锁定 LTS |
| Alpine Linux 3.19–3.24 | 3.20–3.25 | ✅ 支持 | 🔒 稳定 | 轻量 NAT VPS / 容器友好（`apk upgrade --available`） |
| Alpine Linux 3.25 | Alpine edge | ⚠️ 滚动 Beta | 🧪 谨慎 | 需 `--allow-beta` / `--allow-testing` |
| Rocky / AlmaLinux 8–9 | 9–10 | ✅ 支持 | 🔒 离线编排 | 严格基于官方 ELevate / Leapp，绝不裸跑 `dnf distro-sync` |

> **建议：** 生产系统请升级到 Debian 13 (Trixie)，这是当前稳定版。Debian 8-10 已进入归档范围，镜像、签名和中间升级要求复杂，请先阅读 [历史脚本说明](scripts/README.md) 及 Debian 官方 Release Notes。

## 🚀 快速开始

### 一键安装运行

默认从 GitHub Raw 下载：

```bash
wget -O distro_upgrade.sh https://raw.githubusercontent.com/everett7623/DistroLift/main/distro_upgrade.sh && sudo bash distro_upgrade.sh
```

如果没有 `wget`，使用 `curl`：

```bash
curl -fsSL -o distro_upgrade.sh https://raw.githubusercontent.com/everett7623/DistroLift/main/distro_upgrade.sh && sudo bash distro_upgrade.sh
```

如果 GitHub Raw 访问缓慢或连接失败，使用 jsDelivr CDN：

```bash
wget -O distro_upgrade.sh https://cdn.jsdelivr.net/gh/everett7623/DistroLift@main/distro_upgrade.sh && sudo bash distro_upgrade.sh
```

对应的 `curl` 命令：

```bash
curl -fsSL -o distro_upgrade.sh https://cdn.jsdelivr.net/gh/everett7623/DistroLift@main/distro_upgrade.sh && sudo bash distro_upgrade.sh
```

> 默认使用 GitHub Raw；部分 VPS 的 IPv6 出站异常时，可能长时间停在连接阶段，此时请改用 jsDelivr CDN。脚本会在正式升级前显示风险提示并要求确认。

### 基本用法

```bash
# 检查当前版本与可用升级
sudo bash distro_upgrade.sh --check

# 深度检查 initramfs、动态库和 dpkg 状态，不切换软件源
sudo bash distro_upgrade.sh --preflight

# 升级到最新稳定版（推荐）
sudo bash distro_upgrade.sh

# 使用国内镜像源升级（国内 VPS 推荐）
sudo bash distro_upgrade.sh --mirror cn

# 查看当前版本
sudo bash distro_upgrade.sh --version

# 查看帮助
sudo bash distro_upgrade.sh --help
```

命名说明：当前生产入口为 `distro_upgrade.sh`；运行时临时目录、网络配置备份目录和被禁用软件源的标记均使用 `distrolift` 名称。仓库保留 `debian_upgrade.sh` 兼容入口，它会自动转发到 `distro_upgrade.sh`，请在新部署中使用当前入口。

## 📖 命令参数

| 参数 | 说明 |
|------|------|
| `-h, --help` | 显示帮助信息 |
| `-v, --version` | 显示当前系统版本（Debian/Ubuntu） |
| `-c, --check` | 检查可用升级及系统状态 |
| `--preflight` | 深度检查 initramfs、`/usr`-merge、锁定包、动态库依赖和包管理器状态，不切源 |
| `--dry-run` | 模拟升级计划与变更预估，不修改系统软件源或软件包 |
| `--menu` | 打开交互式编号操作菜单 |
| `-d, --debug` | 启用调试模式，输出详细诊断信息 |
| `--fix-only` | 修复 dpkg、依赖和 GRUB 配置，不执行升级 |
| `--fix-grub` | 显式执行 GRUB 引导修复（支持 UEFI `--no-nvram --removable` 回退） |
| `--cleanup` | 清理升级后的系统垃圾（旧内核、废弃包、残留配置） |
| `--report` | 生成脱敏系统诊断报告，便于排障和提交 Issue |
| `--self-update` | 从 GitHub 与 jsDelivr 校验固定标签哈希后更新当前脚本（支持 `wget`/`curl`） |
| `--yes` | 跳过启动风险与稳定版确认（Debian testing 仍保留二次确认） |
| `--force` | 跳过全部交互确认（含 testing，慎用） |
| `--require-confirm` | 稳定版升级也要求人工确认 |
| `--auto-reboot` | 升级成功后自动重启（需提前确认控制台可用） |
| `--stable-only` | 仅升级到稳定版/LTS（默认，推荐） |
| `--allow-testing` / `--allow-beta` | 启用测试/Beta/新版本通道（Debian 14/sid、Ubuntu 26.10/27.04、Alpine edge，需二次 `YES` 确认） |
| `--mirror <cn\|tuna\|ustc\|auto>` | 指定镜像源或自动测速选优（同时支持 `--mirror=auto`） |
| `--sources-format <auto\|list\|deb822>` | 指定 APT 源格式；`auto` 下 Debian 13+ / Ubuntu 24.04+ 优先原生 Deb822 |
| `--ipv4` / `--ipv6` | 强制使用 IPv4 或 IPv6 下载与更新 |
| `--no-color` | 禁用 ANSI 彩色输出（同时遵循 `NO_COLOR` 环境变量） |

组合选项的顺序不影响结果，例如 `--check --mirror cn` 与 `--mirror cn --check` 等价；`--check`、`--preflight`、`--cleanup` 等动作参数一次只能指定一个。

## 💡 使用示例

### 生产服务器（推荐）

```bash
# 检查状态，不执行升级
sudo bash distro_upgrade.sh --check

# 可选：深度预检通过后再升级
sudo bash distro_upgrade.sh --preflight

# 升级到 Debian 13 Trixie（当前稳定版）
sudo bash distro_upgrade.sh --stable-only

# 国内服务器使用阿里云源
sudo bash distro_upgrade.sh --mirror cn
```

### 开发 / 测试环境

```bash
# 允许升级到 Forky 测试版（第一屏确认后仍需额外输入 YES）
sudo bash distro_upgrade.sh --allow-testing

# 自动化场景跳过交互确认（极度谨慎）
sudo bash distro_upgrade.sh --force --stable-only

# 调试模式排查问题
sudo bash distro_upgrade.sh --debug --check
```

### 系统修复

```bash
# 等待 APT 锁释放，修复 dpkg、依赖和 GRUB 配置
sudo bash distro_upgrade.sh --fix-only

# 专门修复 GRUB 引导（确认目标磁盘后使用）
sudo bash distro_upgrade.sh --fix-grub
```

### 升级后清理与维护

```bash
# 清理升级后残留（旧内核、废弃包、rc 配置、APT 缓存、.dpkg-*）
sudo bash distro_upgrade.sh --cleanup

# 自动更新脚本到最新版本（需要能同时访问 GitHub Raw 与 jsDelivr 校验固定标签哈希）
sudo bash distro_upgrade.sh --self-update
```

> 说明：`--self-update` 为确保供应链完整性，会比对同一固定版本标签在 GitHub Raw 与 jsDelivr CDN 上的 SHA-256 哈希；若服务器无法直连 GitHub Raw，请改用顶部 jsDelivr CDN 命令手动下载覆盖。

`--cleanup` 执行五步清理，前后显示磁盘用量对比：

1. `apt-get autoremove --purge` — 废弃包和孤立依赖
2. `dpkg --purge` — 已删除但残留配置的 rc 状态包
3. 移除旧内核（保留当前运行和最新安装的内核）
4. `apt-get clean` + `autoclean` — APT 包缓存
5. 删除 `/etc/` 下的 `.dpkg-old` / `.dpkg-dist` / `.dpkg-bak`

## 🌍 国内镜像源

通过 `--mirror` 参数一键切换，显著提升国内 VPS 下载速度：

| 参数值 | 镜像源 | 适用场景 |
|--------|--------|----------|
| `cn` | 阿里云 mirrors.aliyun.com | 国内通用 |
| `tuna` | 清华大学 mirrors.tuna.tsinghua.edu.cn | 教育网用户 |
| `ustc` | 中科大 mirrors.ustc.edu.cn | 教育网备选 |
| _(不填)_ | Debian 官方 deb.debian.org | 境外服务器 |

镜像选项影响 Debian 官方仓库和 Ubuntu 官方仓库；Ubuntu 非 amd64 架构会自动切换到 `ubuntu-ports`。第三方仓库会在升级前暂时禁用，升级完成并确认供应商支持目标版本后再逐项恢复。

## 🔧 APT 源自动清理（安全处理）

升级前脚本会自动处理以下问题，降低常见的 **404 / Release 文件缺失** 风险：

- 自动备份 `/etc/apt/sources.list.d/`
- 同时识别并禁用传统 `.list` 与 Deb822 `.sources` 附加源
- 注释掉主 `sources.list` 中启用的 backports 行
- 切源前从当前可信软件源刷新 Debian / Ubuntu keyring；切源后遇到 GPG / 签名错误时停止，不绕过验证
- `apt-get update` 遇到残留附加源导致的 404 / Release 文件缺失时，禁用对应附加源后重试
- 写入新版 `sources.list` 时适配 Debian 11 的安全源格式和 Debian 12+ 的 `non-free-firmware`
- Ubuntu 使用 `ubuntu-keyring` 恢复签名验证，Debian 使用 `debian-archive-keyring`
- 升级后不自动恢复第三方源，避免旧仓库再次污染软件包状态

附加源备份目录形如：

```text
/etc/apt/sources.list.d.bak_<时间戳>
```

## 📦 升级策略

### 四阶段升级流程

1. **升级前检查** — 检查版本、磁盘、内存、Swap、网络、启动模式、动态库依赖及 initramfs 生成能力
2. **最小升级** (`apt-get upgrade`) — 先处理不涉及复杂依赖变更的软件包
3. **完整升级** (`apt-get dist-upgrade`) — 执行完整发行版升级
4. **升级后处理** — 验证最新内核 initramfs、刷新 GRUB 配置、对唯一明确的 BIOS 引导盘做一次受控 `grub-install`、验证目标版本

### 安全边界

- 不直接删除 APT/dpkg 锁文件
- 不自动修改网卡名称
- 不自动重启网络服务
- `dist-upgrade` 事务内不写引导扇区：升级前把 `grub-pc` 预设为“仅重建配置”，`grub-install` 不会在升级事务里执行，也就不会因它失败而中断整机升级
- 升级完成后只对唯一明确的 BIOS 引导盘做一次受控 `grub-install`；无法确定磁盘或写入失败时不阻断，只告警、要求 `--fix-grub` 并阻止自动重启
- 升级后不自动执行 `autoremove`
- 只恢复脚本本次主动停止的自动更新单元
- 最小升级失败后立即停止，不再带病执行完整升级
- 完整升级失败后不自动重复整套升级流程
- APT 默认不下载源码索引和翻译索引
- APT 已生成最新内核 initramfs 时不再重复重建全部旧内核
- 低内存 VPS 仅在资源仍合理时创建临时 Swap；过低配置不强行升级
- 升级成功后默认不自动重启，只有显式 `--auto-reboot` 才执行重启

完整约束见 [docs/SAFETY.md](docs/SAFETY.md)。

### 自动备份内容

- APT / APK / YUM 软件源配置（`sources.list`、`sources.list.d/`、`/etc/apk/repositories`、`/etc/yum.repos.d/`）
- 网络与 DNS 配置（`/etc/network/interfaces`、`systemd-networkd`、`/etc/netplan/`、NetworkManager、`cloud-init`、`/etc/resolv.conf`）
- 升级前 IP 地址、路由表与网卡名称快照
- 自动生成的中文恢复指引 `RESTORE_GUIDE.txt`

## 💻 系统要求

### 最低要求

- 主脚本：Debian 11–13、Ubuntu 20.04–26.04 LTS、Alpine Linux 3.19–3.23、Rocky / AlmaLinux 8–10
- Bash 4.4 或更高版本（Alpine 需预先安装 `bash`）
- 根分区可用空间 ≥ 2GB（Alpine 最低 ≥ 256MB）
- 物理内存 ≥ 384MB（Alpine 最低 ≥ 64MB）
- 内存 + Swap ≥ 1GB（低内存物理机/KVM 会自动按文件系统适配创建临时 Swap；容器环境跳过 `swapon`）
- 稳定的互联网连接
- root 权限或可用的 `sudo`

### 生产环境建议

- 根分区可用空间 ≥ 4GB
- `/boot` 分区可用空间 ≥ 200MB
- 物理内存 ≥ 1GB；小内存 NAT VPS 建议先扩容或增加 Swap
- 已完成当前版本全部更新并重启到最新内核
- 具备 sudo 权限的用户账户
- 具备可回滚快照及带外控制台访问

## ⚠️ 重要安全提示

### 升级前必做

- 📸 创建 VPS / 虚拟机整机快照
- 💾 单独备份数据库、上传文件、密钥和业务配置
- 📝 记录当前网络配置（IP、网关、DNS）
- 🔑 确保 VNC / 控制台 / 串口访问可用（SSH 升级期间可能中断）
- 📦 检查 `apt-mark showhold`、`dpkg --audit` 和第三方仓库
- 📖 阅读目标版本的 Debian Release Notes 或 Ubuntu Release Notes

### Debian 11 用户须知

- Debian 11 已是 oldoldstable，建议先升级到 Debian 12
- 每次只升级一个大版本，不要直接跨越到 Debian 13
- 完成 11 → 12 后应重启并验证服务，再继续后续升级

### Debian 12 用户须知

- ✅ Debian 13 (Trixie) 已于 2025-08-09 正式发布，**推荐规划升级**
- 🚀 直接运行脚本即可升级，无需 `--allow-testing`
- 🛡️ Debian 12 仍可继续使用，但应提前规划版本迁移
- 🔌 升级前确认关键第三方软件已支持 Debian 13

### Debian 13 用户须知

- ✅ 已是当前稳定版，**建议保持**
- ⚠️ 升级到 Debian 14 (Forky) 即进入 testing 分支，存在不稳定风险
- 🛡️ 使用 `--stable-only`（默认）可防止误升级到测试版
- 💡 测试版升级在第一屏确认后，还需额外输入 `YES` 进行二次确认

## 🔒 确认机制

| 升级类型 | 确认方式 |
|----------|----------|
| 默认真实升级入口 | 第一屏先输入 `YES`，确认快照、业务备份和控制台访问后才开始系统检查 |
| 稳定版 → 稳定版 | 第一屏确认后默认自动继续；使用 `--require-confirm` 可在目标版本确认处恢复 `[y/N]` |
| Debian 稳定版 → Debian testing | 第一屏确认后，还需在 testing 风险提示处再次输入 `YES` |
| Ubuntu LTS 相邻升级 | 第一屏确认后，按 LTS 相邻版本自动继续 |
| `--stable-only` 模式 | 不提供测试版升级选项 |
| `--force` 模式 | 跳过第一屏和后续交互确认（极度谨慎） |
| `--auto-reboot` 模式 | 升级成功后自动重启，不再询问 |

`--force` 只跳过交互确认，不代表操作无风险，也不能替代快照、备份和控制台访问。
`--auto-reboot` 仅适合已确认控制台、快照和维护窗口的场景。

## 🐛 常见问题

### ❓ wget 卡在 raw.githubusercontent.com Connecting

部分 VPS 会解析到 GitHub Raw 的 IPv6 地址，但实际 IPv6 出站不通，表现为长时间停在 `Connecting to raw.githubusercontent.com ... 2606:...:443`。先按 `Ctrl+C` 停止，再使用 README 顶部的 CDN 命令。

如需单独下载，可执行：

```bash
wget -O distro_upgrade.sh \
  https://cdn.jsdelivr.net/gh/everett7623/DistroLift@main/distro_upgrade.sh
```

如果 CDN 也卡住，再尝试强制 IPv4：

```bash
wget -4 -T 20 -t 2 -O distro_upgrade.sh \
  https://cdn.jsdelivr.net/gh/everett7623/DistroLift@main/distro_upgrade.sh
```

### ❓ apt-get update 报 404 或缺少 Release 文件

常见原因是旧版 backports 或第三方源在升级后失效。脚本会备份并禁用附加源；若问题仍存在，可先检查当前配置：

```bash
grep -RhsE '^(deb|Types:|URIs:|Suites:)' \
  /etc/apt/sources.list /etc/apt/sources.list.d 2>/dev/null
sudo apt-get update
```

不要一次性恢复全部旧源，应从备份目录逐项确认目标版本兼容性。

### ❓ APT 锁定错误

不要直接删除锁文件。先确认占用进程：

```bash
sudo fuser -v /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock
systemctl status apt-daily.service apt-daily-upgrade.service
```

确认其他包管理任务结束后，可运行：

```bash
sudo bash distro_upgrade.sh --fix-only
```

### ❓ 升级中断在 `grub-pc`，提示 `post-installation script ... returned error exit status 1`

v3.8.2 起，升级事务内不再执行 `grub-install`，一般不会再遇到。若从旧版本升级、或系统里已有其他工具把 `grub-pc/install_devices` 设成了会失败的目标，先看 `grub-install` 的真实报错（不要盲目重启）：

```bash
sudo grub-install --target=i386-pc --recheck /dev/vda
```

磁盘名以 `lsblk -o NAME,TYPE,FSTYPE,MOUNTPOINT` 为准。若报 `no BIOS Boot Partition` / `will not proceed with blocklists`，说明是 GPT 盘缺 `bios_grub` 分区或 `/boot` 文件系统不支持嵌入，需要先补分区。上面这条成功后再执行：

若 v3.8.2 日志中的目标盘显示为 `` `-/dev/vda``、`└─/dev/vda` 或 `├─/dev/vda`，这是 `lsblk -s` 树形前缀被误当作设备名，并不表示 `/dev/vda` 已损坏。请先更新到 v3.8.3，确认 `lsblk -d -n -p -r -o NAME,TYPE` 只列出真实磁盘路径，再运行 `sudo bash distro_upgrade.sh --fix-grub`；在修复明确成功前不要重启。

```bash
sudo dpkg --configure -a && sudo apt-get -f install && sudo apt-get dist-upgrade
```

### ❓ 重启后系统无法引导

先通过救援环境确认根分区、EFI 分区和实际引导磁盘，不要直接套用示例磁盘名。

```bash
# 系统仍可启动时：
sudo bash distro_upgrade.sh --fix-grub

# 救援环境中按实际磁盘和挂载情况处理：
grub-install /dev/sdX
update-grub
```

### ❓ 包依赖冲突

脚本会自动尝试修复依赖。若问题持续：

```bash
sudo dpkg --configure -a
sudo apt-get --fix-broken install
sudo bash distro_upgrade.sh --fix-only
```

### ❓ initramfs 报 `hooks/fsck failed` 或出现 `/var/adm/<UUID>`

这不是普通下载失败。若 `mkinitramfs` 输出 `/var/adm/<UUID>` 等非常规动态库路径，应优先排查 `/etc/ld.so.preload` 注入或系统文件被修改：

```bash
sudo cat /etc/ld.so.preload
sudo env --unset=LD_PRELOAD ldd /sbin/fsck
sudo bash distro_upgrade.sh --preflight
```

在确认异常库来源前，不要创建缺失目录绕过错误，也不要重启到缺少 initrd 的新内核。建议先创建快照并通过服务商控制台或安全工具完成系统排查。

### ❓ 升级后网络断开

脚本不会自动改网卡名或重启网络服务。请通过 VPS 控制台登录后检查：

```bash
ip addr show
ip route show
systemctl status networking systemd-networkd NetworkManager
```

网络配置备份路径会显示在升级日志中，请核对后人工恢复。

### ❓ 升级后第三方软件不可用

从 `/etc/apt/sources.list.d.bak_<时间戳>` 逐个恢复仓库，并先确认供应商已支持目标系统版本。不要一次恢复全部旧源。

## 📄 问题反馈

提交 Issue 时请附上以下信息：

- 当前系统版本：`cat /etc/os-release`
- 错误日志：使用 `--debug` 参数重新运行并复制输出
- 系统环境：物理机 / KVM / OpenVZ / 云厂商
- 启动方式：UEFI / BIOS
- 网络环境：是否使用代理 / 防火墙 / 国内镜像
- 已隐藏密码、令牌、私有地址等敏感信息的 APT 配置

安全问题请先阅读 [SECURITY.md](SECURITY.md)，不要在公开 Issue 中提交密钥、凭据或业务数据。

## 🤝 参与贡献

欢迎提交 Issue 和 Pull Request！

### 开发流程

1. Fork 本仓库
2. 创建功能分支：`git checkout -b feature/amazing-feature`
3. 安装开发依赖：`sudo apt-get install bash shellcheck make git`
4. 运行检查：`make check`
5. 提交变更：`git commit -m 'Add amazing feature'`
6. 推送分支：`git push origin feature/amazing-feature`
7. 发起 Pull Request

### 贡献规范

- 遵循 Bash 脚本最佳实践
- 关键步骤须有明确错误处理
- 默认流程不得删除包管理器锁、写入 MBR 或重启网络
- 日志信息应清晰，不得输出凭据
- 修改行为时同步更新 README、CHANGELOG 和测试
- 在 Pull Request 中说明测试过的 Debian / Ubuntu 版本和启动方式

详细开发说明：

- [CONTRIBUTING.md](CONTRIBUTING.md)
- [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)
- [docs/SAFETY.md](docs/SAFETY.md)
- [scripts/README.md](scripts/README.md)

## 📝 许可证

本项目基于 [MIT 许可证](LICENSE) 开源。

## 🙏 致谢

- Debian 项目及所有维护者
- 阿里云、清华大学、中科大镜像站
- 社区用户的反馈与建议

## 📞 支持

- 📧 邮件：[everett7623@gmail.com](mailto:everett7623@gmail.com)
- 🐛 问题反馈：[GitHub Issues](https://github.com/everett7623/DistroLift/issues)
- 💬 讨论区：[GitHub Discussions](https://github.com/everett7623/DistroLift/discussions)

---

⭐ **如果这个项目对你有帮助，欢迎点个 Star！** ⭐

🛡️ **提示：** Debian 13 (Trixie) 是当前稳定版；生产环境升级前请先创建快照并确认控制台可用。

## 📚 版本与进度

- 当前脚本版本：**v4.1.0**（2026-12-19）
- 当前生产入口：`distro_upgrade.sh`（由 `src/*.sh` 经 `tools/build.sh` 构建生成单文件）
- 当前维护范围：稳定通道（Debian 11–13、Ubuntu LTS 20.04–26.04、Alpine 3.19–3.25、Rocky/Alma 8–10）+ Beta/测试通道（Debian 14 Forky / sid、Ubuntu 24.10–26.10 / 27.04 Beta、Alpine edge）
- 完整版本历史统一记录在 [CHANGELOG.md](CHANGELOG.md)
