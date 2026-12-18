#!/bin/bash
# =============================================================================
# 项目名称: DistroLift
# 脚本名称: distro_upgrade.sh (由 src/*.sh 通过 tools/build.sh 构建生成)
# 描    述: 多发行版 VPS 自动逐级升级工具
#           生产支持:
#             - Debian 11 → 12 → 13 (stable) | 14 (Forky testing) → sid (unstable)
#             - Ubuntu LTS 20.04 → 22.04 → 24.04 → 26.04 | Interim/Beta 24.10~26.10 → 27.04
#             - Alpine Linux 3.19 → 3.25 (stable) | edge (rolling beta)
#             - Rocky Linux / AlmaLinux 8 → 9 → 10 (ELevate / Leapp 离线升级编排)
#           适用于 VPS、NAT VPS、容器、物理机、虚拟机等主流 Linux 环境
# =============================================================================
# 版本历史摘要 (完整变更见 CHANGELOG.md):
#   v1.0–v3.6  Debian 基础逐级升级、镜像源、VPS 兼容与预检体系
#   v3.7–v3.8  Ubuntu LTS 完整支持、低内存临时 Swap、受控 GRUB 写入、双源固定标签自更新
#   v4.0.0 2026-12-18  模块化架构重构、多系统驱动、Deb822、预下载解耦与现代终端 UI
#   v4.1.0 2026-12-19  补齐最新发行版与全系 Beta / Testing 通道
#                     - 新增 --allow-beta 别名（等价 --allow-testing），第一屏与 --menu 显式展示 Beta/测试路径
#                     - Debian 新增 14 (Forky) → sid (unstable) 通道，正确省略 sid 不存在的 security/updates 套组
#                     - Ubuntu 新增 24.10~26.10 (interim) 与 27.04 (Tenacious beta) 通道（默认仍锁定 LTS）
#                     - Alpine 稳定版补齐至最新 3.24 / 3.25，新增 3.25 → edge 滚动通道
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
SCRIPT_VERSION="4.1.0"
SCRIPT_NAME="distro_upgrade.sh"
SCRIPT_DATE="2026-12-19"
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
    [sid]="sid"
)
declare -A DEBIAN_STATUS=(
    [8]="archived"      [9]="archived"      [10]="archived"
    [11]="oldoldstable" [12]="oldstable"    [13]="stable"       [14]="testing"
    [sid]="unstable"
)
declare -A DEBIAN_NEXT=(
    [8]="9"  [9]="10"  [10]="11"  [11]="12"  [12]="13"
)

declare -A UBUNTU_CODENAME=(
    [20.04]="focal"     [22.04]="jammy"     [24.04]="noble"
    [24.10]="oracular"  [25.04]="plucky"    [25.10]="questing"
    [26.04]="resolute"  [26.10]="stonking"  [27.04]="tenacious"
)
declare -A UBUNTU_STATUS=(
    [20.04]="oldlts"    [22.04]="oldlts"    [24.04]="lts"
    [24.10]="interim"   [25.04]="interim"   [25.10]="interim"
    [26.04]="lts"       [26.10]="interim"   [27.04]="beta"
)
# 默认稳定通道仅走 LTS 相邻升级
declare -A UBUNTU_NEXT=(
    [20.04]="22.04" [22.04]="24.04" [24.04]="26.04"
)
# 启用 --allow-testing / --allow-beta 后支持的过渡版与开发/Beta 升级路径
declare -A UBUNTU_BETA_NEXT=(
    [20.04]="22.04" [22.04]="24.04" [24.04]="26.04"
    [24.10]="25.04" [25.04]="25.10" [25.10]="26.04"
    [26.04]="26.10" [26.10]="27.04"
)

declare -A ALPINE_STATUS=(
    [3.18]="eol"       [3.19]="oldstable" [3.20]="oldstable"
    [3.21]="oldstable" [3.22]="oldstable" [3.23]="oldstable"
    [3.24]="oldstable" [3.25]="stable"    [edge]="beta"
)
declare -A ALPINE_NEXT=(
    [3.19]="3.20" [3.20]="3.21" [3.21]="3.22"
    [3.22]="3.23" [3.23]="3.24" [3.24]="3.25"
)

declare -A EL_STATUS=(
    [8]="oldstable" [9]="stable" [10]="stable"
)
declare -A EL_NEXT=(
    [8]="9" [9]="10"
)

# ── [Module: 10_ui.sh] ──────────────────────────────────────────────────

# ── 颜色与终端能力初始化（遵循 NO_COLOR 与非 TTY 自动去色）──────────────────
RED=""
GREEN=""
YELLOW=""
BLUE=""
PURPLE=""
CYAN=""
BOLD=""
DIM=""
NC=""

init_colors() {
    if [[ "${NO_COLOR_FLAG:-0}" == "1" || -n "${NO_COLOR:-}" || ! -t 2 ]]; then
        RED=""
        GREEN=""
        YELLOW=""
        BLUE=""
        PURPLE=""
        CYAN=""
        BOLD=""
        DIM=""
        NC=""
    else
        RED='\033[0;31m'
        GREEN='\033[0;32m'
        YELLOW='\033[1;33m'
        BLUE='\033[0;34m'
        PURPLE='\033[0;35m'
        CYAN='\033[0;36m'
        BOLD='\033[1m'
        DIM='\033[2m'
        NC='\033[0m'
    fi
}
init_colors

ui_term_width() {
    local cols=72
    if [[ -t 2 ]] && command -v tput >/dev/null 2>&1; then
        cols=$(tput cols 2>/dev/null || echo 72)
    fi
    [[ "$cols" =~ ^[0-9]+$ ]] || cols=72
    (( cols < 56 )) && cols=56
    (( cols > 84 )) && cols=84
    echo "$cols"
}

ui_hr() {
    local ch="${1:-─}"
    local width
    width=$(ui_term_width)
    local line=""
    local i
    for (( i = 0; i < width; i++ )); do
        line+="$ch"
    done
    printf '%b%s%b\n' "${DIM}" "$line" "${NC}" >&2
}

ui_section() {
    local title="$1"
    printf '\n%b── %s%b\n' "${BOLD}${CYAN}" "$title" "${NC}" >&2
    ui_hr "─"
}

ui_panel_hr() {
    local ch="${1:-─}"
    local width
    width=$(ui_term_width)
    local line=""
    local i
    for (( i = 0; i < width; i++ )); do
        line+="$ch"
    done
    printf '%b%s%b\n' "${DIM}" "$line" "${NC}"
}

ui_panel_title() {
    local title="$1"
    printf '\n%b── %s%b\n' "${BOLD}${CYAN}" "$title" "${NC}"
    ui_panel_hr "─"
}

format_duration() {
    local total="$1"
    if (( total < 60 )); then
        printf '%ds' "$total"
    else
        printf '%dm %ds' $((total / 60)) $((total % 60))
    fi
}

ui_stage_start() {
    local idx="$1"
    local total="$2"
    local title="$3"
    CURRENT_STAGE_START_TS="$(date +%s)"
    printf '\n%b[%s/%s] %s%b\n' "${BOLD}${BLUE}" "$idx" "$total" "$title" "${NC}" >&2
    ui_hr "─"
}

ui_stage_done() {
    local label="$1"
    local now elapsed
    now="$(date +%s)"
    elapsed=$(( now - CURRENT_STAGE_START_TS ))
    (( elapsed < 0 )) && elapsed=0
    log_success "${label} ($(format_duration "$elapsed"))"
}

ui_badge() {
    local level="$1"
    local key="$2"
    local val="$3"
    local color="$NC"
    case "$level" in
        OK)   color="$GREEN" ;;
        WARN) color="$YELLOW" ;;
        FAIL) color="$RED" ;;
        SKIP) color="$DIM" ;;
        INFO) color="$CYAN" ;;
    esac
    printf '  %b[%-4s]%b %-14s %s\n' "$color" "$level" "$NC" "${key}:" "$val"
}

# ── 日志函数（统一写 stderr，避免污染命令替换）────────────────────────────────
log_info()    { printf '%b[INFO]%b    %s - %s\n' "${BLUE}" "${NC}" "$(date '+%H:%M:%S')" "$1" >&2; }
log_success() { printf '%b[SUCCESS]%b %s - %s\n' "${GREEN}" "${NC}" "$(date '+%H:%M:%S')" "$1" >&2; }
log_warning() { printf '%b[WARNING]%b %s - %s\n' "${YELLOW}" "${NC}" "$(date '+%H:%M:%S')" "$1" >&2; }
log_error()   { printf '%b[ERROR]%b   %s - %s\n' "${RED}" "${NC}" "$(date '+%H:%M:%S')" "$1" >&2; }
log_debug()   {
    if [[ "${DEBUG:-0}" == "1" ]]; then
        printf '%b[DEBUG]%b   %s - %s\n' "${PURPLE}" "${NC}" "$(date '+%H:%M:%S')" "$1" >&2
    fi
}

# ── 安全交互输入（无可用 /dev/tty 时优雅降级，如 cron / systemd 自动化环境）──
has_controlling_tty() {
    # /dev/tty 节点通常存在，但在 cron / systemd / 无控制终端容器中打开会返回 ENXIO
    [[ -e /dev/tty ]] && ( : </dev/tty >/dev/tty ) 2>/dev/null
}

# 用法: safe_read "提示文本" [默认值] [line|char]
safe_read() {
    local prompt="$1"
    local default="${2:-}"
    local mode="${3:-line}"
    REPLY="$default"

    if has_controlling_tty; then
        if [[ "$mode" == "char" ]]; then
            read -r -n 1 -p "$prompt" REPLY </dev/tty 2>/dev/null || REPLY="$default"
            echo >/dev/tty 2>/dev/null || echo
        else
            read -r -p "$prompt" REPLY </dev/tty 2>/dev/null || REPLY="$default"
        fi
    elif [[ -t 0 ]]; then
        if [[ "$mode" == "char" ]]; then
            read -r -n 1 -p "$prompt" REPLY || REPLY="$default"
            echo
        else
            read -r -p "$prompt" REPLY || REPLY="$default"
        fi
    else
        log_warning "无交互终端，使用默认值: ${default:-无}"
        REPLY="$default"
    fi
}

# ── 用户交互确认 ──────────────────────────────────────────────────────────────
get_user_confirmation() {
    local prompt="$1"
    local response=""
    while true; do
        safe_read "$prompt"
        response="$REPLY"
        case "$response" in
            [Yy][Ee][Ss]) return 0 ;;
            [Nn][Oo]|"")  return 1 ;;
            *) echo "请输入 'YES' 确认，或 'no'/回车取消" >&2 ;;
        esac
    done
}

# ── 自适应左引导线启动横幅（兼容中英文混排与窄屏 VNC）─────────────────────────
show_project_intro_banner() {
    local mode="$1"
    local plan="$2"

    [[ "$INTRO_BANNER_SHOWN" == "1" ]] && return 0

    printf '\n' >&2
    ui_hr "═"
    printf '%b│ %s v%s (%s)%b\n' "${BOLD}${CYAN}" "${PROJECT_NAME}" "${SCRIPT_VERSION}" "${SCRIPT_DATE}" "${NC}" >&2
    printf '%b│ %s%b\n' "${DIM}" "${PROJECT_SUBTITLE}" "${NC}" >&2
    ui_hr "─"
    cat >&2 << EOF
│ 项目主页: https://github.com/everett7623/DistroLift
│ 稳定通道: Debian 11→13 | Ubuntu LTS 20.04→26.04 | Alpine 3.19→3.25 | Rocky/Alma 8→10
│ 测试/Beta: Debian 14(Forky)/sid | Ubuntu 26.10/27.04(Beta) | Alpine edge（需 --allow-beta）
│ 当前模式: ${mode}
│ 执行计划: ${plan}
│
│ 核心保障:
│   • 严格相邻大版本逐级升级，不跨代跳级
│   • 切源前硬门控：APT 锁、容量、Swap、dpkg、initramfs、/usr-merge、注入检测
│   • 升级前预下载解耦 (--download-only)，断网不留半升级状态
│   • 自动备份主源、附加源、网络/Netplan/DNS 配置并生成 RESTORE_GUIDE.txt
│   • 事务内不写 MBR；完成后仅对唯一 BIOS 盘做受控 GRUB 写入
│
│ 继续前必须确认:
│   1. 已创建 VPS / 云盘整机快照
│   2. 已单独备份数据库、业务文件、密钥和关键配置
│   3. 已准备 VNC / 串口 / 云厂商带外控制台（以防 SSH 中断）
│   4. 已确认核心业务与第三方软件兼容目标系统版本
│   5. 接受升级期间服务中断、网络变更或需控制台救援的风险
│
│ 提示:
│   • 先做只读深度预检: sudo bash ${SCRIPT_NAME} --preflight
│   • 模拟升级预览变更: sudo bash ${SCRIPT_NAME} --dry-run
│   • 升至测试/Beta版: sudo bash ${SCRIPT_NAME} --allow-beta
EOF
    ui_hr "═"
    printf '\n' >&2

    INTRO_BANNER_SHOWN=1
}

show_startup_risk_banner() {
    local distro="$1"
    local current="$2"
    local target="$3"
    local target_name="$4"

    confirm_startup_risk "升级确认" "${distro} ${current} -> ${target} (${target_name})"
}

confirm_startup_risk() {
    local mode="$1"
    local plan="$2"

    [[ "$STARTUP_RISK_CONFIRMED" == "1" ]] && return 0

    show_project_intro_banner "$mode" "$plan"

    if [[ "${FORCE:-0}" == "1" ]]; then
        log_warning "强制模式 (--force) 已跳过启动风险确认；请确认快照、备份和控制台访问已就绪"
        STARTUP_RISK_CONFIRMED=1
        return 0
    fi

    if [[ "${ASSUME_YES:-0}" == "1" ]]; then
        log_warning "自动确认模式 (--yes) 已确认启动风险（Debian testing 仍需二次确认）"
        STARTUP_RISK_CONFIRMED=1
        return 0
    fi

    if ! has_controlling_tty && [[ ! -t 0 ]]; then
        log_error "无交互终端，无法完成启动风险确认"
        log_error "如已确认快照、业务备份和控制台可用，可在自动化任务中显式使用 --yes 或 --force"
        exit 1
    fi

    safe_read "输入 YES 表示已理解风险并继续升级，直接回车取消: " ""
    if [[ "$REPLY" != "YES" ]]; then
        log_info "已取消升级；请完成快照、备份和控制台准备后再运行"
        exit 0
    fi

    STARTUP_RISK_CONFIRMED=1
}

show_initial_startup_banner() {
    local plan="自动检测当前系统版本，并执行相邻稳定版升级"
    if [[ "${DRY_RUN:-0}" == "1" ]]; then
        plan="模拟模式 (--dry-run)：仅检查和演练升级计划，不修改系统软件源与包"
    elif [[ "${STABLE_ONLY:-1}" == "0" ]]; then
        plan="自动检测当前系统版本；已启用测试/Beta通道（Debian 14/sid、Ubuntu 26.10/27.04、Alpine edge，需二次确认）"
    fi

    confirm_startup_risk "启动确认" "$plan"
}

show_upgrade_summary_card() {
    local distro="$1"
    local from_ver="$2"
    local to_ver="$3"
    local to_name="$4"
    local backup_dir="$5"
    local total_elapsed=$(( $(date +%s) - SCRIPT_START_TS ))
    (( total_elapsed < 0 )) && total_elapsed=0

    printf '\n' >&2
    ui_hr "═"
    printf '%b│ 升级完成总结: %s %s → %s (%s)%b\n' "${BOLD}${GREEN}" "$distro" "$from_ver" "$to_ver" "$to_name" "${NC}" >&2
    ui_hr "─"
    printf '│   • 总耗时      : %s\n' "$(format_duration "$total_elapsed")" >&2
    printf '│   • 当前运行内核: %s\n' "$(uname -r 2>/dev/null || echo '未知')" >&2
    printf '│   • 配置备份目录: %s\n' "${backup_dir:-无}" >&2
    printf '│   • 恢复指引文件: %s\n' "${backup_dir:+${backup_dir}/RESTORE_GUIDE.txt}" >&2
    printf '│   • 已禁用附加源: %d 个\n' "${#DISABLED_EXTRA_SOURCES[@]}" >&2
    if [[ "${BOOTLOADER_ACTION_REQUIRED:-0}" == "1" ]]; then
        printf '%b│   • 引导器状态  : 待人工修复（重启前必须执行 %s --fix-grub）%b\n' "${RED}" "$0" "${NC}" >&2
    else
        printf '%b│   • 引导器状态  : 正常%b\n' "${GREEN}" "${NC}" >&2
    fi
    printf '│   • 建议下一步  : 重启验证服务正常后可运行 sudo bash %s --cleanup\n' "${SCRIPT_NAME}" >&2
    ui_hr "═"
}

# ── 帮助信息 ──────────────────────────────────────────────────────────────────
show_help() {
    cat << EOF
${PROJECT_NAME} v${SCRIPT_VERSION} (${SCRIPT_DATE}) — ${PROJECT_SUBTITLE}

用法: $0 [选项]

动作模式（每次仅可指定一个）:
  -h, --help                显示此帮助
  -v, --version             显示当前系统版本与发行版状态
  -c, --check               仪表盘式检查系统状态与可用升级
  --preflight               升级前深度预检（不切换软件源）
  --dry-run                 模拟升级流程与变更预估（不修改系统）
  --menu                    打开交互式操作菜单
  --fix-only                修复 APT/dpkg、依赖与 GRUB 配置，不升级
  --fix-grub                显式执行 GRUB 引导修复（支持 UEFI/BIOS）
  --cleanup                 清理升级后的旧内核、废弃包与残留配置
  --report                  生成脱敏系统诊断报告，便于排障和反馈
  --self-update             安全自更新（固定标签双源 SHA-256 校验）

控制与网络选项:
  -d, --debug               启用调试日志
  --yes                     跳过启动风险与稳定版确认（仍保留 testing 二次确认）
  --force                   跳过全部交互确认（含 testing，慎用）
  --require-confirm         稳定版相邻升级也要求逐次人工确认
  --auto-reboot             升级成功后自动重启（需提前确认带外控制台）
  --stable-only             仅升级到稳定版/LTS（默认，跳过测试与 Beta 版本）
  --allow-testing           允许升级到测试/Beta/新版本通道（二次 YES 确认）
  --allow-beta              --allow-testing 的别名，启用各发行版 Beta/新版本通道
  --mirror <name>           指定镜像源: cn|tuna|ustc|auto（也支持 --mirror=cn）
  --sources-format <fmt>    APT 源格式: auto|list|deb822（默认 auto）
  --ipv4 / --ipv6           强制使用 IPv4 或 IPv6 下载与更新
  --no-color                禁用 ANSI 彩色输出（同时遵循 NO_COLOR 环境变量）

支持的升级路径:
  • Debian      : 11 (Bullseye) → 12 (Bookworm) → 13 (Trixie) [stable]
                  → 14 (Forky) [testing] → sid [unstable]（需 --allow-beta）
  • Ubuntu      : LTS 20.04 (Focal) → 22.04 (Jammy) → 24.04 (Noble) → 26.04 (Resolute)
                  过渡/Beta: 24.10~25.10 → 26.04 → 26.10 (Stonking) → 27.04 (Tenacious)（需 --allow-beta）
  • Alpine Linux: 3.19 → 3.20 → 3.21 → 3.22 → 3.23 → 3.24 → 3.25 [stable]
                  → edge [rolling beta]（需 --allow-beta）
  • Rocky / Alma: 8 → 9 → 10（通过官方 ELevate / Leapp 离线升级编排）

常用示例:
  sudo bash $SCRIPT_NAME --check
  sudo bash $SCRIPT_NAME --preflight
  sudo bash $SCRIPT_NAME --dry-run
  sudo bash $SCRIPT_NAME --mirror=auto --ipv4
  sudo bash $SCRIPT_NAME --menu
  sudo bash $SCRIPT_NAME --cleanup
  sudo bash $SCRIPT_NAME --report
EOF
}

# ── 交互式操作菜单 (--menu) ──────────────────────────────────────────────────
show_interactive_menu() {
    if ! has_controlling_tty && [[ ! -t 0 ]]; then
        log_error "--menu 需要交互式终端"
        return 1
    fi

    ui_section "${PROJECT_NAME} v${SCRIPT_VERSION} 交互式菜单"
  cat >&2 << 'EOF'
  1. 检查系统与可升级版本 (--check)
  2. 升级前深度预检 (--preflight)
  3. 模拟升级预览 (--dry-run)
  4. 执行相邻稳定版升级 (--stable-only)
  5. 升级到测试 / Beta 新版本 (--allow-beta)
  6. 升级后系统清理 (--cleanup)
  7. 仅修复系统依赖与配置 (--fix-only)
  8. 专项修复 GRUB 引导 (--fix-grub)
  9. 生成脱敏诊断报告 (--report)
  10. 检查并更新脚本 (--self-update)
  0. 退出
EOF
    ui_hr "─"
    safe_read "请选择操作编号 [0-10]: " "0"
    case "$REPLY" in
        1)  echo "check" ;;
        2)  echo "preflight" ;;
        3)  echo "dry-run" ;;
        4)  echo "upgrade" ;;
        5)  echo "upgrade-beta" ;;
        6)  echo "cleanup" ;;
        7)  echo "fix-only" ;;
        8)  echo "fix-grub" ;;
        9)  echo "report" ;;
        10) echo "self-update" ;;
        0|"") echo "exit" ;;
        *)
            log_error "无效编号: $REPLY"
            echo "exit"
            ;;
    esac
}

# ── [Module: 20_sys.sh] ──────────────────────────────────────────────────

# ── Locale 初始化（优先 C.UTF-8，回退 C，消除 Perl locale 警告）──────────────
setup_locale() {
    if command -v locale >/dev/null 2>&1 && locale -a 2>/dev/null | grep -qiE '^C\.UTF-?8$'; then
        export LC_ALL=C.UTF-8 LANG=C.UTF-8
    else
        export LC_ALL=C LANG=C
    fi
}

# ── 发行版与版本探测 ──────────────────────────────────────────────────────────
get_os_id() {
    if [[ -f /etc/os-release ]]; then
        grep "^ID=" /etc/os-release 2>/dev/null | head -n 1 | cut -d'=' -f2 | tr -d '"'\''[:space:]'
    fi
}

get_os_family() {
    local os_id="${1:-$(get_os_id)}"
    case "$os_id" in
        debian|ubuntu)     echo "apt" ;;
        alpine)            echo "alpine" ;;
        rocky|almalinux)   echo "el" ;;
        *)                 echo "unknown" ;;
    esac
}

get_distro_display_name() {
    local os_id="${1:-$(get_os_id)}"
    case "$os_id" in
        debian)    echo "Debian" ;;
        ubuntu)    echo "Ubuntu" ;;
        alpine)    echo "Alpine Linux" ;;
        rocky)     echo "Rocky Linux" ;;
        almalinux) echo "AlmaLinux" ;;
        *)         echo "${os_id:-Unknown}" ;;
    esac
}

get_version_info() {
    local version="$1"
    local os_id="${2:-$(get_os_id)}"
    local codename status

    case "$os_id" in
        ubuntu)
            codename="${UBUNTU_CODENAME[$version]:-unknown}"
            status="${UBUNTU_STATUS[$version]:-unsupported}"
            echo "${codename}|${status}"
            return
            ;;
        alpine)
            status="${ALPINE_STATUS[$version]:-unsupported}"
            if [[ "$version" == "edge" ]]; then
                echo "edge|${status}"
            else
                echo "v${version}|${status}"
            fi
            return
            ;;
        rocky|almalinux)
            status="${EL_STATUS[$version]:-unsupported}"
            echo "el${version}|${status}"
            return
            ;;
        *)
            codename="${DEBIAN_CODENAME[$version]:-unknown}"
            status="${DEBIAN_STATUS[$version]:-unknown}"
            echo "${codename}|${status}"
            ;;
    esac
}

get_next_version() {
    local version="$1"
    local os_id="${2:-$(get_os_id)}"

    case "$os_id" in
        ubuntu)
            if [[ "${STABLE_ONLY:-1}" == "0" ]]; then
                echo "${UBUNTU_BETA_NEXT[$version]:-}"
            else
                echo "${UBUNTU_NEXT[$version]:-}"
            fi
            return
            ;;
        alpine)
            if [[ "$version" == "3.25" ]]; then
                [[ "${STABLE_ONLY:-1}" == "1" ]] && echo "" || echo "edge"
                return
            fi
            echo "${ALPINE_NEXT[$version]:-}"
            return
            ;;
        rocky|almalinux)
            echo "${EL_NEXT[$version]:-}"
            return
            ;;
    esac

    local nxt="${DEBIAN_NEXT[$version]:-}"
    # Debian 13 → 14 (testing) 与 14 → sid (unstable) 受 STABLE_ONLY 门控
    if [[ "$version" == "13" ]]; then
        [[ "${STABLE_ONLY:-1}" == "1" ]] && echo "" || echo "14"
        return
    fi
    if [[ "$version" == "14" ]]; then
        [[ "${STABLE_ONLY:-1}" == "1" ]] && echo "" || echo "sid"
        return
    fi
    echo "$nxt"
}

get_current_version() {
    local version_id=""
    local os_id
    os_id=$(get_os_id)

    log_debug "开始检测系统版本 (os_id=${os_id:-unknown})..."

    case "$os_id" in
        ubuntu)
            if [[ -f /etc/os-release ]]; then
                version_id=$(grep "^VERSION_ID=" /etc/os-release 2>/dev/null \
                    | head -n 1 | cut -d'=' -f2 | tr -d '"'\''[:space:]' || true)
            fi
            if [[ -z "$version_id" || ! "$version_id" =~ ^[0-9]+\.[0-9]+$ ]] \
               && command -v lsb_release >/dev/null 2>&1; then
                local uv
                uv=$(lsb_release -rs 2>/dev/null | tr -d '[:space:]' || true)
                [[ "$uv" =~ ^[0-9]+\.[0-9]+$ ]] && version_id="$uv"
            fi
            if [[ -z "$version_id" || ! "$version_id" =~ ^[0-9]+\.[0-9]+$ ]]; then
                log_error "无法确定 Ubuntu 版本"
                echo ""
                return 1
            fi
            echo "$version_id"
            return 0
            ;;
        alpine)
            local raw_alpine=""
            if [[ -f /etc/alpine-release ]]; then
                raw_alpine=$(tr -d '[:space:]' </etc/alpine-release 2>/dev/null || true)
            elif [[ -f /etc/os-release ]]; then
                raw_alpine=$(grep "^VERSION_ID=" /etc/os-release 2>/dev/null \
                    | head -n 1 | cut -d'=' -f2 | tr -d '"'\''[:space:]' || true)
            fi
            if [[ "$raw_alpine" == *"_alpha"* || "$raw_alpine" == *"_beta"* || "$raw_alpine" == *"_git"* || "$raw_alpine" == "edge" ]]; then
                echo "edge"
                return 0
            fi
            if [[ "$raw_alpine" =~ ^([0-9]+\.[0-9]+) ]]; then
                echo "${BASH_REMATCH[1]}"
                return 0
            fi
            log_error "无法确定 Alpine Linux 版本"
            echo ""
            return 1
            ;;
        rocky|almalinux)
            local raw_el=""
            if [[ -f /etc/os-release ]]; then
                raw_el=$(grep "^VERSION_ID=" /etc/os-release 2>/dev/null \
                    | head -n 1 | cut -d'=' -f2 | tr -d '"'\''[:space:]' || true)
            fi
            if [[ "$raw_el" =~ ^([0-9]+) ]]; then
                echo "${BASH_REMATCH[1]}"
                return 0
            fi
            log_error "无法确定 ${os_id} 版本"
            echo ""
            return 1
            ;;
    esac

    # Debian 多策略容错检测
    if [[ -f /etc/os-release ]]; then
        version_id=$(grep "^VERSION_ID=" /etc/os-release 2>/dev/null \
            | head -n 1 | cut -d'=' -f2 | tr -d '"'\''[:space:]' || true)
    fi

    if [[ -z "$version_id" || ! "$version_id" =~ ^([0-9]+|sid)$ ]] \
       && [[ -f /etc/debian_version ]]; then
        local dv
        dv=$(cat /etc/debian_version 2>/dev/null || true)
        case "$dv" in
            8.*|jessie*)    version_id="8"  ;;
            9.*|stretch*)   version_id="9"  ;;
            10.*|buster*)   version_id="10" ;;
            11.*|bullseye*) version_id="11" ;;
            12.*|bookworm*) version_id="12" ;;
            13.*|trixie*)   version_id="13" ;;
            14.*|forky*)    version_id="14" ;;
            *sid*|unstable) version_id="sid" ;;
        esac
    fi

    if [[ -z "$version_id" || ! "$version_id" =~ ^([0-9]+|sid)$ ]] \
       && [[ -f /etc/os-release ]]; then
        local vc
        vc=$(grep "^VERSION_CODENAME=" /etc/os-release 2>/dev/null \
            | head -n 1 | cut -d'=' -f2 | tr -d '"'\''[:space:]' || true)
        case "$vc" in
            forky) version_id="14" ;;
            sid)   version_id="sid" ;;
        esac
    fi

    if [[ -z "$version_id" || ! "$version_id" =~ ^([0-9]+|sid)$ ]] \
       && command -v lsb_release >/dev/null 2>&1; then
        local lv
        lv=$(lsb_release -rs 2>/dev/null | cut -d. -f1 || true)
        [[ "$lv" =~ ^[0-9]+$ ]] && version_id="$lv"
    fi

    if [[ -z "$version_id" || ! "$version_id" =~ ^([0-9]+|sid)$ ]] \
       && command -v apt-cache >/dev/null 2>&1; then
        local ap
        ap=$(apt-cache policy base-files 2>/dev/null | head -20 || true)
        if   grep -q "bookworm" <<<"$ap"; then version_id="12"
        elif grep -q "bullseye" <<<"$ap"; then version_id="11"
        elif grep -q "buster"   <<<"$ap"; then version_id="10"
        elif grep -q "stretch"  <<<"$ap"; then version_id="9"
        elif grep -q "jessie"   <<<"$ap"; then version_id="8"
        elif grep -q "trixie"   <<<"$ap"; then version_id="13"
        elif grep -q "forky"    <<<"$ap"; then version_id="14"
        elif grep -q "unstable" <<<"$ap"; then version_id="sid"
        fi
    fi

    if [[ -z "$version_id" || ! "$version_id" =~ ^([0-9]+|sid)$ ]]; then
        log_error "无法确定 Debian 版本"
        echo ""
        return 1
    fi

    echo "$version_id"
}

# ── 容器与虚拟化检测 ──────────────────────────────────────────────────────────
is_container() {
    if command -v systemd-detect-virt >/dev/null 2>&1; then
        systemd-detect-virt --container >/dev/null 2>&1 && return 0
    fi
    [[ -f /.dockerenv || -f /run/.containerenv ]] && return 0
    grep -qE 'docker|lxc|container|kubepods' /proc/1/environ 2>/dev/null && return 0
    [[ -d /proc/vz || -d /proc/bc ]] && return 0
    return 1
}

detect_virt_type() {
    if command -v systemd-detect-virt >/dev/null 2>&1; then
        local v
        v=$(systemd-detect-virt 2>/dev/null || true)
        [[ -n "$v" && "$v" != "none" ]] && { echo "$v"; return; }
    fi
    if is_container; then
        echo "container"
    else
        echo "vm/bare-metal"
    fi
}

# ── 权限检测与 sudo 凭据保活（避免长耗时升级中途超时）────────────────────────
start_sudo_keepalive() {
    [[ -n "$USE_SUDO" ]] || return 0
    [[ -z "${SUDO_KEEPALIVE_PID:-}" ]] || return 0
    (
        while true; do
            sleep 55
            sudo -n true 2>/dev/null || exit 0
        done
    ) &
    SUDO_KEEPALIVE_PID="$!"
}

stop_sudo_keepalive() {
    if [[ -n "${SUDO_KEEPALIVE_PID:-}" ]]; then
        kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
        wait "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
        SUDO_KEEPALIVE_PID=""
    fi
}

check_root() {
    if [[ $EUID -eq 0 ]]; then
        USE_SUDO=""
    else
        if ! command -v sudo >/dev/null 2>&1; then
            log_error "当前不是 root 且未安装 sudo，请切换到 root 后重试"
            exit 1
        fi
        sudo -n true 2>/dev/null || sudo -v
        USE_SUDO="sudo"
        start_sudo_keepalive
    fi
}

# ── 统一 HTTP 探测与下载封装（支持 wget / curl 回退与 --ipv4 / --ipv6）──────
http_probe_url() {
    local url="$1"
    local timeout="${2:-8}"
    local ip_flag=()

    if command -v curl >/dev/null 2>&1; then
        [[ "$IP_VERSION" == "4" ]] && ip_flag=(-4)
        [[ "$IP_VERSION" == "6" ]] && ip_flag=(-6)
        curl -fsS --connect-timeout "$timeout" --max-time "$timeout" -I "${ip_flag[@]}" "$url" >/dev/null 2>&1
        return $?
    elif command -v wget >/dev/null 2>&1; then
        [[ "$IP_VERSION" == "4" ]] && ip_flag=(-4)
        [[ "$IP_VERSION" == "6" ]] && ip_flag=(-6)
        wget -q --timeout="$timeout" --tries=1 --spider "${ip_flag[@]}" "$url" 2>/dev/null
        return $?
    fi
    return 1
}

http_download_file() {
    local url="$1"
    local dest="$2"
    local timeout="${3:-30}"
    local ip_flag=()

    if command -v wget >/dev/null 2>&1; then
        [[ "$IP_VERSION" == "4" ]] && ip_flag=(-4)
        [[ "$IP_VERSION" == "6" ]] && ip_flag=(-6)
        wget -q --https-only --secure-protocol=TLSv1_2 --timeout="$timeout" --tries=2 \
            "${ip_flag[@]}" -O "$dest" "$url" 2>/dev/null
        return $?
    elif command -v curl >/dev/null 2>&1; then
        [[ "$IP_VERSION" == "4" ]] && ip_flag=(-4)
        [[ "$IP_VERSION" == "6" ]] && ip_flag=(-6)
        curl -fsSL --proto '=https' --tlsv1.2 --connect-timeout "$timeout" --max-time "$timeout" \
            "${ip_flag[@]}" -o "$dest" "$url" 2>/dev/null
        return $?
    fi
    return 127
}

# ── 镜像自动测速选优 (--mirror auto) 与配置 ──────────────────────────────────
auto_select_mirror() {
    local os_id="${1:-$(get_os_id)}"
    local best_mirror="default"
    local best_ms=999999
    local m url start_ns end_ns elapsed_ms

    log_info "正在测速探测最佳镜像源..."
    for m in default cn tuna ustc; do
        case "$os_id" in
            ubuntu)
                case "$m" in
                    default) url="http://archive.ubuntu.com/ubuntu/" ;;
                    cn)      url="http://mirrors.aliyun.com/ubuntu/" ;;
                    tuna)    url="http://mirrors.tuna.tsinghua.edu.cn/ubuntu/" ;;
                    ustc)    url="http://mirrors.ustc.edu.cn/ubuntu/" ;;
                esac
                ;;
            alpine)
                case "$m" in
                    default) url="https://dl-cdn.alpinelinux.org/alpine/" ;;
                    cn)      url="https://mirrors.aliyun.com/alpine/" ;;
                    tuna)    url="https://mirrors.tuna.tsinghua.edu.cn/alpine/" ;;
                    ustc)    url="https://mirrors.ustc.edu.cn/alpine/" ;;
                esac
                ;;
            *)
                case "$m" in
                    default) url="http://deb.debian.org/debian/" ;;
                    cn)      url="http://mirrors.aliyun.com/debian/" ;;
                    tuna)    url="http://mirrors.tuna.tsinghua.edu.cn/debian/" ;;
                    ustc)    url="http://mirrors.ustc.edu.cn/debian/" ;;
                esac
                ;;
        esac

        start_ns=$(date +%s%3N 2>/dev/null || echo $(( $(date +%s) * 1000 )))
        if http_probe_url "$url" 3; then
            end_ns=$(date +%s%3N 2>/dev/null || echo $(( $(date +%s) * 1000 )))
            elapsed_ms=$(( end_ns - start_ns ))
            (( elapsed_ms < 0 )) && elapsed_ms=100
            log_debug "镜像测速 ${m}: ${elapsed_ms}ms (${url})"
            if (( elapsed_ms < best_ms )); then
                best_ms="$elapsed_ms"
                best_mirror="$m"
            fi
        fi
    done

    if (( best_ms < 999999 )); then
        log_success "自动选择镜像源: ${best_mirror} (${best_ms}ms)"
    else
        log_warning "所有候选镜像测速失败，回退默认官方源"
    fi
    MIRROR="$best_mirror"
}

set_mirror() {
    if [[ "${MIRROR:-default}" == "auto" ]]; then
        auto_select_mirror "$(get_os_id)"
    fi

    case "${MIRROR:-default}" in
        cn|china)
            MIRROR_BASE="http://mirrors.aliyun.com/debian"
            MIRROR_SECURITY="http://mirrors.aliyun.com/debian-security"
            log_info "使用阿里云镜像源"
            ;;
        tuna)
            MIRROR_BASE="http://mirrors.tuna.tsinghua.edu.cn/debian"
            MIRROR_SECURITY="http://mirrors.tuna.tsinghua.edu.cn/debian-security"
            log_info "使用清华大学镜像源"
            ;;
        ustc)
            MIRROR_BASE="http://mirrors.ustc.edu.cn/debian"
            MIRROR_SECURITY="http://mirrors.ustc.edu.cn/debian-security"
            log_info "使用中科大镜像源"
            ;;
        default)
            log_debug "使用默认官方软件源"
            ;;
        *)
            log_warning "未知镜像参数 '${MIRROR}'，回退到官方源（支持: cn|tuna|ustc|auto）"
            MIRROR="default"
            ;;
    esac
}

# ── VPS 资源门槛与文件系统/容器感知的临时 Swap ──────────────────────────────
get_mem_total_mb() {
    if command -v free >/dev/null 2>&1; then
        free -m 2>/dev/null | awk 'NR==2{print int($2)}' || echo 0
    elif [[ -r /proc/meminfo ]]; then
        awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo 2>/dev/null || echo 0
    else
        echo 0
    fi
}

get_swap_total_mb() {
    if command -v free >/dev/null 2>&1; then
        free -m 2>/dev/null | awk 'NR==3{print int($2)}' || echo 0
    elif [[ -r /proc/meminfo ]]; then
        awk '/^SwapTotal:/ {print int($2 / 1024)}' /proc/meminfo 2>/dev/null || echo 0
    else
        echo 0
    fi
}

get_available_mb() {
    local mount_point="$1"
    df -Pm "$mount_point" 2>/dev/null | awk 'NR==2{print int($4)}' || echo 0
}

get_fs_type() {
    local target="$1"
    if command -v findmnt >/dev/null 2>&1; then
        findmnt -n -o FSTYPE --target "$target" 2>/dev/null || true
        return
    fi
    df -PT "$target" 2>/dev/null | awk 'NR==2{print $2}' || true
}

calculate_temp_swap_mb() {
    local mem_total swap_total combined needed
    mem_total=$(get_mem_total_mb)
    swap_total=$(get_swap_total_mb)
    combined=$((mem_total + swap_total))

    if (( mem_total == 0 )); then
        echo 0
        return
    fi

    if (( mem_total >= LOW_MEM_MB || combined >= TARGET_COMBINED_MEM_SWAP_MB )); then
        echo 0
        return
    fi

    needed=$((TARGET_COMBINED_MEM_SWAP_MB - combined))
    (( needed < 512 )) && needed=512
    (( needed > MAX_TEMP_SWAP_MB )) && needed="$MAX_TEMP_SWAP_MB"
    echo "$needed"
}

check_upgrade_capacity() {
    local os_id="${1:-$(get_os_id)}"
    local min_mem="$MIN_PHYSICAL_MEM_MB"
    local min_root="$MIN_ROOT_FREE_MB"

    if [[ "$os_id" == "alpine" ]]; then
        min_mem="$ALPINE_MIN_PHYSICAL_MEM_MB"
        min_root="$ALPINE_MIN_ROOT_FREE_MB"
    fi

    local mem_total swap_total combined root_avail needed
    mem_total=$(get_mem_total_mb)
    swap_total=$(get_swap_total_mb)
    root_avail=$(get_available_mb /)
    combined=$((mem_total + swap_total))

    log_info "资源检查: 内存 ${mem_total}MB，Swap ${swap_total}MB，根分区可用 ${root_avail}MB"

    if (( mem_total == 0 || root_avail == 0 )); then
        log_warning "无法完整读取内存或磁盘信息，继续使用保守升级流程"
        return 0
    fi

    if (( mem_total < min_mem )); then
        log_error "物理内存仅 ${mem_total}MB，低于 ${min_mem}MB 门槛"
        log_error "此类极低内存 VPS 不建议强行做发行版升级，请先扩容或迁移"
        return 1
    fi

    if (( root_avail < min_root )); then
        log_error "根分区可用空间仅 ${root_avail}MB，低于 ${min_root}MB 门槛"
        log_error "请先扩容磁盘或清理空间后再升级"
        return 1
    fi

    if ! is_container && has_separate_boot_mount; then
        local boot_avail
        boot_avail=$(get_available_mb /boot)
        if (( boot_avail > 0 && boot_avail < MIN_BOOT_FREE_MB )); then
            log_error "/boot 可用空间仅 ${boot_avail}MB，低于 ${MIN_BOOT_FREE_MB}MB 门槛"
            log_error "请先清理旧内核或扩容 /boot 后再升级"
            return 1
        elif (( boot_avail > 0 && boot_avail < RECOMMENDED_BOOT_FREE_MB )); then
            log_warning "/boot 可用空间 ${boot_avail}MB，低于推荐值 ${RECOMMENDED_BOOT_FREE_MB}MB"
        fi
    fi

    # Alpine 轻量无需强制 Swap；容器环境内核禁止 swapon，仅告警不强制预留 Swap 磁盘空间
    [[ "$os_id" == "alpine" ]] && return 0

    needed=$(calculate_temp_swap_mb)
    if (( needed > 0 )); then
        if is_container; then
            log_warning "容器环境无法由脚本创建临时 Swap（当前内存+Swap ${combined}MB）；建议先暂停高内存业务再升级"
            return 0
        fi
        if (( combined < MIN_COMBINED_MEM_SWAP_MB )); then
            log_warning "内存 + Swap 仅 ${combined}MB，升级时将尝试创建 ${needed}MB 临时 Swap"
        else
            log_warning "检测到低内存 VPS，升级时将尝试创建 ${needed}MB 临时 Swap 提升成功率"
        fi

        if (( root_avail < min_root + needed )); then
            log_error "创建临时 Swap 后根分区剩余空间不足，当前可用 ${root_avail}MB，需要至少 $((min_root + needed))MB"
            log_error "请先扩容或释放空间；不建议在此配置上强行升级"
            return 1
        fi
    fi
}

create_swap_backing_file() {
    local file="$1"
    local size_mb="$2"
    local fs_type="$3"
    local force_dd="${4:-0}"

    $USE_SUDO rm -f "$file" 2>/dev/null || true

    if [[ "$fs_type" == "btrfs" ]]; then
        # Btrfs Swap 文件必须禁用 CoW（chattr +C）并用 dd 连续写入
        $USE_SUDO truncate -s 0 "$file" 2>/dev/null || return 1
        if command -v chattr >/dev/null 2>&1; then
            $USE_SUDO chattr +C "$file" 2>/dev/null || true
        fi
        $USE_SUDO dd if=/dev/zero of="$file" bs=1M count="$size_mb" >/dev/null 2>&1
        return $?
    fi

    if (( force_dd == 0 )) && command -v fallocate >/dev/null 2>&1; then
        $USE_SUDO fallocate -l "${size_mb}M" "$file" 2>/dev/null && return 0
    fi
    $USE_SUDO dd if=/dev/zero of="$file" bs=1M count="$size_mb" >/dev/null 2>&1
}

prepare_temporary_swap() {
    local os_id="${1:-$(get_os_id)}"
    [[ "$os_id" == "alpine" ]] && return 0

    local needed mem_total swap_total combined root_avail fs_type
    needed=$(calculate_temp_swap_mb)
    (( needed <= 0 )) && return 0

    if is_container; then
        log_warning "容器环境跳过临时 Swap 创建（内核通常不允许 swapon）"
        return 0
    fi

    mem_total=$(get_mem_total_mb)
    swap_total=$(get_swap_total_mb)
    combined=$((mem_total + swap_total))
    root_avail=$(get_available_mb /)
    if (( root_avail < MIN_ROOT_FREE_MB + needed )); then
        log_error "根分区空间不足，无法安全创建 ${needed}MB 临时 Swap"
        return 1
    fi

    $USE_SUDO mkdir -p /var/tmp 2>/dev/null || true
    TEMP_SWAP_FILE="${TEMP_SWAP_FILE:-/var/tmp/distrolift-${RUN_ID}.swap}"
    fs_type=$(get_fs_type /var/tmp)

    case "$fs_type" in
        zfs|tmpfs|ramfs|overlay|nfs*)
            log_warning "/var/tmp 位于 ${fs_type} 文件系统，不支持文件 Swap，跳过临时 Swap 创建"
            return 0
            ;;
    esac

    log_info "创建 ${needed}MB 临时 Swap: $TEMP_SWAP_FILE (fs: ${fs_type:-unknown})"
    if ! create_swap_backing_file "$TEMP_SWAP_FILE" "$needed" "$fs_type" 0; then
        log_error "无法创建临时 Swap 文件: $TEMP_SWAP_FILE"
        return 1
    fi

    if ! $USE_SUDO chmod 600 "$TEMP_SWAP_FILE" \
      || ! $USE_SUDO mkswap "$TEMP_SWAP_FILE" >/dev/null 2>&1 \
      || ! $USE_SUDO swapon "$TEMP_SWAP_FILE" >/dev/null 2>&1; then
        # 部分旧内核/XFS 拒绝 fallocate 预分配文件，回退 dd 重试一次
        $USE_SUDO swapoff "$TEMP_SWAP_FILE" >/dev/null 2>&1 || true
        if [[ "$fs_type" != "btrfs" ]] \
           && create_swap_backing_file "$TEMP_SWAP_FILE" "$needed" "$fs_type" 1 \
           && $USE_SUDO chmod 600 "$TEMP_SWAP_FILE" \
           && $USE_SUDO mkswap "$TEMP_SWAP_FILE" >/dev/null 2>&1 \
           && $USE_SUDO swapon "$TEMP_SWAP_FILE" >/dev/null 2>&1; then
            TEMP_SWAP_CREATED=1
            log_success "临时 Swap 已启用（dd 回退模式），退出脚本时会自动关闭并删除"
            return 0
        fi

        $USE_SUDO swapoff "$TEMP_SWAP_FILE" >/dev/null 2>&1 || true
        $USE_SUDO rm -f "$TEMP_SWAP_FILE" 2>/dev/null || true
        if (( combined < MIN_COMBINED_MEM_SWAP_MB )); then
            log_error "临时 Swap 启用失败，当前内存 + Swap 仅 ${combined}MB，已停止升级"
            return 1
        fi
        log_warning "临时 Swap 启用失败，但当前内存 + Swap 为 ${combined}MB，继续保守升级"
        return 0
    fi

    TEMP_SWAP_CREATED=1
    log_success "临时 Swap 已启用，退出脚本时会自动关闭并删除"
}

cleanup_temporary_swap() {
    if [[ "$TEMP_SWAP_CREATED" == "1" && -n "$TEMP_SWAP_FILE" ]]; then
        log_info "关闭并删除临时 Swap: $TEMP_SWAP_FILE"
        $USE_SUDO swapoff "$TEMP_SWAP_FILE" >/dev/null 2>&1 || true
        $USE_SUDO rm -f "$TEMP_SWAP_FILE" 2>/dev/null || true
        TEMP_SWAP_CREATED=0
    fi
}

# ── 网络配置备份（含 Netplan / NetworkManager / DNS / cloud-init）───────────
save_network_config() {
    local backup_dir="/root/distrolift_backup_${RUN_ID}"
    log_debug "备份网络与系统配置到 $backup_dir"
    $USE_SUDO mkdir -p "$backup_dir/network"
    $USE_SUDO cp -a /etc/network/interfaces* "$backup_dir/network/" 2>/dev/null || true
    $USE_SUDO cp -a /etc/systemd/network/    "$backup_dir/network/" 2>/dev/null || true
    $USE_SUDO cp -a /etc/netplan/            "$backup_dir/network/" 2>/dev/null || true
    $USE_SUDO cp -a /etc/NetworkManager/system-connections/ "$backup_dir/network/" 2>/dev/null || true
    $USE_SUDO cp -a /etc/cloud/cloud.cfg.d/  "$backup_dir/network/" 2>/dev/null || true
    $USE_SUDO cp -a /etc/resolv.conf         "$backup_dir/network/resolv.conf.bak" 2>/dev/null || true

    if command -v ip >/dev/null 2>&1; then
        ip addr show  2>/dev/null | $USE_SUDO tee "$backup_dir/network/ip_addr_before.txt" >/dev/null || true
        ip route show 2>/dev/null | $USE_SUDO tee "$backup_dir/network/ip_route_before.txt" >/dev/null || true
        ip -o link show 2>/dev/null | awk -F': ' '{print $2}' | grep -v '^lo$' \
            | $USE_SUDO tee "$backup_dir/network/interface_names.txt" >/dev/null || true
    fi
    echo "$backup_dir"
}

write_restore_guide() {
    local backup_dir="$1"
    local distro="$2"
    local from_ver="$3"
    local to_ver="$4"
    local sources_bak="${5:-}"
    [[ -n "$backup_dir" ]] || return 0

    local guide="${backup_dir}/RESTORE_GUIDE.txt"
    {
        printf 'DistroLift v%s 升级恢复指引\n' "$SCRIPT_VERSION"
        printf '生成时间: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
        printf '升级路径: %s %s -> %s\n\n' "$distro" "$from_ver" "$to_ver"
        printf '1. 网络与 DNS 备份目录:\n   %s/network/\n' "$backup_dir"
        if [[ -n "$sources_bak" ]]; then
            printf '\n2. 原主软件源备份:\n   %s\n' "$sources_bak"
        fi
        printf '\n3. 本次暂时禁用的附加源 (%d 个):\n' "${#DISABLED_EXTRA_SOURCES[@]}"
        if (( ${#DISABLED_EXTRA_SOURCES[@]} > 0 )); then
            local s
            for s in "${DISABLED_EXTRA_SOURCES[@]}"; do
                printf '   - %s.disabled-by-distrolift\n' "$s"
            done
            printf '   恢复建议: 逐项确认软件源支持目标版本后，再改回原文件名并运行更新。\n'
        else
            printf '   (无)\n'
        fi
        printf '\n4. 常用排障命令:\n'
        printf '   ip addr show; ip route show; cat /etc/resolv.conf\n'
        printf '   sudo bash %s --fix-only\n' "$SCRIPT_NAME"
        printf '   sudo bash %s --fix-grub\n' "$SCRIPT_NAME"
    } | $USE_SUDO tee "$guide" >/dev/null 2>&1 || true
}

fix_network_config() {
    local backup_dir="$1"
    log_debug "核对网络接口（不会自动改名或重启网络服务）..."
    [[ -f "$backup_dir/network/interface_names.txt" ]] || return 0
    command -v ip >/dev/null 2>&1 || return 0

    local old_if
    while read -r old_if; do
        [[ -z "$old_if" ]] && continue
        ip link show "$old_if" >/dev/null 2>&1 \
            || log_warning "升级前的网络接口 $old_if 当前不存在，请在控制台核对 ${backup_dir}/network/"
    done < "$backup_dir/network/interface_names.txt"
}

# ── SSH / tmux 防呆检查与跨代重启状态追踪 ────────────────────────────────────
check_ssh_session() {
    if [[ -n "${SSH_CONNECTION:-}" && -z "${TMUX:-}" && -z "${STY:-}" ]]; then
        log_warning "检测到正在裸 SSH 会话中运行（未在 tmux / screen 内），断线可能中断升级"
        if command -v tmux >/dev/null 2>&1; then
            log_info "建议在 tmux 中运行: tmux new -s distrolift 'sudo bash $SCRIPT_NAME'"
        elif command -v screen >/dev/null 2>&1; then
            log_info "建议在 screen 中运行: screen -S distrolift sudo bash $SCRIPT_NAME"
        fi
    fi
}

get_current_boot_id() {
    if [[ -r /proc/sys/kernel/random/boot_id ]]; then
        tr -d '[:space:]' </proc/sys/kernel/random/boot_id 2>/dev/null || true
    fi
}

record_upgrade_state() {
    local os_id="$1"
    local from_ver="$2"
    local to_ver="$3"
    local boot_id
    boot_id=$(get_current_boot_id)
    $USE_SUDO mkdir -p "$(dirname "$STATE_FILE")" 2>/dev/null || return 0
    printf 'LAST_OS=%s\nLAST_FROM=%s\nLAST_TO=%s\nLAST_BOOT_ID=%s\nLAST_TIME=%s\n' \
        "$os_id" "$from_ver" "$to_ver" "$boot_id" "$(date '+%Y-%m-%dT%H:%M:%S')" \
        | $USE_SUDO tee "$STATE_FILE" >/dev/null 2>&1 || true
}

check_pending_reboot_state() {
    [[ -r "$STATE_FILE" ]] || return 0
    local cur_boot last_boot last_to
    cur_boot=$(get_current_boot_id)
    last_boot=$(awk -F'=' '$1=="LAST_BOOT_ID"{print $2}' "$STATE_FILE" 2>/dev/null || true)
    last_to=$(awk -F'=' '$1=="LAST_TO"{print $2}' "$STATE_FILE" 2>/dev/null || true)
    if [[ -n "$cur_boot" && -n "$last_boot" && "$cur_boot" == "$last_boot" ]]; then
        log_warning "检测到本机刚升级到 ${last_to:-目标版本} 后尚未重启（boot_id 未变化）"
        if [[ "${FORCE:-0}" != "1" ]]; then
            log_error "为避免连续跨代升级引发内核/ABI 异常，请先重启系统后再继续下一阶段升级（--force 可覆盖）"
            return 1
        fi
    fi
}

# ── 系统环境检查（跨发行版统一入口）──────────────────────────────────────────
check_system() {
    log_info "检查系统环境..."

    local os_id family
    os_id=$(get_os_id)
    family=$(get_os_family "$os_id")
    if [[ "$family" == "unknown" ]]; then
        log_error "暂不支持的系统: ${os_id:-未知}（当前支持 Debian / Ubuntu LTS / Alpine / Rocky / AlmaLinux）"
        exit 1
    fi

    local avail_mb min_root="$MIN_ROOT_FREE_MB"
    [[ "$os_id" == "alpine" ]] && min_root="$ALPINE_MIN_ROOT_FREE_MB"
    avail_mb=$(get_available_mb /)
    if (( avail_mb > 0 && avail_mb < min_root )); then
        log_warning "根分区可用空间不足 ${min_root}MB（当前 ${avail_mb}MB），升级可能失败"
    fi

    if ! is_container && has_separate_boot_mount; then
        local boot_mb
        boot_mb=$(get_available_mb /boot)
        if (( boot_mb > 0 && boot_mb < RECOMMENDED_BOOT_FREE_MB )); then
            log_warning "/boot 可用空间不足 ${RECOMMENDED_BOOT_FREE_MB}MB（当前 ${boot_mb}MB），请在升级前人工核对并清理旧内核"
        fi
    fi

    local avail_mem min_mem="$MIN_PHYSICAL_MEM_MB"
    [[ "$os_id" == "alpine" ]] && min_mem="$ALPINE_MIN_PHYSICAL_MEM_MB"
    avail_mem=$(get_mem_total_mb)
    if (( avail_mem > 0 && avail_mem < min_mem )); then
        log_warning "物理内存低于 ${min_mem}MB，后续资源门槛检查可能停止升级"
    elif [[ "$os_id" != "alpine" ]] && (( avail_mem > 0 && avail_mem < LOW_MEM_MB )); then
        log_warning "检测到低内存 VPS，升级前会评估并按需创建临时 Swap"
    fi

    # 网络连通性（仅警告，不阻断）
    local check_host check_url
    case "$os_id" in
        ubuntu)
            local ubuntu_mirror_info
            ubuntu_mirror_info=$(get_ubuntu_mirror_info)
            check_host="${ubuntu_mirror_info%%|*}"
            check_url="${ubuntu_mirror_info#*|}"
            check_url="${check_url%%|*}"
            ;;
        alpine)
            check_url=$(get_alpine_mirror_base)
            check_host="${check_url#*://}"
            check_host="${check_host%%/*}"
            ;;
        rocky)
            check_host="dl.rockylinux.org"
            check_url="https://dl.rockylinux.org/pub/rocky/"
            ;;
        almalinux)
            check_host="repo.almalinux.org"
            check_url="https://repo.almalinux.org/almalinux/"
            ;;
        *)
            check_host="deb.debian.org"
            check_url="${MIRROR_BASE}"
            ;;
    esac

    local net_ok=0
    if command -v ping >/dev/null 2>&1 && ping -c 1 -W 5 "$check_host" >/dev/null 2>&1; then
        net_ok=1
    elif http_probe_url "$check_url" 10; then
        net_ok=1
    fi
    (( net_ok )) || log_warning "无法连接 ${check_host}（ICMP + HTTP 均失败），请确认网络或尝试 --mirror=auto / --ipv4"

    check_ssh_session

    if is_container; then
        log_info "检测到容器环境（$(detect_virt_type)），将自动跳过 /boot 和 GRUB 相关操作"
    fi
    log_debug "启动模式: $(detect_boot_mode) | 引导磁盘: $(detect_boot_disk || echo '未检测到')"
    log_success "系统环境检查完成"
}

# ── [Module: 30_bootloader.sh] ──────────────────────────────────────────────────

# ── 启动模式与引导盘探测 ─────────────────────────────────────────────────────
detect_boot_mode() {
    [[ -d /sys/firmware/efi ]] && echo "uefi" || echo "bios"
}

has_separate_boot_mount() {
    if command -v findmnt >/dev/null 2>&1; then
        [[ "$(findmnt -n -o TARGET --target /boot 2>/dev/null)" == "/boot" ]]
        return
    fi
    awk '$2=="/boot" {found=1} END {exit(found ? 0 : 1)}' /proc/mounts 2>/dev/null
}

# ── 引导磁盘检测（兼容分区、LVM、device-mapper、mdraid）─────────────────────
get_physical_disks_for_device() {
    local device="$1"
    [[ -n "$device" ]] || return 0
    device=$(readlink -f "$device" 2>/dev/null || printf '%s' "$device")
    # -s 的默认树形输出可能给 NAME 加上 `- / └─ / ├─ 前缀；-r 强制原始字段。
    # 同时只接受绝对 /dev 路径，绝不把显示用树枝字符传给 grub-install。
    lsblk -s -n -p -r -o NAME,TYPE "$device" 2>/dev/null \
        | awk '$2=="disk" && $1 ~ /^\/dev\// {print $1}' | sort -u
}

detect_boot_disk() {
    local source="" candidates=()
    source=$(findmnt -n -o SOURCE /boot 2>/dev/null || true)
    [[ -n "$source" ]] || source=$(findmnt -n -o SOURCE / 2>/dev/null || true)

    if [[ -n "$source" ]]; then
        mapfile -t candidates < <(get_physical_disks_for_device "$source")
    fi

    if (( ${#candidates[@]} == 1 )); then
        echo "${candidates[0]}"
        return 0
    fi
    if (( ${#candidates[@]} > 1 )); then
        log_warning "检测到多磁盘引导拓扑: ${candidates[*]}；不会自动选择 GRUB 安装磁盘"
        echo ""
        return 0
    fi

    # 某些 VPS 虚拟块设备缺少父子关系；仅在系统恰好只有一块磁盘时回退。
    mapfile -t candidates < <(lsblk -d -n -p -r -o NAME,TYPE 2>/dev/null \
        | awk '$2=="disk" && $1 ~ /^\/dev\// {print $1}' | sort -u)
    if (( ${#candidates[@]} == 1 )); then
        echo "${candidates[0]}"
    else
        [[ ${#candidates[@]} -gt 1 ]] \
            && log_warning "存在多块磁盘且无法确定引导盘，不进行自动选择"
        echo ""
    fi
}

# ── 检测系统是否实际使用 GRUB（避免对 systemd-boot / extlinux / u-boot 误报）─
has_grub_installed() {
    if command -v dpkg >/dev/null 2>&1; then
        dpkg -l 'grub-pc' 'grub-efi*' 'grub2*' 2>/dev/null | grep -q '^ii' && return 0
    fi
    [[ -d /boot/grub || -d /boot/grub2 ]] && command -v grub-install >/dev/null 2>&1 && return 0
    return 1
}

# ── 获取 GRUB 目标架构 ────────────────────────────────────────────────────────
get_grub_target() {
    local arch
    arch=$(uname -m)
    case "$arch" in
        x86_64|amd64)
            echo "x86_64-efi|i386-pc|grub-efi-amd64|grub-pc" ;;
        aarch64|arm64)
            echo "arm64-efi|arm64-efi|grub-efi-arm64|grub-efi-arm64" ;;
        armv7l|armhf)
            echo "arm-efi|arm-efi|grub-efi-arm|grub-efi-arm" ;;
        *)
            log_error "架构 $arch 没有经过验证的 GRUB 修复目标，拒绝自动修复"
            return 1 ;;
    esac
}

# ── 获取 EFI 目录 ──────────────────────────────────────────────────────────────
get_efi_dir() {
    if command -v findmnt >/dev/null 2>&1; then
        local esp
        esp=$(findmnt -n -o TARGET -t vfat 2>/dev/null \
            | awk 'tolower($0) ~ /efi/ && !found {print; found=1}')
        [[ -z "$esp" ]] && esp=$(findmnt -n -o TARGET -t vfat 2>/dev/null \
            | awk 'NR==1 {print}')
        [[ -n "$esp" ]] && echo "$esp" && return
    fi
    local d
    for d in /boot/efi /efi /boot/EFI; do
        [[ -d "$d" ]] && echo "$d" && return
    done
    awk '$3=="vfat" && /\/boot|\/efi/{print $2; exit}' /etc/fstab 2>/dev/null
}

# ── grub-install 失败归因（--fix-grub 与升级后受控写入共用）─────────────────
diagnose_grub_install_failure() {
    local log_file="$1"
    local disk="${2:-引导盘}"
    [[ -f "$log_file" ]] || return 0

    if grep -qi 'no BIOS Boot Partition\|embedding is not possible\|will not proceed with blocklists' "$log_file"; then
        log_error "原因: $disk 很可能是 GPT 分区表但缺少 bios_grub 分区，core.img 无法嵌入"
        log_error "处理: 先做快照，再用 gdisk/parted 在盘首建一个约 1MiB、类型 EF02 (bios_grub) 的分区后重试"
    elif grep -qi "doesn't support blocklists\|不支持块列表" "$log_file"; then
        log_error "原因: /boot 所在文件系统（如 XFS/Btrfs）不支持 blocklists，且没有可用嵌入区"
        log_error "处理: 需要独立的 ext4 /boot 分区，或补一个 bios_grub 分区后重试"
    elif grep -qi 'cannot find a GRUB drive\|cannot find a device\|failed to get canonical path\|does not exist\|Cannot determine' "$log_file"; then
        log_error "原因: 目标设备路径无法解析（$disk 可能不是真实物理盘或已改名）"
        log_error "处理: lsblk -o NAME,TYPE 确认物理盘名后再运行 $0 --fix-grub"
    elif grep -qi 'EFI variables are not supported\|efibootmgr failed\|Operation not permitted' "$log_file"; then
        log_error "原因: 云主机固件不支持或禁用了 UEFI NVRAM 写入"
        log_error "处理: 可使用 --no-nvram --removable 将引导文件写入默认回退路径 EFI/BOOT/"
    elif grep -qi '/boot/grub.*No such\|/boot.*not a directory\|cannot open .*grub.cfg' "$log_file"; then
        log_error "原因: /boot 或 /boot/grub 结构缺失，或 /boot 未挂载"
        log_error "处理: 确认 /boot 已挂载且可写后重试"
    fi
}

# ── 升级后引导器校验与受控写入 ───────────────────────────────────────────────
verify_boot_loader() {
    local boot_mode boot_disk
    boot_mode="${BOOT_MODE:-}"
    boot_disk="${BOOT_DISK:-}"
    [[ -n "$boot_mode" ]] || boot_mode=$(detect_boot_mode)
    [[ -n "$boot_disk" ]] || boot_disk=$(detect_boot_disk)

    if [[ "$boot_mode" == "uefi" ]]; then
        log_info "UEFI 引导：grub-efi 的 postinst 已按 ESP 处理，无需写 MBR"
        return 0
    fi

    # 若系统本身未安装 GRUB（如 systemd-boot / extlinux / 外部内核），跳过而非误报
    if ! has_grub_installed; then
        log_info "未检测到已安装的 GRUB 引导器（可能使用 extlinux/systemd-boot/云外置内核），跳过 BIOS GRUB 写入"
        return 0
    fi

    if ! command -v grub-install >/dev/null 2>&1; then
        BOOTLOADER_ACTION_REQUIRED=1
        log_warning "未找到 grub-install，磁盘上的 GRUB 尚未更新；请运行 $0 --fix-grub"
        return 0
    fi

    local grub_info bios_target
    if ! grub_info=$(get_grub_target); then
        BOOTLOADER_ACTION_REQUIRED=1
        log_warning "当前架构无经验证的 GRUB 目标，跳过自动写入；如需修复请运行 $0 --fix-grub"
        return 0
    fi
    bios_target=$(echo "$grub_info" | cut -d'|' -f2)
    if [[ "$bios_target" != "i386-pc" ]]; then
        BOOTLOADER_ACTION_REQUIRED=1
        log_warning "非 i386-pc BIOS 引导（target: $bios_target），跳过自动写入；请运行 $0 --fix-grub"
        return 0
    fi

    if [[ -z "$boot_disk" ]]; then
        BOOTLOADER_ACTION_REQUIRED=1
        log_warning "未能确定唯一引导磁盘，磁盘上的 GRUB 尚未更新；重启前必须运行: $0 --fix-grub"
        return 0
    fi

    mkdir -p "$RUN_DIR"
    local grub_log="$RUN_DIR/grub-install-post.log"
    log_info "受控写入 GRUB 到唯一引导磁盘: $boot_disk（target: $bios_target）"
    if $USE_SUDO grub-install --target="$bios_target" --recheck "$boot_disk" \
        >"$grub_log" 2>&1; then
        log_success "GRUB 已写入 $boot_disk"
        $USE_SUDO update-grub >/dev/null 2>&1 || true
    else
        KEEP_RUN_DIR=1
        BOOTLOADER_ACTION_REQUIRED=1
        log_error "grub-install 写入 $boot_disk 失败；软件包已升级完成，但重启前必须修复引导"
        sed 's/^/    /' "$grub_log" >&2
        diagnose_grub_install_failure "$grub_log" "$boot_disk"
        log_error "修复命令: $0 --fix-grub"
        log_error "完整日志: $grub_log"
    fi
}

# ── 快速 GRUB 修复 ────────────────────────────────────────────────────────────
fix_grub_quick() {
    if is_container; then
        log_info "容器环境，跳过 GRUB 修复"
        return 0
    fi
    if ! has_grub_installed; then
        log_info "未检测到 GRUB，跳过 GRUB 配置刷新"
        return 0
    fi
    log_info "执行保守 GRUB 配置刷新..."
    $USE_SUDO update-grub 2>/dev/null \
        || $USE_SUDO grub-mkconfig -o /boot/grub/grub.cfg 2>/dev/null || true

    if [[ ! -f /boot/grub/grub.cfg ]]; then
        log_warning "GRUB 配置不存在；请确认引导磁盘后显式运行: $0 --fix-grub"
    fi

    sync; sync
    log_success "保守 GRUB 刷新完成"
}

# ── GRUB 专项修复模式 (--fix-grub) ───────────────────────────────────────────
fix_grub_mode() {
    ui_section "GRUB 引导专项修复"

    if is_container; then
        log_warning "检测到容器环境，无需 GRUB 引导修复"
        return 0
    fi

    local os_family
    os_family=$(get_os_family)
    if [[ "$os_family" != "apt" ]]; then
        log_error "--fix-grub 当前仅针对 Debian / Ubuntu GRUB 布局设计；其他系统请参考对应发行版引导工具"
        return 1
    fi

    stop_apt_units
    wait_for_apt_locks

    local boot_mode boot_disk
    boot_mode=$(detect_boot_mode)
    boot_disk=$(detect_boot_disk)
    log_info "启动模式: $boot_mode | 架构: $(uname -m) | 引导磁盘: ${boot_disk:-未检测到}"

    local grub_info efi_target bios_target efi_pkg bios_pkg
    if ! grub_info=$(get_grub_target); then
        log_error "无法为当前架构选择安全的 GRUB 目标"
        return 1
    fi
    efi_target=$(echo "$grub_info" | cut -d'|' -f1)
    bios_target=$(echo "$grub_info" | cut -d'|' -f2)
    efi_pkg=$(echo "$grub_info"    | cut -d'|' -f3)
    bios_pkg=$(echo "$grub_info"   | cut -d'|' -f4)

    if [[ "$boot_mode" == "bios" && -z "$boot_disk" ]]; then
        log_warning "未能自动检测引导磁盘，请手动选择："
        local disks=() line
        while read -r line; do
            disks+=("$line")
            echo "  $((${#disks[@]})). $line"
        done < <(lsblk -d -n -p -r -o NAME,TYPE,SIZE | awk '$2=="disk" && $1 ~ /^\/dev\// {print $1" - "$3}')

        safe_read "输入编号或回车跳过: " ""
        if [[ "$REPLY" =~ ^[0-9]+$ ]] && (( REPLY >= 1 && REPLY <= ${#disks[@]} )); then
            boot_disk="$(echo "${disks[$((REPLY-1))]}" | awk '{print $1}')"
            log_info "已选择: $boot_disk"
        fi
    fi

    log_info "步骤 1/4: 重装 GRUB 软件包"
    if [[ "$boot_mode" == "uefi" ]]; then
        run_apt_noninteractive install --reinstall -y \
            "$efi_pkg" "${efi_pkg}-bin" grub2-common efibootmgr 2>/dev/null || true
    else
        run_apt_noninteractive install --reinstall -y \
            "$bios_pkg" "${bios_pkg}-bin" grub2-common 2>/dev/null || true
    fi

    log_info "步骤 2/4: 生成 GRUB 配置"
    $USE_SUDO grub-mkconfig -o /boot/grub/grub.cfg 2>/dev/null \
        || $USE_SUDO update-grub 2>/dev/null || true

    local grub_install_ok=1 grub_target_desc=""
    mkdir -p "$RUN_DIR"
    local grub_log="$RUN_DIR/grub-install-fix.log"
    if [[ "$boot_mode" == "uefi" ]]; then
        local efi_dir bootloader_id="debian"
        [[ "$(get_os_id)" == "ubuntu" ]] && bootloader_id="ubuntu"
        efi_dir=$(get_efi_dir)
        [[ -z "$efi_dir" ]] && efi_dir="/boot/efi"
        grub_target_desc="ESP $efi_dir (bootloader-id: $bootloader_id)"
        log_info "步骤 3/4: 安装 GRUB（UEFI，EFI 目录: $efi_dir，ID: $bootloader_id）"
        if ! $USE_SUDO grub-install --target="$efi_target" \
            --efi-directory="$efi_dir" \
            --bootloader-id="$bootloader_id" \
            --recheck --force >"$grub_log" 2>&1; then
            # 部分云主机 UEFI NVRAM 只读，尝试 --no-nvram --removable 回退
            if grep -qi 'EFI variables are not supported\|efibootmgr\|Operation not permitted' "$grub_log"; then
                log_warning "UEFI NVRAM 写入受限，尝试 --no-nvram --removable 回退安装..."
                $USE_SUDO grub-install --target="$efi_target" \
                    --efi-directory="$efi_dir" \
                    --bootloader-id="$bootloader_id" \
                    --no-nvram --removable --recheck --force >>"$grub_log" 2>&1 \
                    || grub_install_ok=0
            else
                grub_install_ok=0
            fi
        fi
    elif [[ -n "$boot_disk" ]]; then
        grub_target_desc="$boot_disk"
        log_info "步骤 3/4: 安装 GRUB 到 $boot_disk（BIOS）"
        $USE_SUDO grub-install --target="$bios_target" \
            --recheck --force "$boot_disk" >"$grub_log" 2>&1 || grub_install_ok=0
    else
        grub_install_ok=0
        log_warning "步骤 3/4: 未确定引导磁盘，跳过 grub-install（仅重建配置）"
    fi

    if [[ -f "$grub_log" ]]; then
        sed 's/^/    /' "$grub_log" >&2
        if (( grub_install_ok )); then
            log_success "grub-install 成功: $grub_target_desc"
        else
            KEEP_RUN_DIR=1
            log_error "grub-install 失败（退出码非零）: $grub_target_desc"
            diagnose_grub_install_failure "$grub_log" "${boot_disk:-ESP}"
            log_error "完整日志: $grub_log"
        fi
    fi

    log_info "步骤 4/4: 最终更新 GRUB 配置"
    $USE_SUDO update-grub >/dev/null 2>&1 || true

    local cfg_ok=0 n=0
    if [[ -f /boot/grub/grub.cfg ]]; then
        n=$(grep -c "menuentry " /boot/grub/grub.cfg 2>/dev/null || true)
        [[ "$n" =~ ^[0-9]+$ ]] || n=0
        log_info "GRUB 启动项: $n 个"
        (( n > 0 )) && cfg_ok=1
    else
        log_error "GRUB 配置文件仍不存在！"
    fi

    if (( grub_install_ok && cfg_ok )); then
        log_success "GRUB 修复完成，建议重启验证"
        return 0
    fi
    log_error "GRUB 修复未完全成功，重启前请人工确认引导器状态"
    return 1
}

# ── 安全重启 ──────────────────────────────────────────────────────────────────
safe_reboot() {
    ui_section "即将重启系统"

    if [[ "${BOOTLOADER_ACTION_REQUIRED:-0}" == "1" ]]; then
        log_error "磁盘引导器尚未确认写入，已阻止自动/快速重启"
        log_error "请先运行并确认成功: $0 --fix-grub"
        return
    fi

    if [[ "${AUTO_REBOOT:-0}" != "1" ]]; then
        safe_read "最后确认：确定要重启吗？[y/N]: " "" char
        [[ ! $REPLY =~ ^[Yy]$ ]] && { log_info "已取消重启，请稍后手动执行: sudo reboot"; return; }
    else
        log_warning "--auto-reboot 已启用，升级完成后自动重启"
    fi

    log_info "同步文件系统..."
    sync; sync; sync
    sleep 2
    echo 3 | $USE_SUDO tee /proc/sys/vm/drop_caches >/dev/null 2>&1 || true
    sync

    local i
    for i in 5 4 3 2 1; do printf '%d... ' "$i" >&2; sleep 1; done
    printf '\n' >&2

    if command -v systemctl >/dev/null 2>&1; then
        $USE_SUDO systemctl reboot
    else
        $USE_SUDO reboot
    fi
}

# ── [Module: 40_apt_common.sh] ──────────────────────────────────────────────────

# ── APT 非交互执行封装（抑制 needrestart / ucf / apt-listchanges 阻塞）──────
build_apt_common_opts() {
    APT_COMMON_OPTS=(
        -o Acquire::Languages=none
        -o Acquire::Retries=3
        -o Acquire::http::Timeout=30
        -o Acquire::https::Timeout=30
    )
    [[ "$IP_VERSION" == "4" ]] && APT_COMMON_OPTS+=(-o Acquire::ForceIPv4=true)
    [[ "$IP_VERSION" == "6" ]] && APT_COMMON_OPTS+=(-o Acquire::ForceIPv6=true)
    if [[ -t 1 && -t 2 && "${NO_COLOR_FLAG:-0}" != "1" ]]; then
        APT_COMMON_OPTS+=(-o Dpkg::Progress-Fancy=1)
    fi
}

run_apt_noninteractive() {
    build_apt_common_opts
    if [[ -n "$USE_SUDO" ]]; then
        $USE_SUDO env DEBIAN_FRONTEND=noninteractive \
            NEEDRESTART_MODE=l \
            NEEDRESTART_SUSPEND=1 \
            UCF_FORCE_CONFFOLD=1 \
            APT_LISTCHANGES_FRONTEND=none \
            apt-get "${APT_COMMON_OPTS[@]}" "$@"
    else
        DEBIAN_FRONTEND=noninteractive \
            NEEDRESTART_MODE=l \
            NEEDRESTART_SUSPEND=1 \
            UCF_FORCE_CONFFOLD=1 \
            APT_LISTCHANGES_FRONTEND=none \
            apt-get "${APT_COMMON_OPTS[@]}" "$@"
    fi
}

# ── APT 定时单元与锁等待 ─────────────────────────────────────────────────────
stop_apt_units() {
    command -v systemctl >/dev/null 2>&1 || return 0
    local unit
    for unit in apt-daily.timer apt-daily-upgrade.timer apt-daily.service \
        apt-daily-upgrade.service unattended-upgrades.service; do
        if systemctl is-active --quiet "$unit"; then
            $USE_SUDO systemctl stop "$unit"
            STOPPED_APT_UNITS+=("$unit")
        fi
    done
}

wait_for_apt_locks() {
    local timeout="${APT_LOCK_TIMEOUT:-300}"
    local waited=0
    local locks=(
        /var/lib/dpkg/lock-frontend
        /var/lib/dpkg/lock
        /var/cache/apt/archives/lock
        /var/lib/apt/lists/lock
    )

    command -v fuser >/dev/null 2>&1 || {
        log_warning "未安装 fuser，无法主动检查 APT 锁；继续前请确保没有其他包管理进程"
        return 0
    }

    while $USE_SUDO fuser "${locks[@]}" >/dev/null 2>&1; do
        if (( waited >= timeout )); then
            log_error "等待 APT/dpkg 锁超时（${timeout}s），请先结束正在运行的包管理任务"
            return 1
        fi
        (( waited % 15 == 0 )) && log_info "APT/dpkg 正忙，等待锁释放... (${waited}s/${timeout}s)"
        sleep 3
        ((waited += 3))
    done
}

# ── 运行时注入、/usr-merge、hold/pin 与 initramfs 预检 ───────────────────────
check_runtime_injection() {
    local target dependency
    local suspicious=0

    for target in /sbin/fsck /sbin/fsck.ext4 /usr/sbin/fsck /usr/sbin/fsck.ext4; do
        [[ -x "$target" ]] || continue
        while read -r dependency; do
            case "$dependency" in
                /tmp/*|/var/tmp/*|/var/adm/*|/dev/shm/*|/home/*|/root/*)
                    log_error "检测到异常动态库依赖: $target -> $dependency"
                    suspicious=1
                    ;;
            esac
        done < <(
            env --unset=LD_PRELOAD ldd "$target" 2>/dev/null \
                | sed -nE 's/.*=>[[:space:]]+(\/[^[:space:]]+).*/\1/p; s/^[[:space:]]*(\/[^[:space:]]+).*/\1/p'
        )
    done

    if [[ -s /etc/ld.so.preload ]]; then
        log_warning "检测到非空 /etc/ld.so.preload，需确认其中库文件可信"
        while read -r dependency; do
            [[ -z "$dependency" || "$dependency" == \#* ]] && continue
            case "$dependency" in
                /lib/*|/lib64/*|/usr/lib/*|/usr/lib64/*) ;;
                *)
                    log_error "/etc/ld.so.preload 包含非常规路径: $dependency"
                    suspicious=1
                    ;;
            esac
        done < /etc/ld.so.preload
    fi

    if (( suspicious )); then
        log_error "系统可能存在异常 LD_PRELOAD 注入，已停止升级以避免将异常库写入 initramfs"
        log_error "请检查: cat /etc/ld.so.preload; env --unset=LD_PRELOAD ldd /sbin/fsck"
        return 1
    fi
}

check_usrmerge_ready() {
    local os_id="$1"
    local target_ver="$2"
    [[ "$os_id" == "debian" ]] || return 0
    if [[ "$target_ver" != "sid" ]]; then
        [[ "$target_ver" =~ ^[0-9]+$ ]] || return 0
        (( target_ver >= 13 )) || return 0
    fi

    if [[ ! -L /bin || ! -L /lib ]]; then
        log_error "目标为 Debian ${target_ver}，但当前系统尚未完成 /usr-merge（/bin 或 /lib 不是符号链接）"
        log_error "请先在当前系统安装并完成迁移: sudo apt-get install -y usrmerge"
        return 1
    fi
    log_debug "/usr-merge 状态正常 (/bin、/lib 均为符号链接)"
}

check_apt_holds_and_pins() {
    if command -v apt-mark >/dev/null 2>&1; then
        local holds
        holds=$(apt-mark showhold 2>/dev/null || true)
        if [[ -n "$holds" ]]; then
            log_warning "检测到被锁定的软件包 (apt-mark showhold)，可能阻碍依赖解析:"
            printf '%s\n' "$holds" | sed 's/^/    /' >&2
        fi
    fi

    local pin_count=0
    if [[ -s /etc/apt/preferences ]]; then
        ((pin_count += 1))
    fi
    if [[ -d /etc/apt/preferences.d ]]; then
        local extra_pins
        extra_pins=$(find /etc/apt/preferences.d -maxdepth 1 -type f 2>/dev/null | wc -l | tr -d '[:space:]')
        [[ "$extra_pins" =~ ^[0-9]+$ ]] && ((pin_count += extra_pins))
    fi
    if (( pin_count > 0 )); then
        log_warning "检测到 ${pin_count} 处 APT Pinning (/etc/apt/preferences*)，请确认未固定关键基础包"
    fi
}

check_systemd_resolved_transition() {
    local os_id="$1"
    local cur_ver="$2"
    local nxt_ver="$3"
    [[ "$os_id" == "debian" && "$cur_ver" == "11" && "$nxt_ver" == "12" ]] || return 0

    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet systemd-resolved 2>/dev/null; then
        log_warning "Debian 11 → 12 会将 systemd-resolved 拆分为独立包，升级完成后请确认 DNS 解析正常"
    elif [[ -L /etc/resolv.conf ]] && readlink /etc/resolv.conf 2>/dev/null | grep -q 'systemd/resolve'; then
        log_warning "/etc/resolv.conf 指向 systemd-resolved，升级到 Debian 12 后请确认 systemd-resolved 已安装"
    fi
}

check_initramfs_health() {
    command -v mkinitramfs >/dev/null 2>&1 || {
        log_warning "未找到 mkinitramfs，跳过 initramfs 预构建检查"
        return 0
    }

    local kernel
    kernel="$(uname -r)"
    [[ -d "/lib/modules/$kernel" ]] || {
        log_warning "缺少当前内核模块目录 /lib/modules/$kernel，跳过 initramfs 预构建检查"
        return 0
    }

    mkdir -p "$RUN_DIR"
    $USE_SUDO mkdir -p /var/tmp 2>/dev/null || true
    log_info "预检 initramfs 生成能力（内核: $kernel）..."
    if ! $USE_SUDO mkinitramfs -o "$RUN_DIR/initramfs-preflight.img" "$kernel" \
        >"$RUN_DIR/initramfs-preflight.log" 2>&1; then
        KEEP_RUN_DIR=1
        log_error "initramfs 预检失败，尚未切换软件源，已安全停止"
        if grep -q '/var/adm/\|LD_PRELOAD\|hooks/fsck failed' "$RUN_DIR/initramfs-preflight.log"; then
            log_error "检测到 fsck hook 或异常动态库路径问题，请先排查系统完整性"
        fi
        tail -n 20 "$RUN_DIR/initramfs-preflight.log" >&2
        return 1
    fi
    $USE_SUDO rm -f "$RUN_DIR/initramfs-preflight.img"
    log_success "initramfs 预检通过"
}

# ── 升级失败诊断与关键错误聚焦 ───────────────────────────────────────────────
diagnose_upgrade_failure() {
    local log_file="$1"
    [[ -f "$log_file" ]] || return 0
    KEEP_RUN_DIR=1

    local key_errors
    key_errors=$(grep -E '^(E:|dpkg:|Errors were encountered|Sub-process /usr/bin/dpkg|mkinitramfs|update-initramfs|grub-install)' \
        "$log_file" 2>/dev/null | tail -n 20 || true)
    if [[ -n "$key_errors" ]]; then
        log_error "关键报错摘要（来自 ${log_file}）:"
        printf '%s\n' "$key_errors" | sed 's/^/    /' >&2
    fi

    if grep -q 'grub-pc.*post-installation script\|grub-install failure for\|correct your GRUB install devices\|GRUB install devices before proceeding' "$log_file"; then
        log_error "失败来自 grub-pc 配置：grub-install 写引导盘失败，不是网络或 APT 问题"
        log_error "排查真实报错: sudo grub-install --target=i386-pc --recheck /dev/<引导盘>"
        log_error "修复: 确认引导盘可写后运行 sudo dpkg --configure -a，再运行 $0 --fix-grub"
    elif grep -q 'hooks/fsck failed\|mkinitramfs_.*\/var\/adm\/' "$log_file"; then
        log_error "失败来自 initramfs fsck hook，不是网络或 APT 下载速度问题"
        log_error "诊断命令: cat /etc/ld.so.preload; env --unset=LD_PRELOAD ldd /sbin/fsck"
    elif grep -q 'No space left on device' "$log_file"; then
        log_error "磁盘空间不足，请检查: df -Ph / /boot /var"
    elif grep -q 'Temporary failure resolving\|Could not resolve\|Connection timed out' "$log_file"; then
        log_error "检测到 DNS 或网络连接问题，请检查网络或尝试 --mirror=auto / --ipv4"
    elif grep -q 'dpkg was interrupted' "$log_file"; then
        log_error "dpkg 状态中断，请在确认系统安全后运行: dpkg --configure -a"
    fi

    log_error "完整日志保留于: $log_file"
}

# ── APT 源备份、清理与原生 Deb822 / 传统 .list 渲染 ──────────────────────────
backup_primary_sources_list() {
    local backup_path="$1"
    if [[ ! -e /etc/apt/sources.list ]]; then
        log_info "/etc/apt/sources.list 不存在，将创建新的主源文件"
        return 0
    fi
    if ! $USE_SUDO cp -a /etc/apt/sources.list "$backup_path"; then
        log_error "无法备份 /etc/apt/sources.list，已在覆盖前停止"
        return 1
    fi
    log_info "已备份主软件源: $backup_path"
}

clean_apt_sources() {
    local target_codename="$1"
    log_info "备份并暂时禁用附加 APT 源（目标代号: $target_codename）..."

    if [[ -d /etc/apt/sources.list.d ]]; then
        local bak_dir="/etc/apt/sources.list.d.bak_${RUN_ID}"
        $USE_SUDO cp -a /etc/apt/sources.list.d "$bak_dir"
        log_info "已备份 sources.list.d/ 到 $bak_dir"

        local src_file
        while read -r src_file; do
            [[ -z "$src_file" ]] && continue
            log_warning "暂时禁用附加源: $src_file"
            $USE_SUDO mv "$src_file" "${src_file}.disabled-by-distrolift"
            DISABLED_EXTRA_SOURCES+=("$src_file")
        done < <(find /etc/apt/sources.list.d/ -maxdepth 1 -type f \
            \( -name "*.list" -o -name "*.sources" \) 2>/dev/null)
    fi

    if [[ -f /etc/apt/sources.list ]]; then
        if grep -q "backports" /etc/apt/sources.list 2>/dev/null; then
            log_warning "注释掉 sources.list 中的 backports 行"
            $USE_SUDO sed -i '/^[[:space:]]*deb.*backports/s/^/# disabled by distrolift: /' \
                /etc/apt/sources.list
        fi
    fi

    log_success "附加 APT 源已备份并禁用；升级后请参考 RESTORE_GUIDE.txt 逐项恢复"
}

resolve_sources_format() {
    local os_id="$1"
    local target_ver="$2"
    local keyring_path=""

    case "$os_id" in
        debian) keyring_path="/usr/share/keyrings/debian-archive-keyring.gpg" ;;
        ubuntu) keyring_path="/usr/share/keyrings/ubuntu-archive-keyring.gpg" ;;
    esac

    case "${SOURCES_FORMAT:-auto}" in
        list)
            echo "list"
            return
            ;;
        deb822)
            if [[ -r "$keyring_path" ]]; then
                echo "deb822"
            else
                log_warning "未找到密钥环文件 ${keyring_path}，回退为传统 .list 格式"
                echo "list"
            fi
            return
            ;;
        auto|*)
            if [[ "$os_id" == "debian" && ( "$target_ver" == "sid" || ( "$target_ver" =~ ^[0-9]+$ && "$target_ver" -ge 13 ) ) && -r "$keyring_path" ]]; then
                echo "deb822"
            elif [[ "$os_id" == "ubuntu" && "$target_ver" =~ ^(24\.04|24\.10|25\.04|25\.10|26\.04|26\.10|27\.04)$ && -r "$keyring_path" ]]; then
                echo "deb822"
            else
                echo "list"
            fi
            ;;
    esac
}

apt_update_with_recovery() {
    local keyring_pkg="$1"
    mkdir -p "$RUN_DIR"
    build_apt_common_opts

    if $USE_SUDO apt-get "${APT_COMMON_OPTS[@]}" update 2>&1 | tee "$APT_UPDATE_LOG"; then
        return 0
    fi

    log_warning "apt-get update 出现错误（见上），开始自动恢复..."

    if grep -q "NO_PUBKEY\|GPG error\|is not signed" "$APT_UPDATE_LOG"; then
        log_error "检测到 APT 签名验证错误，已拒绝自动绕过签名检查"
        log_error "密钥环包: $keyring_pkg"
        log_error "请恢复原软件源并从可信渠道更新密钥环，确认后重新运行升级"
        return 1
    fi

    if grep -q "404\|Release.*does not have\|does not have a Release file" "$APT_UPDATE_LOG"; then
        log_warning "检测到 404 / Release 文件错误，禁用残留附加源后重试"
    else
        log_warning "尝试禁用残留附加源后再次更新"
    fi

    if [[ -d /etc/apt/sources.list.d ]]; then
        local f base
        find /etc/apt/sources.list.d/ -maxdepth 1 -type f \
            \( -name "*.list" -o -name "*.sources" \) 2>/dev/null \
            | while read -r f; do
                base=$(basename "$f")
                # 保留本次由脚本生成的原生 Deb822 主源文件
                if [[ "$base" == "debian.sources" || "$base" == "ubuntu.sources" ]] \
                   && grep -q "由 ${SCRIPT_NAME} v${SCRIPT_VERSION} 自动生成" "$f" 2>/dev/null; then
                    continue
                fi
                log_warning "  禁用: $f"
                $USE_SUDO mv "$f" "${f}.disabled-by-distrolift" 2>/dev/null || true
            done
    fi

    $USE_SUDO apt-get "${APT_COMMON_OPTS[@]}" update || {
        log_error "软件包列表更新失败，请检查网络、DNS 或镜像源配置"
        return 1
    }
}

# ── 升级前准备（APT 共享硬门槛）──────────────────────────────────────────────
pre_upgrade_preparation() {
    local target_codename="$1"
    local os_id="${2:-debian}"
    local target_ver="${3:-}"
    local keyring_pkg="debian-archive-keyring"
    [[ "$os_id" == "ubuntu" ]] && keyring_pkg="ubuntu-keyring"

    mkdir -p "$RUN_DIR"
    log_info "执行升级前准备工作..."

    stop_apt_units
    wait_for_apt_locks
    check_upgrade_capacity "$os_id"
    prepare_temporary_swap "$os_id"
    check_runtime_injection
    check_usrmerge_ready "$os_id" "$target_ver"
    check_apt_holds_and_pins
    check_initramfs_health

    # 修复 dpkg / 损坏依赖；失败时必须在切换软件源前停止。
    $USE_SUDO apt-get clean 2>/dev/null || true
    if ! $USE_SUDO dpkg --configure -a 2>&1 | tee "$APT_UPGRADE_LOG"; then
        diagnose_upgrade_failure "$APT_UPGRADE_LOG"
        log_error "dpkg 配置修复失败，尚未切换软件源"
        return 1
    fi
    if ! run_apt_noninteractive --fix-broken install -y 2>&1 | tee "$APT_UPGRADE_LOG"; then
        diagnose_upgrade_failure "$APT_UPGRADE_LOG"
        log_error "损坏依赖修复失败，尚未切换软件源"
        return 1
    fi
    local audit_output
    if ! audit_output=$($USE_SUDO dpkg --audit 2>&1); then
        log_error "dpkg 审计命令执行失败，尚未切换软件源"
        printf '%s\n' "$audit_output" >&2
        return 1
    fi
    if [[ -n "$audit_output" ]]; then
        log_error "dpkg 仍有未完成状态，尚未切换软件源"
        printf '%s\n' "$audit_output" >&2
        return 1
    fi

    # 在当前可信源上刷新归档密钥环（禁用翻译索引加速弱网环境）
    log_info "更新归档密钥环: $keyring_pkg"
    build_apt_common_opts
    $USE_SUDO apt-get "${APT_COMMON_OPTS[@]}" update 2>/dev/null || log_warning "当前源更新失败，跳过密钥环更新"
    run_apt_noninteractive install -y --reinstall "$keyring_pkg" 2>/dev/null || true

    # 清理旧/无效附加源
    clean_apt_sources "$target_codename"

    # GRUB 处理：常规升级事务内不写引导扇区
    BOOT_MODE=""
    BOOT_DISK=""
    if is_container; then
        log_info "检测到容器环境，跳过 GRUB 磁盘检测和预设"
    else
        BOOT_MODE=$(detect_boot_mode)
        BOOT_DISK=$(detect_boot_disk)
        log_info "启动模式: $BOOT_MODE | 引导磁盘: ${BOOT_DISK:-未检测到}"

        if [[ -z "$BOOT_DISK" && "$BOOT_MODE" == "bios" ]] && has_grub_installed; then
            log_warning "未自动检测到唯一引导磁盘，升级后需显式运行 --fix-grub 修复引导"
            if [[ "${REQUIRE_CONFIRM:-0}" == "1" && "${FORCE:-0}" != "1" ]]; then
                safe_read "是否继续升级？[y/N]: " "" char
                [[ ! $REPLY =~ ^[Yy]$ ]] && { log_info "已取消"; exit 1; }
            else
                log_warning "稳定版自动化模式将继续升级；请确保已准备控制台救援路径"
            fi
        fi

        if [[ "$BOOT_MODE" == "bios" ]] \
           && command -v debconf-set-selections >/dev/null 2>&1 \
           && dpkg -l grub-pc 2>/dev/null | grep -q '^ii'; then
            log_info "预设 grub-pc：升级期间仅重建 GRUB 配置，不在 dist-upgrade 事务内写引导扇区"
            printf 'grub-pc grub-pc/install_devices multiselect \n' \
                | $USE_SUDO debconf-set-selections 2>/dev/null \
                || log_warning "debconf 预设失败，grub-pc 仍可能在升级中尝试 grub-install"
            printf 'grub-pc grub-pc/install_devices_empty boolean true\n' \
                | $USE_SUDO debconf-set-selections 2>/dev/null || true
        fi
    fi

    log_success "升级前准备完成"
}

# ── 升级后修复（APT 共享）────────────────────────────────────────────────────
post_upgrade_fixes() {
    local backup_dir="$1"
    log_info "执行升级后修复..."

    fix_network_config "$backup_dir"

    local latest_kernel=""
    latest_kernel=$(find /boot -maxdepth 1 -type f -name 'vmlinuz-*' -printf '%T@ %f\n' 2>/dev/null \
        | sort -nr | awk 'NR==1{sub(/^vmlinuz-/,"",$2); print $2}')
    if [[ -n "$latest_kernel" ]]; then
        if [[ -s "/boot/initrd.img-$latest_kernel" ]]; then
            log_info "最新内核 initramfs 已存在，跳过重复重建: $latest_kernel"
        elif command -v update-initramfs >/dev/null 2>&1; then
            log_warning "最新内核缺少 initramfs，开始补建: $latest_kernel"
            if ! $USE_SUDO update-initramfs -c -k "$latest_kernel" 2>&1 \
                | tee "$INITRAMFS_POST_LOG"; then
                diagnose_upgrade_failure "$INITRAMFS_POST_LOG"
                return 1
            fi
        fi
    fi

    if is_container; then
        log_info "容器环境，跳过 GRUB 配置刷新"
    else
        if has_grub_installed && command -v update-grub >/dev/null 2>&1; then
            log_info "刷新 GRUB 配置"
            $USE_SUDO update-grub || log_warning "GRUB 配置刷新失败，可稍后显式运行 --fix-grub"
        fi
        verify_boot_loader
    fi

    log_info "跳过自动 autoremove；确认服务正常后可运行 sudo bash ${SCRIPT_NAME} --cleanup"
    $USE_SUDO apt-get autoclean 2>/dev/null || true

    sync
    log_success "升级后修复完成"
}

# ── 稳定版确认辅助 ────────────────────────────────────────────────────────────
confirm_stable_upgrade() {
    local distro="$1"
    local current="$2"
    local target="$3"
    local target_name="$4"

    if [[ "${REQUIRE_CONFIRM:-0}" == "1" && "${FORCE:-0}" != "1" && "${ASSUME_YES:-0}" != "1" ]]; then
        safe_read "确认升级到 ${distro} ${target} (${target_name})？[y/N]: " "" char
        [[ ! $REPLY =~ ^[Yy]$ ]] && { log_info "已取消"; exit 0; }
        return
    fi

    log_info "稳定版相邻升级默认自动继续: ${distro} ${current} → ${target} (${target_name})"
}

# ── APT 共享升级流水线（Debian 与 Ubuntu 共用，含预下载解耦与 --dry-run）──────
run_apt_upgrade_pipeline() {
    local os_id="$1"
    local distro="$2"
    local cur="$3"
    local cur_name="$4"
    local cur_stat="$5"
    local nxt="$6"
    local nxt_name="$7"
    local nxt_stat="$8"
    local keyring_pkg="$9"
    local source_writer="${10}"

    check_pending_reboot_state || exit 1
    show_startup_risk_banner "$distro" "$cur" "$nxt" "$nxt_name"

    if [[ "$nxt_stat" =~ testing|unstable|beta|interim ]]; then
        log_warning "目标为非稳定/测试/Beta 版本 ($nxt_stat)，不建议生产环境使用"
        if [[ "${FORCE:-0}" != "1" ]]; then
            get_user_confirmation "输入 'YES' 确认升级到 ${distro} ${nxt} (${nxt_name}) [$nxt_stat]，或回车取消: " \
                || { log_info "已取消"; exit 0; }
        fi
    else
        confirm_stable_upgrade "$distro" "$cur" "$nxt" "$nxt_name"
    fi

    if [[ "${DRY_RUN:-0}" == "1" ]]; then
        ui_section "模拟模式 (--dry-run): ${distro} ${cur} → ${nxt} (${nxt_name})"
        local fmt
        fmt=$(resolve_sources_format "$os_id" "$nxt")
        ui_badge INFO "目标源格式" "$fmt"
        ui_badge INFO "归档密钥环" "$keyring_pkg"
        check_upgrade_capacity "$os_id" || return 1
        check_usrmerge_ready "$os_id" "$nxt" || return 1
        check_apt_holds_and_pins
        check_systemd_resolved_transition "$os_id" "$cur" "$nxt"
        if command -v apt-get >/dev/null 2>&1; then
            log_info "当前软件源下的安全升级预览 (apt-get -s upgrade):"
            apt-get -s upgrade 2>/dev/null | tail -n 5 >&2 || true
        fi
        log_success "模拟完成：未修改任何软件源或软件包"
        return 0
    fi

    check_systemd_resolved_transition "$os_id" "$cur" "$nxt"

    local backup_dir sources_bak
    backup_dir=$(save_network_config)
    sources_bak="/etc/apt/sources.list.backup.${RUN_ID}"

    # 必须在 clean_apt_sources 修改任何源之前备份原始主源
    backup_primary_sources_list "$sources_bak"

    ui_stage_start 1 5 "升级前预检、修复与备份"
    pre_upgrade_preparation "$nxt_name" "$os_id" "$nxt"
    write_restore_guide "$backup_dir" "$distro" "$cur" "$nxt" "$sources_bak"
    ui_stage_done "阶段 1 完成"

    ui_stage_start 2 5 "写入目标软件源 (${nxt_name}) 并刷新索引"
    "$source_writer" "$nxt" "$nxt_name"
    apt_update_with_recovery "$keyring_pkg" || exit 1
    ui_stage_done "阶段 2 完成"

    ui_stage_start 3 5 "预下载升级包 (--download-only，网络异常不影响现有系统)"
    if ! run_apt_noninteractive upgrade -y --download-only 2>&1 | tee "$APT_DOWNLOAD_LOG"; then
        log_error "预下载最小升级包失败，系统软件包尚未改动"
        diagnose_upgrade_failure "$APT_DOWNLOAD_LOG"
        exit 1
    fi
    if ! run_apt_noninteractive dist-upgrade -y --download-only 2>&1 | tee -a "$APT_DOWNLOAD_LOG"; then
        log_error "预下载完整升级包失败，系统软件包尚未改动"
        diagnose_upgrade_failure "$APT_DOWNLOAD_LOG"
        exit 1
    fi
    ui_stage_done "阶段 3 预下载完成"

    ui_stage_start 4 5 "执行两阶段系统升级 (upgrade → dist-upgrade)"
    log_info "4.1 最小升级 (apt-get upgrade)..."
    if ! run_apt_noninteractive upgrade -y \
        -o Dpkg::Options::="--force-confdef" \
        -o Dpkg::Options::="--force-confold" 2>&1 | tee "$APT_UPGRADE_LOG"; then
        log_error "最小升级失败，已停止；不会继续执行完整升级"
        diagnose_upgrade_failure "$APT_UPGRADE_LOG"
        exit 1
    fi

    log_info "4.2 完整升级 (apt-get dist-upgrade)..."
    if ! run_apt_noninteractive dist-upgrade -y \
        -o Dpkg::Options::="--force-confdef" \
        -o Dpkg::Options::="--force-confold" 2>&1 | tee "$APT_DIST_UPGRADE_LOG"; then
        log_error "完整升级失败，已停止自动重试，避免重复执行同一故障"
        diagnose_upgrade_failure "$APT_DIST_UPGRADE_LOG"
        exit 1
    fi
    ui_stage_done "阶段 4 软件包升级完成"

    ui_stage_start 5 5 "升级后修复、引导器校验与版本验收"
    post_upgrade_fixes "$backup_dir"

    sleep 2
    local new_ver
    new_ver=$(get_current_version) || true
    ui_stage_done "阶段 5 收尾完成"

    if [[ "$new_ver" == "$nxt" ]]; then
        record_upgrade_state "$os_id" "$cur" "$nxt"
        show_upgrade_summary_card "$distro" "$cur" "$nxt" "$nxt_name" "$backup_dir"

        if [[ "${BOOTLOADER_ACTION_REQUIRED:-0}" == "1" ]]; then
            log_error "软件包已升级到 ${distro} ${nxt}，但磁盘引导器(GRUB)尚未确认更新"
            log_error "重启前必须运行并确认成功: $0 --fix-grub"
            exit 1
        fi

        local further
        further=$(get_next_version "$nxt" "$os_id")
        if [[ -n "$further" ]]; then
            local further_info
            further_info=$(get_version_info "$further" "$os_id")
            log_info "重启并验证服务正常后，可继续升级到 ${distro} ${further} ($(echo "$further_info" | cut -d'|' -f1))"
        fi

        if [[ "${AUTO_REBOOT:-0}" == "1" ]]; then
            safe_reboot
        else
            log_info "未启用 --auto-reboot，请在维护窗口内手动重启: sudo reboot"
        fi
    else
        log_error "升级验证失败！期望: $nxt，检测到: ${new_ver:-空}"
        log_error "请运行 $0 --fix-only 尝试修复"
        exit 1
    fi
}

# ── 获取旧内核列表（保留当前运行、最新安装内核及所有内核元包）────────────────
get_old_kernels() {
    local cur_k latest_k pkg ver
    cur_k=$(uname -r)
    latest_k=$(find /boot -maxdepth 1 -type f -name 'vmlinuz-*' -printf '%T@ %f\n' 2>/dev/null \
        | sort -nr | awk 'NR==1{sub(/^vmlinuz-/,"",$2); print $2}')

    local result=""
    while read -r pkg; do
        [[ "$pkg" =~ ^linux-image-(unsigned-)?[0-9] ]] || continue
        ver="${pkg#linux-image-unsigned-}"
        ver="${ver#linux-image-}"
        ver="${ver%%:*}"
        if [[ "$ver" != "$cur_k" && "$ver" != "$latest_k" ]]; then
            result="$result $pkg"
        fi
    done < <(dpkg -l 'linux-image-*' 2>/dev/null | awk '/^ii/{print $2}')

    echo "${result# }"
}

# ── 仅修复模式 (--fix-only) ──────────────────────────────────────────────────
fix_only_mode() {
    local os_family
    os_family=$(get_os_family)
    if [[ "$os_family" != "apt" ]]; then
        log_error "--fix-only 适用于 Debian / Ubuntu (APT/dpkg) 系统"
        return 1
    fi

    ui_section "系统修复模式 (--fix-only)"
    mkdir -p "$RUN_DIR"
    log_info "1/6 停止 apt 系统定时器"
    stop_apt_units

    log_info "2/6 检查异常动态库注入"
    check_runtime_injection

    log_info "3/6 检查 initramfs 生成能力"
    check_initramfs_health

    log_info "4/6 等待 APT/dpkg 锁释放"
    wait_for_apt_locks

    log_info "5/6 修复 dpkg 和依赖状态"
    if ! $USE_SUDO dpkg --configure -a 2>&1 | tee "$APT_UPGRADE_LOG"; then
        diagnose_upgrade_failure "$APT_UPGRADE_LOG"
        return 1
    fi
    if ! run_apt_noninteractive --fix-broken install -y \
        2>&1 | tee "$APT_UPGRADE_LOG"; then
        diagnose_upgrade_failure "$APT_UPGRADE_LOG"
        return 1
    fi

    log_info "6/6 刷新 GRUB 配置"
    fix_grub_quick

    log_success "系统修复完成；建议运行 $0 --check 查看升级状态"
}

# ── 升级后清理模式 (--cleanup) ───────────────────────────────────────────────
cleanup_mode() {
    local os_family
    os_family=$(get_os_family)
    if [[ "$os_family" == "alpine" ]]; then
        cleanup_alpine
        return $?
    elif [[ "$os_family" == "el" ]]; then
        cleanup_el
        return $?
    fi

    ui_section "升级后系统清理 (APT)"
    stop_apt_units
    wait_for_apt_locks

    local before
    before=$(df -Ph / | awk 'NR==2{printf "已用 %s / 总计 %s (%s)", $3, $2, $5}' 2>/dev/null)
    log_info "清理前根分区: $before"

    log_info "步骤 1/5: 清理废弃包和孤立依赖..."
    run_apt_noninteractive autoremove --purge -y 2>&1 | tail -5 || true

    log_info "步骤 2/5: 清理已删除包的残留配置..."
    local rc_pkgs
    rc_pkgs=$($USE_SUDO dpkg --list 2>/dev/null | awk '/^rc/{print $2}')
    if [[ -n "$rc_pkgs" ]]; then
        log_info "发现 $(echo "$rc_pkgs" | wc -l) 个残留配置包"
        echo "$rc_pkgs" | xargs -r $USE_SUDO dpkg --purge 2>/dev/null || true
    else
        log_info "无残留配置包"
    fi

    log_info "步骤 3/5: 清理旧内核（保留当前、最新及所有内核元包）..."
    local old_kernels
    old_kernels=$(get_old_kernels)
    if [[ -n "$old_kernels" ]]; then
        local kernel_count
        kernel_count=$(echo "$old_kernels" | wc -w)
        log_info "移除 $kernel_count 个旧内核: $old_kernels"
        # shellcheck disable=SC2086
        run_apt_noninteractive remove --purge -y $old_kernels 2>/dev/null || true
    else
        log_info "无旧内核需清理"
    fi
    $USE_SUDO find /boot \( -name "*.old" -o -name "*.bak" \) -delete 2>/dev/null || true

    log_info "步骤 4/5: 清理 APT 缓存..."
    $USE_SUDO apt-get autoclean 2>/dev/null || true
    $USE_SUDO apt-get clean 2>/dev/null || true

    log_info "步骤 5/5: 清理旧的 dpkg 配置文件..."
    local old_configs=()
    mapfile -d '' -t old_configs < <($USE_SUDO find /etc -maxdepth 5 \
        \( -name "*.dpkg-old" -o -name "*.dpkg-dist" -o -name "*.dpkg-bak" \) \
        -type f -print0 2>/dev/null)
    local config_count="${#old_configs[@]}"
    if (( config_count > 0 )); then
        log_info "移除 $config_count 个旧配置文件"
        local f
        for f in "${old_configs[@]}"; do
            log_debug "  移除: $f"
            $USE_SUDO rm -f -- "$f" 2>/dev/null || true
        done
    else
        log_info "无旧配置文件需清理"
    fi

    local after
    after=$(df -Ph / | awk 'NR==2{printf "已用 %s / 总计 %s (%s)", $3, $2, $5}' 2>/dev/null)
    log_info "清理后根分区: $after"
    log_success "系统清理完成"
}

# ── 升级前深度预检仪表盘 (--preflight) ───────────────────────────────────────
preflight_mode() {
    local os_id family
    os_id=$(get_os_id)
    family=$(get_os_family "$os_id")
    if [[ "$family" == "alpine" ]]; then
        preflight_alpine
        return $?
    elif [[ "$family" == "el" ]]; then
        preflight_el
        return $?
    fi

    ui_section "升级前深度预检仪表盘（不切换软件源）"
    local cur nxt
    cur=$(get_current_version) || true
    nxt=""
    [[ -n "$cur" ]] && nxt=$(get_next_version "$cur" "$os_id")

    wait_for_apt_locks
    check_upgrade_capacity "$os_id"
    check_runtime_injection
    check_usrmerge_ready "$os_id" "$nxt"
    check_apt_holds_and_pins
    check_initramfs_health

    local audit_output
    if ! audit_output=$($USE_SUDO dpkg --audit 2>&1); then
        log_error "dpkg 审计命令执行失败"
        printf '%s\n' "$audit_output" >&2
        return 1
    fi
    if [[ -n "$audit_output" ]]; then
        log_error "dpkg 检测到未完成配置的软件包，请先处理后再升级"
        printf '%s\n' "$audit_output" >&2
        return 1
    fi

    log_success "升级前深度检查全部通过"
}

# ── [Module: 50_driver_debian.sh] ──────────────────────────────────────────────────

# ── Debian 软件源渲染（支持原生 Deb822 .sources 与传统 .list）────────────────
render_debian_sources() {
    local nxt="$1"
    local nxt_name="$2"
    local fmt="${3:-list}"
    local sec_suffix="-security"
    if [[ "$nxt" =~ ^[0-9]+$ ]] && (( nxt < 11 )); then
        sec_suffix="/updates"
    fi
    local nff=""
    if [[ "$nxt" == "sid" ]] || { [[ "$nxt" =~ ^[0-9]+$ ]] && (( nxt >= 12 )); }; then
        nff=" non-free-firmware"
    fi
    local components="main contrib non-free${nff}"

    if [[ "$fmt" == "deb822" ]]; then
        if [[ "$nxt_name" == "sid" ]]; then
            # Debian sid (unstable) 只有主仓库，不存在 sid-security / sid-updates
            cat << EOF
# Debian sid (unstable) - 由 ${SCRIPT_NAME} v${SCRIPT_VERSION} 自动生成
Types: deb
URIs: ${MIRROR_BASE}
Suites: sid
Components: ${components}
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
            return
        fi

        local suites="${nxt_name}"
        # testing (如 forky) 在部分镜像缺少 -updates 套组，避免 404
        [[ "$nxt_name" != "forky" ]] && suites="${nxt_name} ${nxt_name}-updates"
        cat << EOF
# Debian ${nxt} (${nxt_name}) - 由 ${SCRIPT_NAME} v${SCRIPT_VERSION} 自动生成
Types: deb
URIs: ${MIRROR_BASE}
Suites: ${suites}
Components: ${components}
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: ${MIRROR_SECURITY}
Suites: ${nxt_name}${sec_suffix}
Components: ${components}
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
    else
        if [[ "$nxt_name" == "sid" ]]; then
            cat << EOF
# Debian sid (unstable) - 由 ${SCRIPT_NAME} v${SCRIPT_VERSION} 自动生成
deb ${MIRROR_BASE} sid ${components}
EOF
            return
        fi

        cat << EOF
# Debian ${nxt} (${nxt_name}) - 由 ${SCRIPT_NAME} v${SCRIPT_VERSION} 自动生成
deb ${MIRROR_BASE} ${nxt_name} ${components}
deb ${MIRROR_SECURITY} ${nxt_name}${sec_suffix} ${components}
EOF
        if [[ "$nxt_name" != "forky" ]]; then
            printf 'deb %s %s-updates %s\n' "${MIRROR_BASE}" "${nxt_name}" "${components}"
        fi
    fi
}

write_debian_sources() {
    local nxt="$1"
    local nxt_name="$2"
    local fmt
    fmt=$(resolve_sources_format "debian" "$nxt")

    if [[ "$fmt" == "deb822" ]]; then
        log_info "写入原生 Deb822 软件源: /etc/apt/sources.list.d/debian.sources"
        $USE_SUDO mkdir -p /etc/apt/sources.list.d
        render_debian_sources "$nxt" "$nxt_name" "deb822" \
            | $USE_SUDO tee /etc/apt/sources.list.d/debian.sources >/dev/null
        cat << EOF | $USE_SUDO tee /etc/apt/sources.list >/dev/null
# Debian ${nxt} (${nxt_name}) 软件源已迁移至 /etc/apt/sources.list.d/debian.sources (Deb822)
# 由 ${SCRIPT_NAME} v${SCRIPT_VERSION} 自动生成
EOF
    else
        log_info "写入传统软件源: /etc/apt/sources.list"
        render_debian_sources "$nxt" "$nxt_name" "list" \
            | $USE_SUDO tee /etc/apt/sources.list >/dev/null
    fi
    log_success "Debian 软件源配置完成 (格式: ${fmt})"
}

# ── Debian 状态检查仪表盘 ────────────────────────────────────────────────────
check_upgrade_debian() {
    local cur nxt cur_info nxt_info cur_name cur_stat nxt_name nxt_stat
    cur=$(get_current_version) || true
    if [[ -z "$cur" ]]; then
        log_error "无法确定 Debian 版本，请检查 /etc/os-release 与 /etc/debian_version"
        return 1
    fi
    cur_info=$(get_version_info "$cur" "debian")
    cur_name=$(echo "$cur_info" | cut -d'|' -f1)
    cur_stat=$(echo "$cur_info" | cut -d'|' -f2)
    nxt=$(get_next_version "$cur" "debian")

    ui_panel_title "Debian 升级状态检查仪表盘"
    ui_badge INFO "当前版本" "Debian $cur ($cur_name) [$cur_stat]"

    if [[ -z "$nxt" ]]; then
        if [[ "$cur" =~ ^[0-9]+$ ]] && (( cur < 11 )); then
            ui_badge WARN "升级状态" "已归档，不属于统一主脚本范围（见 scripts/README.md）"
        elif [[ "$cur_stat" == "unstable" ]]; then
            ui_badge INFO "升级状态" "当前为滚动开发分支 Debian sid (unstable)，已是最高分支"
        elif [[ "$cur_stat" == "testing" ]]; then
            ui_badge INFO "升级状态" "当前为测试版本（可用 --allow-beta 升至 Debian sid unstable）"
        else
            ui_badge OK "升级状态" "已是最新稳定版本（可用 --allow-beta 升至 Debian 14 forky）"
        fi
    else
        nxt_info=$(get_version_info "$nxt" "debian")
        nxt_name=$(echo "$nxt_info" | cut -d'|' -f1)
        nxt_stat=$(echo "$nxt_info" | cut -d'|' -f2)
        if [[ "$nxt_stat" =~ testing|unstable ]]; then
            ui_badge WARN "可升级到" "Debian $nxt ($nxt_name) [$nxt_stat]（非稳定版）"
        else
            ui_badge OK "可升级到" "Debian $nxt ($nxt_name) [$nxt_stat]"
        fi
    fi

    ui_badge INFO "运行环境" "$(detect_virt_type) | 启动: $(detect_boot_mode) | 引导盘: $(detect_boot_disk || echo '未检测到')"
    ui_badge INFO "运行内核" "$(uname -r 2>/dev/null || echo '未知')"
    ui_badge INFO "根分区" "$(df -Ph / 2>/dev/null | awk 'NR==2{printf "已用 %s，可用 %s (%s)", $3, $4, $5}')"
    if ! is_container && has_separate_boot_mount; then
        ui_badge INFO "/boot 分区" "$(df -Ph /boot 2>/dev/null | awk 'NR==2{printf "已用 %s，可用 %s (%s)", $3, $4, $5}')"
    fi
    ui_badge INFO "内存 / Swap" "$(get_mem_total_mb)MB / $(get_swap_total_mb)MB"

    if [[ -L /bin && -L /lib ]]; then
        ui_badge OK "/usr-merge" "已合并"
    else
        ui_badge WARN "/usr-merge" "未合并（升至 Debian 13 前需先安装 usrmerge）"
    fi

    if command -v ping >/dev/null 2>&1 && ping -c 1 -W 5 deb.debian.org >/dev/null 2>&1; then
        ui_badge OK "网络连通" "可连接 deb.debian.org"
    elif http_probe_url "${MIRROR_BASE}" 8; then
        ui_badge OK "网络连通" "HTTP 可达 ${MIRROR_BASE}（ICMP 可能被阻断）"
    else
        ui_badge WARN "网络连通" "无法连接 ${MIRROR_BASE}（建议使用 --mirror=auto 或 --ipv4）"
    fi

    if command -v uptime >/dev/null 2>&1; then
        local load_avg
        load_avg=$(uptime 2>/dev/null | awk -F'load average:' '{print $2}' | awk '{print $1}' | tr -d ',')
        ui_badge INFO "系统负载" "${load_avg:-未知}"
    fi

    local broken=0
    if command -v dpkg >/dev/null 2>&1; then
        broken=$(dpkg --get-selections 2>/dev/null | grep -c "deinstall" || true)
        [[ "$broken" =~ ^[0-9]+$ ]] || broken=0
    fi
    if (( broken > 0 )); then
        ui_badge WARN "残留状态包" "发现 $broken 个 deinstall 状态包"
    else
        ui_badge OK "软件包状态" "正常"
    fi

    ui_panel_hr "─"
    if [[ -n "$nxt" ]]; then
        echo "建议操作: sudo bash ${SCRIPT_NAME} --preflight  →  sudo bash ${SCRIPT_NAME}"
    fi
}

# ── Debian 主升级入口 ────────────────────────────────────────────────────────
main_upgrade() {
    local cur cur_info cur_name cur_stat nxt nxt_info nxt_name nxt_stat
    cur=$(get_current_version) || true
    if [[ -z "$cur" ]]; then
        log_error "无法检测当前版本，退出"
        exit 1
    fi
    if [[ "$cur" =~ ^[0-9]+$ ]] && (( cur < 11 )); then
        log_error "Debian $cur 已进入归档范围，统一主脚本不再自动升级该版本"
        log_error "请阅读 scripts/README.md 和对应 Debian Release Notes，制定分阶段迁移方案"
        exit 1
    fi

    cur_info=$(get_version_info "$cur" "debian")
    cur_name=$(echo "$cur_info" | cut -d'|' -f1)
    cur_stat=$(echo "$cur_info" | cut -d'|' -f2)
    nxt=$(get_next_version "$cur" "debian")

    log_info "${PROJECT_NAME} v${SCRIPT_VERSION} | 当前: Debian $cur ($cur_name) [$cur_stat]"

    if [[ -z "$nxt" ]]; then
        if [[ "$cur_stat" == "unstable" ]]; then
            log_success "当前已在滚动开发分支 Debian sid (unstable)，请通过 apt-get dist-upgrade 保持滚动更新"
        elif [[ "$cur_stat" == "testing" ]]; then
            log_success "当前已在测试版本 Debian $cur ($cur_name)"
            log_info "提示: 如需升至 sid 滚动版，可使用 --allow-beta / --allow-testing"
        else
            log_success "已是最新稳定版本 Debian $cur"
            log_info "提示: 可用 --allow-beta / --allow-testing 升级到 Debian 14 (forky) [testing]"
        fi
        exit 0
    fi

    nxt_info=$(get_version_info "$nxt" "debian")
    nxt_name=$(echo "$nxt_info" | cut -d'|' -f1)
    nxt_stat=$(echo "$nxt_info" | cut -d'|' -f2)

    if [[ "$nxt_name" == "unknown" ]]; then
        log_warning "Debian $nxt 尚不支持，当前版本已是最新"
        exit 0
    fi

    run_apt_upgrade_pipeline \
        "debian" "Debian" "$cur" "$cur_name" "$cur_stat" \
        "$nxt" "$nxt_name" "$nxt_stat" \
        "debian-archive-keyring" "write_debian_sources"
}

# ── [Module: 51_driver_ubuntu.sh] ──────────────────────────────────────────────────

# ── Ubuntu 镜像选择（非 amd64 自动切换 ubuntu-ports）──────────────────────────
get_ubuntu_mirror_info() {
    local arch host="" path mirror_url security_url
    arch=$(uname -m)

    case "${MIRROR:-default}" in
        cn|china) host="mirrors.aliyun.com" ;;
        tuna)     host="mirrors.tuna.tsinghua.edu.cn" ;;
        ustc)     host="mirrors.ustc.edu.cn" ;;
    esac

    case "$arch" in
        aarch64|arm64|armv7l|armhf|ppc64el|s390x|riscv64)
            path="ubuntu-ports"
            if [[ -n "$host" ]]; then
                mirror_url="http://${host}/${path}"
            else
                mirror_url="http://ports.ubuntu.com/${path}"
            fi
            security_url="$mirror_url"
            ;;
        *)
            path="ubuntu"
            if [[ -n "$host" ]]; then
                mirror_url="http://${host}/${path}"
                security_url="$mirror_url"
            else
                mirror_url="http://archive.ubuntu.com/${path}"
                security_url="http://security.ubuntu.com/${path}"
            fi
            ;;
    esac

    if [[ -n "$host" ]]; then
        echo "${host}|${mirror_url}|${security_url}"
    else
        case "$arch" in
            aarch64|arm64|armv7l|armhf|ppc64el|s390x|riscv64)
                echo "ports.ubuntu.com|${mirror_url}|${security_url}" ;;
            *)
                echo "archive.ubuntu.com|${mirror_url}|${security_url}" ;;
        esac
    fi
}

# ── Ubuntu 软件源渲染（支持原生 Deb822 .sources 与传统 .list）────────────────
render_ubuntu_sources() {
    local nxt_ver="$1"
    local nxt_codename="$2"
    local fmt="${3:-list}"
    local ubuntu_mirror_info ubuntu_mirror ubuntu_security
    ubuntu_mirror_info=$(get_ubuntu_mirror_info)
    ubuntu_mirror="${ubuntu_mirror_info#*|}"
    ubuntu_mirror="${ubuntu_mirror%%|*}"
    ubuntu_security="${ubuntu_mirror_info##*|}"

    if [[ "$fmt" == "deb822" ]]; then
        if [[ "$ubuntu_mirror" == "$ubuntu_security" ]]; then
            cat << EOF
# Ubuntu ${nxt_ver} (${nxt_codename}) - 由 ${SCRIPT_NAME} v${SCRIPT_VERSION} 自动生成
Types: deb
URIs: ${ubuntu_mirror}
Suites: ${nxt_codename} ${nxt_codename}-updates ${nxt_codename}-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
        else
            cat << EOF
# Ubuntu ${nxt_ver} (${nxt_codename}) - 由 ${SCRIPT_NAME} v${SCRIPT_VERSION} 自动生成
Types: deb
URIs: ${ubuntu_mirror}
Suites: ${nxt_codename} ${nxt_codename}-updates
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: ${ubuntu_security}
Suites: ${nxt_codename}-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
        fi
    else
        cat << EOF
# Ubuntu ${nxt_ver} (${nxt_codename}) - 由 ${SCRIPT_NAME} v${SCRIPT_VERSION} 自动生成
deb ${ubuntu_mirror} ${nxt_codename} main restricted universe multiverse
deb ${ubuntu_mirror} ${nxt_codename}-updates main restricted universe multiverse
deb ${ubuntu_security} ${nxt_codename}-security main restricted universe multiverse
EOF
    fi
}

write_ubuntu_sources() {
    local nxt_ver="$1"
    local nxt_codename="$2"
    local fmt
    fmt=$(resolve_sources_format "ubuntu" "$nxt_ver")

    if [[ "$fmt" == "deb822" ]]; then
        log_info "写入原生 Deb822 软件源: /etc/apt/sources.list.d/ubuntu.sources"
        $USE_SUDO mkdir -p /etc/apt/sources.list.d
        render_ubuntu_sources "$nxt_ver" "$nxt_codename" "deb822" \
            | $USE_SUDO tee /etc/apt/sources.list.d/ubuntu.sources >/dev/null
        cat << EOF | $USE_SUDO tee /etc/apt/sources.list >/dev/null
# Ubuntu ${nxt_ver} (${nxt_codename}) 软件源已迁移至 /etc/apt/sources.list.d/ubuntu.sources (Deb822)
# 由 ${SCRIPT_NAME} v${SCRIPT_VERSION} 自动生成
EOF
    else
        log_info "写入传统软件源: /etc/apt/sources.list"
        render_ubuntu_sources "$nxt_ver" "$nxt_codename" "list" \
            | $USE_SUDO tee /etc/apt/sources.list >/dev/null
    fi
    log_success "Ubuntu 软件源配置完成 (格式: ${fmt})"
}

# ── Ubuntu LTS 状态检查仪表盘 ────────────────────────────────────────────────
check_upgrade_ubuntu() {
    local cur nxt cur_info nxt_info cur_name cur_stat nxt_name nxt_stat
    cur=$(get_current_version) || true
    if [[ -z "$cur" ]]; then
        log_error "无法确定 Ubuntu 版本，请检查 /etc/os-release 或安装 lsb_release"
        return 1
    fi
    cur_info=$(get_version_info "$cur" "ubuntu")
    cur_name=$(echo "$cur_info" | cut -d'|' -f1)
    cur_stat=$(echo "$cur_info" | cut -d'|' -f2)
    nxt=$(get_next_version "$cur" "ubuntu")

    ui_panel_title "Ubuntu 升级状态检查仪表盘"
    ui_badge INFO "当前版本" "Ubuntu $cur ($cur_name) [$cur_stat]"

    if [[ -z "$nxt" ]]; then
        if [[ "$cur_stat" == "unsupported" ]]; then
            ui_badge WARN "升级状态" "当前版本不在支持列表（LTS: 20.04~26.04；Beta/过渡: 24.10~27.04）"
        elif [[ "$cur_stat" == "beta" ]]; then
            ui_badge INFO "升级状态" "当前已是最新开发/Beta 版本 (Ubuntu $cur $cur_name)"
        elif [[ "$cur_stat" == "interim" ]]; then
            ui_badge WARN "升级状态" "当前为非 LTS 过渡版，默认跳过；请使用 --allow-beta 升级到后续版本"
        else
            ui_badge OK "升级状态" "已是最新支持的 LTS 版本（可用 --allow-beta 升至 26.10 stonking / 27.04 beta）"
        fi
    else
        nxt_info=$(get_version_info "$nxt" "ubuntu")
        nxt_name=$(echo "$nxt_info" | cut -d'|' -f1)
        nxt_stat=$(echo "$nxt_info" | cut -d'|' -f2)
        if [[ "$nxt_stat" =~ interim|beta ]]; then
            ui_badge WARN "可升级到" "Ubuntu $nxt ($nxt_name) [$nxt_stat]（非 LTS / Beta 通道）"
        else
            ui_badge OK "可升级到" "Ubuntu $nxt ($nxt_name) [$nxt_stat]"
        fi
    fi

    ui_badge INFO "运行环境" "$(detect_virt_type) | 启动: $(detect_boot_mode) | 引导盘: $(detect_boot_disk || echo '未检测到')"
    ui_badge INFO "运行内核" "$(uname -r 2>/dev/null || echo '未知')"
    ui_badge INFO "根分区" "$(df -Ph / 2>/dev/null | awk 'NR==2{printf "已用 %s，可用 %s (%s)", $3, $4, $5}')"
    if ! is_container && has_separate_boot_mount; then
        ui_badge INFO "/boot 分区" "$(df -Ph /boot 2>/dev/null | awk 'NR==2{printf "已用 %s，可用 %s (%s)", $3, $4, $5}')"
    fi
    ui_badge INFO "内存 / Swap" "$(get_mem_total_mb)MB / $(get_swap_total_mb)MB"

    local ubuntu_mirror_info ubuntu_ping_host ubuntu_check_url
    ubuntu_mirror_info=$(get_ubuntu_mirror_info)
    ubuntu_ping_host="${ubuntu_mirror_info%%|*}"
    ubuntu_check_url="${ubuntu_mirror_info#*|}"
    ubuntu_check_url="${ubuntu_check_url%%|*}"

    if command -v ping >/dev/null 2>&1 && ping -c 1 -W 5 "$ubuntu_ping_host" >/dev/null 2>&1; then
        ui_badge OK "网络连通" "可连接 ${ubuntu_ping_host}"
    elif http_probe_url "$ubuntu_check_url" 8; then
        ui_badge OK "网络连通" "HTTP 可达 ${ubuntu_check_url}"
    else
        ui_badge WARN "网络连通" "无法连接 ${ubuntu_ping_host}（建议使用 --mirror=auto 或 --ipv4）"
    fi

    if command -v uptime >/dev/null 2>&1; then
        local load_avg
        load_avg=$(uptime 2>/dev/null | awk -F'load average:' '{print $2}' | awk '{print $1}' | tr -d ',')
        ui_badge INFO "系统负载" "${load_avg:-未知}"
    fi

    local broken=0
    if command -v dpkg >/dev/null 2>&1; then
        broken=$(dpkg --get-selections 2>/dev/null | grep -c "deinstall" || true)
        [[ "$broken" =~ ^[0-9]+$ ]] || broken=0
    fi
    if (( broken > 0 )); then
        ui_badge WARN "残留状态包" "发现 $broken 个 deinstall 状态包"
    else
        ui_badge OK "软件包状态" "正常"
    fi

    ui_panel_hr "─"
    if [[ -n "$nxt" ]]; then
        echo "建议操作: sudo bash ${SCRIPT_NAME} --preflight  →  sudo bash ${SCRIPT_NAME}"
    fi
}

# ── Ubuntu LTS 升级入口 ──────────────────────────────────────────────────────
ubuntu_upgrade() {
    local version_id
    version_id=$(get_current_version) || true
    if [[ -z "$version_id" ]]; then
        log_error "无法检测当前 Ubuntu 版本，退出"
        exit 1
    fi

    if [[ -z "${UBUNTU_CODENAME[$version_id]:-}" ]]; then
        log_error "不支持的 Ubuntu 版本: $version_id（LTS: 20.04~26.04；过渡/Beta: 24.10~27.04）"
        exit 1
    fi

    local cur_codename="${UBUNTU_CODENAME[$version_id]}"
    local cur_stat="${UBUNTU_STATUS[$version_id]}"
    local nxt_version
    nxt_version=$(get_next_version "$version_id" "ubuntu")

    log_info "${PROJECT_NAME} v${SCRIPT_VERSION} | 当前: Ubuntu $version_id ($cur_codename) [$cur_stat]"

    if [[ -z "$nxt_version" ]]; then
        if [[ "$cur_stat" == "beta" ]]; then
            log_success "当前已是最新开发/Beta 版本 Ubuntu $version_id ($cur_codename)"
        elif [[ "$cur_stat" == "interim" ]]; then
            log_warning "当前为非 LTS 过渡版本 Ubuntu $version_id ($cur_codename)"
            log_info "提示: 默认稳定模式仅支持 LTS；如需继续升级请加 --allow-beta / --allow-testing"
        else
            log_success "已是最新支持的 LTS 版本 Ubuntu $version_id ($cur_codename)"
            log_info "提示: 如需升至 Ubuntu 26.10 (stonking) / 27.04 (tenacious beta)，可使用 --allow-beta"
        fi
        exit 0
    fi

    local nxt_codename="${UBUNTU_CODENAME[$nxt_version]}"
    local nxt_stat="${UBUNTU_STATUS[$nxt_version]}"

    run_apt_upgrade_pipeline \
        "ubuntu" "Ubuntu" "$version_id" "$cur_codename" "$cur_stat" \
        "$nxt_version" "$nxt_codename" "$nxt_stat" \
        "ubuntu-keyring" "write_ubuntu_sources"
}

# ── [Module: 52_driver_alpine.sh] ──────────────────────────────────────────────────

# ── Alpine Linux 镜像与软件源渲染 ────────────────────────────────────────────
get_alpine_mirror_base() {
    case "${MIRROR:-default}" in
        cn|china) echo "https://mirrors.aliyun.com/alpine" ;;
        tuna)     echo "https://mirrors.tuna.tsinghua.edu.cn/alpine" ;;
        ustc)     echo "https://mirrors.ustc.edu.cn/alpine" ;;
        *)        echo "https://dl-cdn.alpinelinux.org/alpine" ;;
    esac
}

render_alpine_repositories() {
    local target_ver="$1"
    local base repo_branch
    base=$(get_alpine_mirror_base)
    if [[ "$target_ver" == "edge" ]]; then
        repo_branch="edge"
    else
        repo_branch="v${target_ver}"
    fi
    cat << EOF
# Alpine Linux ${repo_branch} - 由 ${SCRIPT_NAME} v${SCRIPT_VERSION} 自动生成
${base}/${repo_branch}/main
${base}/${repo_branch}/community
EOF
}

# ── Alpine 状态检查仪表盘 ────────────────────────────────────────────────────
check_upgrade_alpine() {
    local cur nxt cur_info cur_stat
    cur=$(get_current_version) || true
    if [[ -z "$cur" ]]; then
        log_error "无法确定 Alpine Linux 版本，请检查 /etc/alpine-release"
        return 1
    fi
    cur_info=$(get_version_info "$cur" "alpine")
    cur_stat=$(echo "$cur_info" | cut -d'|' -f2)
    nxt=$(get_next_version "$cur" "alpine")

    ui_panel_title "Alpine Linux 升级状态检查仪表盘"
    local cur_label="v${cur}"
    [[ "$cur" == "edge" ]] && cur_label="edge"
    ui_badge INFO "当前版本" "Alpine Linux ${cur_label} [${cur_stat}]"
    if [[ -z "$nxt" ]]; then
        if [[ "$cur_stat" == "unsupported" || "$cur_stat" == "eol" ]]; then
            ui_badge WARN "升级状态" "当前版本不在自动升级范围（支持 3.19 → 3.25 及 edge）"
        elif [[ "$cur" == "edge" ]]; then
            ui_badge INFO "升级状态" "当前为滚动测试分支 Alpine edge，已是最高分支"
        else
            ui_badge OK "升级状态" "已是最新支持的 Alpine 稳定分支（可用 --allow-beta 升至 edge 滚动版）"
        fi
    else
        if [[ "$nxt" == "edge" ]]; then
            ui_badge WARN "可升级到" "Alpine Linux edge [beta / rolling]"
        else
            ui_badge OK "可升级到" "Alpine Linux v${nxt} [stable]"
        fi
    fi

    ui_badge INFO "运行环境" "$(detect_virt_type) | 内核: $(uname -r 2>/dev/null || echo '未知')"
    ui_badge INFO "根分区" "$(df -Ph / 2>/dev/null | awk 'NR==2{printf "已用 %s，可用 %s (%s)", $3, $4, $5}')"
    ui_badge INFO "内存 / Swap" "$(get_mem_total_mb)MB / $(get_swap_total_mb)MB"

    local alpine_mirror
    alpine_mirror=$(get_alpine_mirror_base)
    if http_probe_url "${alpine_mirror}/" 8; then
        ui_badge OK "网络连通" "可达 ${alpine_mirror}"
    else
        ui_badge WARN "网络连通" "无法连接 ${alpine_mirror}（可尝试 --mirror=auto 或 --ipv4）"
    fi

    if command -v apk >/dev/null 2>&1; then
        ui_badge OK "包管理器" "apk 可用"
    else
        ui_badge FAIL "包管理器" "未找到 apk 命令"
    fi
}

preflight_alpine() {
    ui_section "Alpine Linux 升级前深度预检"
    command -v apk >/dev/null 2>&1 || { log_error "未找到 apk 包管理器"; return 1; }
    check_upgrade_capacity "alpine"
    if [[ ! -r /etc/apk/repositories ]]; then
        log_error "无法读取 /etc/apk/repositories"
        return 1
    fi
    if ! $USE_SUDO apk fix --simulate >/dev/null 2>&1; then
        log_warning "apk 模拟修复返回非零，请检查当前包数据库状态: apk fix --simulate"
    fi
    log_success "Alpine Linux 深度预检通过"
}

cleanup_alpine() {
    ui_section "Alpine Linux 系统清理"
    local before after
    before=$(df -Ph / | awk 'NR==2{printf "已用 %s / 总计 %s (%s)", $3, $2, $5}' 2>/dev/null)
    log_info "清理前根分区: $before"
    $USE_SUDO apk cache clean 2>/dev/null || true
    after=$(df -Ph / | awk 'NR==2{printf "已用 %s / 总计 %s (%s)", $3, $2, $5}' 2>/dev/null)
    log_info "清理后根分区: $after"
    log_success "Alpine 缓存清理完成"
}

# ── Alpine 逐级升级主流程 ────────────────────────────────────────────────────
alpine_upgrade() {
    local cur nxt cur_info cur_stat
    cur=$(get_current_version) || true
    if [[ -z "$cur" ]]; then
        log_error "无法检测当前 Alpine 版本，退出"
        exit 1
    fi
    cur_info=$(get_version_info "$cur" "alpine")
    cur_stat=$(echo "$cur_info" | cut -d'|' -f2)
    nxt=$(get_next_version "$cur" "alpine")

    local cur_label="v${cur}"
    [[ "$cur" == "edge" ]] && cur_label="edge"
    log_info "${PROJECT_NAME} v${SCRIPT_VERSION} | 当前: Alpine Linux ${cur_label} [${cur_stat}]"
    if [[ -z "$nxt" ]]; then
        if [[ "$cur_stat" == "unsupported" || "$cur_stat" == "eol" ]]; then
            log_error "Alpine ${cur_label} 不在当前支持的相邻升级路径中（3.19 → 3.25 / edge）"
            exit 1
        elif [[ "$cur" == "edge" ]]; then
            log_success "当前已在滚动测试分支 Alpine edge，可直接执行 apk upgrade --available 保持更新"
            exit 0
        fi
        log_success "已是最新支持的 Alpine Linux 稳定版本 ${cur_label}"
        log_info "提示: 如需升至 edge 滚动测试版，可使用 --allow-beta / --allow-testing"
        exit 0
    fi

    local nxt_label="v${nxt}"
    [[ "$nxt" == "edge" ]] && nxt_label="edge"

    check_pending_reboot_state || exit 1
    show_startup_risk_banner "Alpine Linux" "$cur" "$nxt" "$nxt_label"

    if [[ "$nxt" == "edge" ]]; then
        log_warning "目标为滚动测试分支 Alpine edge (beta)，不建议生产环境使用"
        if [[ "${FORCE:-0}" != "1" ]]; then
            get_user_confirmation "输入 'YES' 确认升级到 Alpine edge，或回车取消: " \
                || { log_info "已取消"; exit 0; }
        fi
    else
        confirm_stable_upgrade "Alpine Linux" "$cur" "$nxt" "$nxt_label"
    fi

    if [[ "${DRY_RUN:-0}" == "1" ]]; then
        ui_section "模拟模式 (--dry-run): Alpine ${cur_label} → ${nxt_label}"
        preflight_alpine || return 1
        log_info "目标软件源预览:"
        render_alpine_repositories "$nxt" >&2
        $USE_SUDO apk upgrade --simulate 2>&1 | tail -n 15 >&2 || true
        log_success "模拟完成：未修改 /etc/apk/repositories 或任何软件包"
        return 0
    fi

    mkdir -p "$RUN_DIR"
    local backup_dir repo_bak apk_log
    backup_dir=$(save_network_config)
    repo_bak="/etc/apk/repositories.backup.${RUN_ID}"
    apk_log="${RUN_DIR}/apk-upgrade.log"

    ui_stage_start 1 3 "预检并备份 /etc/apk/repositories"
    preflight_alpine || exit 1
    if ! $USE_SUDO cp -a /etc/apk/repositories "$repo_bak"; then
        log_error "无法备份 /etc/apk/repositories，已在覆盖前停止"
        exit 1
    fi
    write_restore_guide "$backup_dir" "Alpine Linux" "$cur" "$nxt" "$repo_bak"
    ui_stage_done "阶段 1 完成"

    ui_stage_start 2 3 "切换软件源至 ${nxt_label} 并执行 apk upgrade --available"
    render_alpine_repositories "$nxt" | $USE_SUDO tee /etc/apk/repositories >/dev/null
    if ! $USE_SUDO apk update 2>&1 | tee "$apk_log"; then
        KEEP_RUN_DIR=1
        log_error "apk update 失败（绝不自动使用 --allow-untrusted），完整日志: $apk_log"
        exit 1
    fi
    if ! $USE_SUDO apk upgrade --available 2>&1 | tee -a "$apk_log"; then
        KEEP_RUN_DIR=1
        log_error "apk upgrade --available 失败，完整日志: $apk_log"
        exit 1
    fi
    ui_stage_done "阶段 2 完成"

    ui_stage_start 3 3 "验收升级结果"
    fix_network_config "$backup_dir"
    local new_ver
    new_ver=$(get_current_version) || true
    ui_stage_done "阶段 3 完成"

    if [[ "$new_ver" == "$nxt" ]]; then
        record_upgrade_state "alpine" "$cur" "$nxt"
        show_upgrade_summary_card "Alpine Linux" "$cur" "$nxt" "$nxt_label" "$backup_dir"
        if [[ "${AUTO_REBOOT:-0}" == "1" ]]; then
            safe_reboot
        else
            log_info "未启用 --auto-reboot，请在维护窗口内手动重启: reboot"
        fi
    else
        log_error "Alpine 升级验证失败！期望: ${nxt_label}，检测到: ${new_ver:-空}"
        exit 1
    fi
}

# ── [Module: 53_driver_el.sh] ──────────────────────────────────────────────────

# ── Enterprise Linux (Rocky / AlmaLinux) ELevate / Leapp 驱动 ────────────────
# 硬安全边界：严禁跨大版本执行裸 dnf distro-sync；大版本迁移严格通过官方
# ELevate + Leapp 离线升级（preupgrade 无阻塞项 → upgrade → 重启进入升级 initramfs）。

get_el_leapp_data_pkg() {
    local os_id="${1:-$(get_os_id)}"
    case "$os_id" in
        rocky)     echo "leapp-data-rocky" ;;
        almalinux) echo "leapp-data-almalinux" ;;
        *)         echo "" ;;
    esac
}

check_upgrade_el() {
    local os_id distro cur nxt cur_info cur_stat data_pkg
    os_id=$(get_os_id)
    distro=$(get_distro_display_name "$os_id")
    cur=$(get_current_version) || true
    if [[ -z "$cur" ]]; then
        log_error "无法确定 ${distro} 版本，请检查 /etc/os-release"
        return 1
    fi
    cur_info=$(get_version_info "$cur" "$os_id")
    cur_stat=$(echo "$cur_info" | cut -d'|' -f2)
    nxt=$(get_next_version "$cur" "$os_id")
    data_pkg=$(get_el_leapp_data_pkg "$os_id")

    ui_panel_title "${distro} 升级状态检查仪表盘"
    ui_badge INFO "当前版本" "${distro} ${cur} [${cur_stat}]"
    if [[ -z "$nxt" ]]; then
        if [[ "$cur_stat" == "unsupported" ]]; then
            ui_badge WARN "升级状态" "当前版本不在支持列表（支持 EL 8 → 9 → 10）"
        else
            ui_badge OK "升级状态" "已是最新支持的 ${distro} 大版本"
        fi
    else
        ui_badge OK "可升级到" "${distro} ${nxt}（通过 ELevate / Leapp 离线编排）"
    fi

    ui_badge INFO "运行环境" "$(detect_virt_type) | 启动: $(detect_boot_mode) | 内核: $(uname -r 2>/dev/null || echo '未知')"
    ui_badge INFO "根分区" "$(df -Ph / 2>/dev/null | awk 'NR==2{printf "已用 %s，可用 %s (%s)", $3, $4, $5}')"
    ui_badge INFO "内存 / Swap" "$(get_mem_total_mb)MB / $(get_swap_total_mb)MB"

    if command -v leapp >/dev/null 2>&1; then
        ui_badge OK "ELevate/Leapp" "已安装 leapp（数据组件: ${data_pkg}）"
    else
        ui_badge WARN "ELevate/Leapp" "未安装 leapp；跨大版本前需按官方指引安装 elevate-release 与 ${data_pkg}"
    fi
}

preflight_el() {
    local os_id distro data_pkg
    os_id=$(get_os_id)
    distro=$(get_distro_display_name "$os_id")
    data_pkg=$(get_el_leapp_data_pkg "$os_id")

    ui_section "${distro} 升级前深度预检 (ELevate / Leapp)"
    command -v dnf >/dev/null 2>&1 || { log_error "未找到 dnf 包管理器"; return 1; }
    check_upgrade_capacity "$os_id"

    if ! command -v leapp >/dev/null 2>&1; then
        log_error "未检测到 leapp 工具；${distro} 跨大版本升级严禁裸跑 dnf distro-sync，必须通过官方 ELevate / Leapp 离线升级"
        log_info "安装参考（确认官方校验源后手动执行）:"
        log_info "  1. sudo dnf update -y && sudo reboot"
        log_info "  2. 安装对应版本的 elevate-release 后执行: sudo dnf install -y leapp-upgrade ${data_pkg}"
        log_info "  3. 重新运行: sudo bash ${SCRIPT_NAME} --preflight"
        return 1
    fi

    mkdir -p "$RUN_DIR"
    local leapp_log="${RUN_DIR}/leapp-preupgrade.log"
    log_info "执行 leapp preupgrade 预检..."
    if ! $USE_SUDO leapp preupgrade 2>&1 | tee "$leapp_log"; then
        KEEP_RUN_DIR=1
        log_error "leapp preupgrade 发现阻塞项（Inhibitor），已停止升级"
        log_error "请查看报告并逐项解决阻塞: /var/log/leapp/leapp-report.txt"
        log_error "完整日志: $leapp_log"
        return 1
    fi

    if [[ -f /var/log/leapp/leapp-report.txt ]] \
       && grep -qi '(inhibitor)' /var/log/leapp/leapp-report.txt 2>/dev/null; then
        KEEP_RUN_DIR=1
        log_error "/var/log/leapp/leapp-report.txt 仍包含阻塞项 (inhibitor)，已阻止升级"
        return 1
    fi

    log_success "${distro} leapp preupgrade 无阻塞项，具备离线升级条件"
}

cleanup_el() {
    ui_section "Enterprise Linux 系统清理 (DNF)"
    local before after
    before=$(df -Ph / | awk 'NR==2{printf "已用 %s / 总计 %s (%s)", $3, $2, $5}' 2>/dev/null)
    log_info "清理前根分区: $before"
    $USE_SUDO dnf autoremove -y 2>&1 | tail -5 || true
    $USE_SUDO dnf clean all 2>/dev/null || true
    after=$(df -Ph / | awk 'NR==2{printf "已用 %s / 总计 %s (%s)", $3, $2, $5}' 2>/dev/null)
    log_info "清理后根分区: $after"
    log_success "DNF 清理完成"
}

el_upgrade() {
    local os_id distro cur nxt cur_info cur_stat
    os_id=$(get_os_id)
    distro=$(get_distro_display_name "$os_id")
    cur=$(get_current_version) || true
    if [[ -z "$cur" ]]; then
        log_error "无法检测当前 ${distro} 版本，退出"
        exit 1
    fi
    cur_info=$(get_version_info "$cur" "$os_id")
    cur_stat=$(echo "$cur_info" | cut -d'|' -f2)
    nxt=$(get_next_version "$cur" "$os_id")

    log_info "${PROJECT_NAME} v${SCRIPT_VERSION} | 当前: ${distro} ${cur} [${cur_stat}]"
    if [[ -z "$nxt" ]]; then
        if [[ "$cur_stat" == "unsupported" ]]; then
            log_error "不支持的 ${distro} 版本: ${cur}（仅支持 EL 8 → 9 → 10）"
            exit 1
        fi
        log_success "已是最新支持的 ${distro} 版本 ${cur}"
        exit 0
    fi

    check_pending_reboot_state || exit 1
    show_startup_risk_banner "$distro" "$cur" "$nxt" "EL${nxt} (Leapp 离线升级)"
    confirm_stable_upgrade "$distro" "$cur" "$nxt" "EL${nxt}"

    if [[ "${DRY_RUN:-0}" == "1" ]]; then
        ui_section "模拟模式 (--dry-run): ${distro} ${cur} → ${nxt}"
        preflight_el || return 1
        log_success "模拟完成：已通过 leapp preupgrade，未修改系统或触发重启"
        return 0
    fi

    local backup_dir repo_bak
    backup_dir=$(save_network_config)
    repo_bak="${backup_dir}/yum.repos.d.bak"
    $USE_SUDO cp -a /etc/yum.repos.d "$repo_bak" 2>/dev/null || true
    write_restore_guide "$backup_dir" "$distro" "$cur" "$nxt" "$repo_bak"

    ui_stage_start 1 3 "执行 Leapp 预检门控 (leapp preupgrade)"
    preflight_el || exit 1
    ui_stage_done "阶段 1 完成"

    ui_stage_start 2 3 "准备离线升级事务 (leapp upgrade)"
    local leapp_up_log="${RUN_DIR}/leapp-upgrade.log"
    if ! $USE_SUDO leapp upgrade 2>&1 | tee "$leapp_up_log"; then
        KEEP_RUN_DIR=1
        log_error "leapp upgrade 失败，请检查 /var/log/leapp/leapp-report.txt 与 $leapp_up_log"
        exit 1
    fi
    ui_stage_done "阶段 2 完成"

    ui_stage_start 3 3 "离线升级就绪"
    record_upgrade_state "$os_id" "$cur" "$nxt"
    ui_stage_done "阶段 3 完成"

    show_upgrade_summary_card "$distro" "$cur" "$nxt" "EL${nxt} 待重启完成离线阶段" "$backup_dir"
    log_warning "ELevate / Leapp 采用离线阶段升级：下次重启将自动进入升级 initramfs 完成最终迁移，请务必保持 VNC / 控制台在线！"

    if [[ "${AUTO_REBOOT:-0}" == "1" ]]; then
        safe_reboot
    else
        log_info "未启用 --auto-reboot，请在确认控制台可用后手动重启: sudo reboot"
    fi
}

# ── [Module: 60_self_update.sh] ──────────────────────────────────────────────────

# ── 脚本自更新（固定标签 + GitHub/CDN 双源 SHA-256 + wget/curl 回退）─────────
get_script_version_from_file() {
    local file="$1"
    awk -F'"' '$1 == "SCRIPT_VERSION=" {print $2; exit}' "$file" 2>/dev/null
}

self_update_mode() {
    local script_path
    if command -v realpath >/dev/null 2>&1; then
        script_path="$(realpath "$0")"
    else
        script_path="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
    fi

    if [[ ! -w "$script_path" ]]; then
        log_error "无写入权限: $script_path"
        log_error "请使用 root 或 sudo 运行: sudo $0 --self-update"
        return 1
    fi

    ui_section "检查并安全更新脚本 (--self-update)"
    mkdir -p "$RUN_DIR"
    local tmp_file="$RUN_DIR/self-update-main.sh"
    log_info "当前版本: v${SCRIPT_VERSION}"

    if ! command -v wget >/dev/null 2>&1 && ! command -v curl >/dev/null 2>&1; then
        log_error "未找到 wget 或 curl，无法执行自更新"
        return 1
    fi

    log_info "探测最新版本元数据..."
    local download_url="$SCRIPT_REPO"
    if ! http_download_file "$download_url" "$tmp_file" 15; then
        log_warning "主地址下载失败，尝试 CDN 回退地址..."
        download_url="$SCRIPT_REPO_CDN"
        if ! http_download_file "$download_url" "$tmp_file" 30; then
            log_error "所有下载地址均失败，请检查网络或尝试 --ipv4"
            rm -f "$tmp_file"
            return 1
        fi
    fi

    local remote_version
    remote_version=$(get_script_version_from_file "$tmp_file")
    if [[ ! "$remote_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        log_error "无法解析远程版本，请手动下载: $download_url"
        rm -f "$tmp_file"
        return 1
    fi

    log_info "远程版本: v${remote_version}"
    if [[ "$remote_version" == "$SCRIPT_VERSION" ]]; then
        log_success "已是最新版本 v${SCRIPT_VERSION}"
        rm -f "$tmp_file"
        return 0
    fi

    if [[ "$(printf '%s\n%s\n' "$SCRIPT_VERSION" "$remote_version" | sort -V | awk 'NR==1 {print}')" != "$SCRIPT_VERSION" ]]; then
        log_error "拒绝自更新降级: v${SCRIPT_VERSION} → v${remote_version}"
        rm -f "$tmp_file"
        return 1
    fi

    command -v sha256sum >/dev/null 2>&1 || {
        log_error "缺少 sha256sum，无法验证自更新内容"
        rm -f "$tmp_file"
        return 1
    }

    # main 仅用于发现版本；真正安装内容必须来自固定 tag，且 GitHub 与 CDN 哈希一致。
    local tag="v${remote_version}"
    local primary_tag_url="https://raw.githubusercontent.com/everett7623/DistroLift/${tag}/distro_upgrade.sh"
    local cdn_tag_url="https://cdn.jsdelivr.net/gh/everett7623/DistroLift@${tag}/distro_upgrade.sh"
    local primary_file cdn_file primary_hash cdn_hash fixed_version
    primary_file="$RUN_DIR/self-update-tag-primary.sh"
    cdn_file="$RUN_DIR/self-update-tag-cdn.sh"
    if ! http_download_file "$primary_tag_url" "$primary_file" 30 \
      || ! http_download_file "$cdn_tag_url" "$cdn_file" 30; then
        log_error "无法从 GitHub 与 CDN 同时取得固定版本 $tag，已拒绝更新"
        rm -f "$tmp_file" "$primary_file" "$cdn_file"
        return 1
    fi

    primary_hash=$(sha256sum "$primary_file" | awk '{print $1}')
    cdn_hash=$(sha256sum "$cdn_file" | awk '{print $1}')
    if [[ "$primary_hash" != "$cdn_hash" ]]; then
        log_error "固定版本 $tag 的 GitHub/CDN 内容不一致，已拒绝更新"
        rm -f "$tmp_file" "$primary_file" "$cdn_file"
        return 1
    fi

    fixed_version=$(get_script_version_from_file "$primary_file")
    if [[ "$fixed_version" != "$remote_version" ]]; then
        log_error "固定版本 $tag 的脚本元数据为 v${fixed_version:-未知}，已拒绝更新"
        rm -f "$tmp_file" "$primary_file" "$cdn_file"
        return 1
    fi

    mv -f "$primary_file" "$tmp_file"
    rm -f "$cdn_file"

    if ! bash -n "$tmp_file" 2>/dev/null; then
        log_error "远程脚本语法检查失败，拒绝更新"
        rm -f "$tmp_file"
        return 1
    fi

    local backup
    backup="$(dirname "$script_path")/${SCRIPT_NAME}.v${SCRIPT_VERSION}.${RUN_ID}.bak"
    if ! cp -p -- "$script_path" "$backup" 2>/dev/null; then
        log_error "无法备份当前脚本，已拒绝覆盖: $backup"
        rm -f "$tmp_file"
        return 1
    fi
    log_info "已备份当前版本: $backup"

    local replacement
    replacement="$(dirname "$script_path")/.${SCRIPT_NAME}.update.$$"
    if ! cp -- "$tmp_file" "$replacement" \
      || ! chmod --reference="$script_path" "$replacement" \
      || ! mv -f -- "$replacement" "$script_path"; then
        rm -f -- "$replacement" "$tmp_file"
        log_error "脚本原子替换失败，当前版本未被完整更新"
        return 1
    fi
    rm -f "$tmp_file"

    log_success "更新完成: v${SCRIPT_VERSION} → v${remote_version}"
    log_info "重新运行以使用新版本: $0 --help"
}

# ── 脱敏系统诊断报告生成 (--report) ──────────────────────────────────────────
sanitize_sensitive_text() {
    sed -E \
        -e 's#(https?://)[^/@[:space:]]+:[^/@[:space:]]+@#\1***:***@#g' \
        -e 's/(password|passwd|token|secret|apikey|api_key)([[:space:]]*[:=][[:space:]]*)[^[:space:]]+/\1\2***REDACTED***/gi'
}

report_mode() {
    local report_file="${TMPDIR:-/tmp}/distrolift-report-${RUN_ID}.txt"
    ui_section "生成脱敏系统诊断报告 (--report)"

    {
        printf '=== DistroLift Diagnostic Report ===\n'
        printf 'Version   : %s (%s)\n' "$SCRIPT_VERSION" "$SCRIPT_DATE"
        printf 'Timestamp : %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
        printf 'OS ID     : %s\n' "$(get_os_id || echo unknown)"
        printf 'Arch      : %s\n' "$(uname -m 2>/dev/null || echo unknown)"
        printf 'Kernel    : %s\n' "$(uname -r 2>/dev/null || echo unknown)"
        printf 'Virt      : %s\n' "$(detect_virt_type)"
        printf 'Boot Mode : %s\n' "$(detect_boot_mode)"
        printf 'Boot Disk : %s\n' "$(detect_boot_disk || echo none)"
        printf 'Mem/Swap  : %sMB / %sMB\n' "$(get_mem_total_mb)" "$(get_swap_total_mb)"
        printf '/usr-merge: bin=%s lib=%s\n\n' "$([[ -L /bin ]] && echo symlink || echo dir)" "$([[ -L /lib ]] && echo symlink || echo dir)"

        printf '--- /etc/os-release ---\n'
        cat /etc/os-release 2>/dev/null || echo '(missing)'

        printf '\n--- Disk Usage (df -Ph) ---\n'
        df -Ph / /boot /var 2>/dev/null || true

        printf '\n--- Block Devices (lsblk raw) ---\n'
        lsblk -d -n -p -r -o NAME,TYPE,SIZE 2>/dev/null || true

        printf '\n--- Repositories (Sanitized) ---\n'
        if [[ -f /etc/apt/sources.list || -d /etc/apt/sources.list.d ]]; then
            grep -RhsE '^(deb|Types:|URIs:|Suites:|Components:|Signed-By:)' \
                /etc/apt/sources.list /etc/apt/sources.list.d 2>/dev/null \
                | sanitize_sensitive_text || true
        elif [[ -f /etc/apk/repositories ]]; then
            sanitize_sensitive_text </etc/apk/repositories 2>/dev/null || true
        elif [[ -d /etc/yum.repos.d ]]; then
            grep -RhsE '^(\[|baseurl=|mirrorlist=|enabled=)' /etc/yum.repos.d 2>/dev/null \
                | sanitize_sensitive_text || true
        fi

        if command -v dpkg >/dev/null 2>&1; then
            printf '\n--- dpkg --audit ---\n'
            dpkg --audit 2>&1 || true
            if command -v apt-mark >/dev/null 2>&1; then
                printf '\n--- apt-mark showhold ---\n'
                apt-mark showhold 2>/dev/null || true
            fi
        fi
    } >"$report_file"

    chmod 600 "$report_file" 2>/dev/null || true
    log_success "脱敏诊断报告已生成: $report_file"
    log_info "提交 Issue 前请再次确认报告中不包含任何私有内网或敏感业务信息"
}

# ── [Module: 90_main.sh] ──────────────────────────────────────────────────

# ── 跨发行版统一状态检查分流 ──────────────────────────────────────────────────
check_upgrade() {
    local os_id
    os_id=$(get_os_id)
    case "$os_id" in
        ubuntu)          check_upgrade_ubuntu ;;
        alpine)          check_upgrade_alpine ;;
        rocky|almalinux) check_upgrade_el ;;
        *)               check_upgrade_debian ;;
    esac
}

# ── 错误恢复 ──────────────────────────────────────────────────────────────────
error_recovery() {
    trap - ERR
    local code="$1"
    KEEP_RUN_DIR=1
    log_error "脚本异常退出（退出码: $code）"
    log_info "已停止自动恢复，避免在根因未解决时重复执行耗时的包管理操作"
    log_info "请查看上方首个错误；确认系统安全后再运行: $0 --fix-only 或 $0 --report"
}

# ── 清理退出（关闭临时 Swap、停止 sudo 保活、恢复本次停止的 APT 单元）────────
cleanup() {
    cleanup_temporary_swap
    if [[ "$KEEP_RUN_DIR" == "1" ]]; then
        log_warning "诊断日志已保留: $RUN_DIR"
    else
        rm -rf "$RUN_DIR" 2>/dev/null || true
    fi
    local unit
    for unit in "${STOPPED_APT_UNITS[@]}"; do
        $USE_SUDO systemctl start "$unit" 2>/dev/null || true
    done
    stop_sudo_keepalive
}
trap cleanup EXIT

# ── 入口 ──────────────────────────────────────────────────────────────────────
main() {
    setup_locale
    trap 'error_recovery $?' ERR

    local action_modes=()
    local action_options=()
    local mode os_id v vi codename status distro

    # 先完整解析所有参数，避免动作参数的位置改变其他选项的行为。
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                action_modes+=("help")
                action_options+=("$1")
                shift
                ;;
            -v|--version)
                action_modes+=("version")
                action_options+=("$1")
                shift
                ;;
            -c|--check)
                action_modes+=("check")
                action_options+=("$1")
                shift
                ;;
            --preflight|--dry-run|--menu|--cleanup|--self-update|--fix-only|--fix-grub|--report)
                action_modes+=("${1#--}")
                action_options+=("$1")
                shift
                ;;
            -d|--debug)        export DEBUG=1; shift ;;
            --yes)             export ASSUME_YES=1; shift ;;
            --force)           export FORCE=1; shift ;;
            --require-confirm) export REQUIRE_CONFIRM=1; shift ;;
            --auto-reboot)     export AUTO_REBOOT=1; shift ;;
            --stable-only)     export STABLE_ONLY=1; shift ;;
            --allow-testing|--allow-beta) export STABLE_ONLY=0; shift ;;
            --ipv4)            export IP_VERSION="4"; shift ;;
            --ipv6)            export IP_VERSION="6"; shift ;;
            --no-color)        export NO_COLOR_FLAG=1; shift ;;
            --mirror)
                shift
                [[ -z "${1:-}" ]] && { log_error "--mirror 需要参数 (cn|tuna|ustc|auto)"; exit 1; }
                export MIRROR="$1"; shift
                ;;
            --mirror=*)
                export MIRROR="${1#--mirror=}"
                [[ -z "$MIRROR" ]] && { log_error "--mirror 需要参数 (cn|tuna|ustc|auto)"; exit 1; }
                shift
                ;;
            --sources-format)
                shift
                [[ -z "${1:-}" ]] && { log_error "--sources-format 需要参数 (auto|list|deb822)"; exit 1; }
                export SOURCES_FORMAT="$1"; shift
                ;;
            --sources-format=*)
                export SOURCES_FORMAT="${1#--sources-format=}"
                [[ -z "$SOURCES_FORMAT" ]] && { log_error "--sources-format 需要参数 (auto|list|deb822)"; exit 1; }
                shift
                ;;
            *) log_error "未知选项: $1"; echo "使用 '$0 --help' 查看帮助" >&2; exit 1 ;;
        esac
    done

    init_colors
    [[ "${DEBUG:-0}" == "1" ]] && log_debug "调试模式已启用"
    [[ "${FORCE:-0}" == "1" ]] && log_warning "强制模式：跳过全部交互确认"

    if (( ${#action_modes[@]} > 1 )); then
        log_error "动作参数只能指定一个: ${action_options[*]}"
        return 1
    fi

    export STABLE_ONLY="${STABLE_ONLY:-1}"
    mode="${action_modes[0]:-upgrade}"

    if [[ "$mode" == "menu" ]]; then
        mode=$(show_interactive_menu)
        [[ "$mode" == "exit" ]] && return 0
        if [[ "$mode" == "upgrade-beta" ]]; then
            export STABLE_ONLY=0
            mode="upgrade"
        fi
    fi

    if [[ "$mode" == "dry-run" ]]; then
        export DRY_RUN=1
        mode="upgrade"
    fi

    case "$mode" in
        help)
            show_help
            return 0
            ;;
        version)
            os_id=$(get_os_id || true)
            v=$(get_current_version) || true
            if [[ -z "$v" ]]; then
                log_error "无法确定系统版本"
                exit 1
            fi
            vi=$(get_version_info "$v" "$os_id")
            IFS='|' read -r codename status <<<"$vi"
            distro=$(get_distro_display_name "$os_id")
            echo "$distro $v ($codename) [$status]"
            return 0
            ;;
        check)
            set_mirror
            check_upgrade
            return 0
            ;;
        preflight)
            set_mirror
            check_root
            check_system
            preflight_mode
            return 0
            ;;
        cleanup)
            check_root
            check_system
            cleanup_mode
            return 0
            ;;
        self-update)
            self_update_mode
            return 0
            ;;
        report)
            report_mode
            return 0
            ;;
        fix-only)
            check_root
            check_system
            fix_only_mode
            return 0
            ;;
        fix-grub)
            check_root
            if ! fix_grub_mode; then
                exit 1
            fi
            return 0
            ;;
    esac

    show_initial_startup_banner
    set_mirror
    check_root
    check_system

    os_id=$(get_os_id)
    case "$os_id" in
        ubuntu)          ubuntu_upgrade ;;
        alpine)          alpine_upgrade ;;
        rocky|almalinux) el_upgrade ;;
        *)               main_upgrade ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
