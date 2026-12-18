# shellcheck shell=bash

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
