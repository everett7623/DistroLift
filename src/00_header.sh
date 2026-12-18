#!/bin/bash
# =============================================================================
# 项目名称: DistroLift
# 脚本名称: distro_upgrade.sh (由 src/*.sh 通过 tools/build.sh 构建生成)
# 描    述: 多发行版 VPS 自动逐级升级工具
#           生产支持:
#             - Debian 11 → 12 → 13 (及 14 Forky testing 实验路径)
#             - Ubuntu LTS 20.04 → 22.04 → 24.04 → 26.04 (Resolute)
#             - Alpine Linux 3.19 → 3.20 → 3.21 → 3.22 → 3.23
#             - Rocky Linux / AlmaLinux 8 → 9 → 10 (ELevate / Leapp 离线升级编排)
#           适用于 VPS、NAT VPS、容器、物理机、虚拟机等主流 Linux 环境
# =============================================================================
# 版本历史摘要 (完整变更见 CHANGELOG.md):
#   v1.0–v3.6  Debian 基础逐级升级、镜像源、VPS 兼容与预检体系
#   v3.7–v3.8  Ubuntu LTS 完整支持、低内存临时 Swap、受控 GRUB 写入、双源固定标签自更新
#   v4.0.0 2026-12-18  模块化架构重构与多系统全面升级
#                     - 源码拆分为 src/*.sh 并通过 tools/build.sh 构建单文件分发产物
#                     - 统一 APT 共享引擎消除 Debian/Ubuntu 重复编排，增加预下载解耦 (--download-only)
#                     - 补齐 needrestart/ucf/apt-listchanges 抑制、sudo 保活、C.UTF-8、/etc/netplan 备份
#                     - 支持 Debian 13+ / Ubuntu 24.04+ 原生 Deb822 .sources (Signed-By)
#                     - 支持容器/Btrfs/ZFS 智能 Swap 处理、非 GRUB 引导器识别、UEFI --no-nvram 回退
#                     - 新增 /usr-merge、apt-mark hold/pin、systemd-resolved、SSH/tmux 防呆与重启状态追踪
#                     - 新增 --dry-run、--ipv4/--ipv6、--mirror auto / --mirror=val、--yes、--no-color、--menu、--report
#                     - 新增 Alpine Linux (apk) 与 Rocky/AlmaLinux (ELevate/Leapp) 多系统驱动
#                     - 终端 UI 全面升级：自适应宽度左引导线排版、阶段计时、仪表盘预检与升级总结卡片
# =============================================================================
# 使用方法:
#   sudo bash distro_upgrade.sh                  # 正常升级（稳定版，默认）
#   sudo bash distro_upgrade.sh --check          # 仪表盘状态检查
#   sudo bash distro_upgrade.sh --preflight      # 升级前深度检查（不切源）
#   sudo bash distro_upgrade.sh --dry-run        # 升级模拟与空间预估
#   sudo bash distro_upgrade.sh --menu           # 交互式操作菜单
#   sudo bash distro_upgrade.sh --mirror auto    # 自动测速选择最佳国内/官方镜像
#   sudo bash distro_upgrade.sh --fix-grub       # 专门修复 GRUB 引导
#   sudo bash distro_upgrade.sh --cleanup        # 升级后清理旧内核与残留
#   sudo bash distro_upgrade.sh --report         # 生成脱敏诊断报告
#   sudo bash distro_upgrade.sh --help           # 查看完整帮助
# =============================================================================

set -Ee -o pipefail

# ── 脚本元信息 ────────────────────────────────────────────────────────────────
PROJECT_NAME="DistroLift"
PROJECT_SUBTITLE="多发行版 VPS 自动逐级升级工具"
SCRIPT_VERSION="4.0.0"
SCRIPT_NAME="distro_upgrade.sh"
SCRIPT_DATE="2026-12-18"
SCRIPT_REPO="https://raw.githubusercontent.com/everett7623/DistroLift/main/distro_upgrade.sh"
SCRIPT_REPO_CDN="https://cdn.jsdelivr.net/gh/everett7623/DistroLift@main/distro_upgrade.sh"

RUN_ID="$(date +%Y%m%d_%H%M%S)_$$"
RUN_DIR="${TMPDIR:-/tmp}/distrolift-${RUN_ID}"
APT_UPDATE_LOG="${RUN_DIR}/apt-update.log"
APT_DOWNLOAD_LOG="${RUN_DIR}/apt-download.log"
APT_UPGRADE_LOG="${RUN_DIR}/apt-upgrade.log"
APT_DIST_UPGRADE_LOG="${RUN_DIR}/apt-dist-upgrade.log"
INITRAMFS_POST_LOG="${RUN_DIR}/initramfs-post.log"
STATE_FILE="/var/lib/distrolift/state"

KEEP_RUN_DIR=0
STOPPED_APT_UNITS=()
DISABLED_EXTRA_SOURCES=()
TEMP_SWAP_FILE=""
TEMP_SWAP_CREATED=0
SUDO_KEEPALIVE_PID=""
STARTUP_RISK_CONFIRMED=0
INTRO_BANNER_SHOWN=0
SCRIPT_START_TS="$(date +%s)"
CURRENT_STAGE_START_TS=0

# 引导器状态
BOOT_MODE=""
BOOT_DISK=""
BOOTLOADER_ACTION_REQUIRED=0

# CLI 选项默认值
USE_SUDO=""
DEBUG="${DEBUG:-0}"
FORCE="${FORCE:-0}"
ASSUME_YES="${ASSUME_YES:-0}"
REQUIRE_CONFIRM="${REQUIRE_CONFIRM:-0}"
AUTO_REBOOT="${AUTO_REBOOT:-0}"
STABLE_ONLY="${STABLE_ONLY:-1}"
DRY_RUN="${DRY_RUN:-0}"
NO_COLOR_FLAG="${NO_COLOR_FLAG:-0}"
IP_VERSION="${IP_VERSION:-}"          # "" | "4" | "6"
SOURCES_FORMAT="${SOURCES_FORMAT:-auto}" # auto | list | deb822
MIRROR="${MIRROR:-default}"

# 镜像地址（Debian 默认）
MIRROR_BASE="http://deb.debian.org/debian"
MIRROR_SECURITY="http://deb.debian.org/debian-security"

# ── VPS 资源门槛 ──────────────────────────────────────────────────────────────
MIN_ROOT_FREE_MB="${MIN_ROOT_FREE_MB:-2048}"
MIN_BOOT_FREE_MB="${MIN_BOOT_FREE_MB:-120}"
RECOMMENDED_BOOT_FREE_MB="${RECOMMENDED_BOOT_FREE_MB:-200}"
MIN_PHYSICAL_MEM_MB="${MIN_PHYSICAL_MEM_MB:-384}"
ALPINE_MIN_PHYSICAL_MEM_MB="${ALPINE_MIN_PHYSICAL_MEM_MB:-64}"
ALPINE_MIN_ROOT_FREE_MB="${ALPINE_MIN_ROOT_FREE_MB:-256}"
LOW_MEM_MB="${LOW_MEM_MB:-1024}"
MIN_COMBINED_MEM_SWAP_MB="${MIN_COMBINED_MEM_SWAP_MB:-1024}"
TARGET_COMBINED_MEM_SWAP_MB="${TARGET_COMBINED_MEM_SWAP_MB:-1536}"
MAX_TEMP_SWAP_MB="${MAX_TEMP_SWAP_MB:-2048}"

# ── 版本信息映射（关联数组，新增版本只需追加记录）────────────────────────────
declare -A DEBIAN_CODENAME=(
    [8]="jessie"    [9]="stretch"   [10]="buster"
    [11]="bullseye" [12]="bookworm" [13]="trixie"   [14]="forky"
)
declare -A DEBIAN_STATUS=(
    [8]="archived"      [9]="archived"      [10]="archived"
    [11]="oldoldstable" [12]="oldstable"    [13]="stable"       [14]="testing"
)
declare -A DEBIAN_NEXT=(
    [8]="9"  [9]="10"  [10]="11"  [11]="12"  [12]="13"
)

declare -A UBUNTU_CODENAME=(
    [20.04]="focal" [22.04]="jammy" [24.04]="noble" [26.04]="resolute"
)
declare -A UBUNTU_STATUS=(
    [20.04]="oldlts" [22.04]="oldlts" [24.04]="lts" [26.04]="lts"
)
declare -A UBUNTU_NEXT=(
    [20.04]="22.04" [22.04]="24.04" [24.04]="26.04"
)

declare -A ALPINE_STATUS=(
    [3.18]="eol" [3.19]="oldstable" [3.20]="oldstable"
    [3.21]="stable" [3.22]="stable" [3.23]="stable"
)
declare -A ALPINE_NEXT=(
    [3.19]="3.20" [3.20]="3.21" [3.21]="3.22" [3.22]="3.23"
)

declare -A EL_STATUS=(
    [8]="oldstable" [9]="stable" [10]="stable"
)
declare -A EL_NEXT=(
    [8]="9" [9]="10"
)
