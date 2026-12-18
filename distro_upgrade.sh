#!/bin/bash
# =============================================================================
# 项目名称: DistroLift
# 脚本名称: distro_upgrade.sh
# 描    述: Debian / Ubuntu LTS 自动逐级升级工具
#           生产入口支持 Debian 11~13 与 Ubuntu LTS 相邻升级
#           适用于 VPS、NAT VPS、物理机、虚拟机等大多数 Linux 环境
# =============================================================================
# 版本历史:
#   v1.0  2024-01-01  初始版本
#   v2.0  2024-06-01  增加 UEFI/BIOS 自动检测，NVMe 磁盘支持
#   v2.5  2024-11-01  增加网络配置备份恢复，旧内核自动清理
#   v2.6  2024-12-01  修复 GRUB 过度修复问题，改进重启确认机制
#   v2.7  2025-01-01  修复 backports/第三方源残留导致 apt update 失败问题
#                     新增升级前自动清理无效 sources，提升 apt 更新兼容性
#                     新增 --mirror 镜像源选项，优化中国大陆网络环境
#                     修复 get_current_version 在部分 VPS 上返回空的边界情况
#                     增强错误日志输出，方便排查升级失败原因
#   v3.0  2026-04-02  全面重构，提升健壮性与兼容性
#                     - 统一错误处理，关键步骤均有 fallback
#                     - 修复 sources.list.d/ 目录旧源未清理导致冲突
#                     - 改进 GRUB 检测逻辑，避免误判和过度写入
#                     - 增加磁盘空间预检，不足时自动清理旧内核
#                     - 完善帮助文档与使用示例
#   v3.1  2026-06-01  修复 Debian 12 已是最新稳定版时提示信息不显示的 bug
#                     - main_upgrade() 中提示逻辑判断取反导致提示从不显示
#                     - 更新 Debian 13 (Trixie) 状态标注为 testing/freeze
#                     - 更新 --help 中升级路径说明
#   v3.2  2026-06-01  更新 Debian 13 (Trixie) 为当前正式稳定版（2025-08-09 发布）
#                     - get_version_info: Trixie 状态从 testing/freeze 改为 stable
#                     - get_next_version: Debian 12 → 13 不再需要 --allow-testing
#                     - get_next_version: Debian 13 → 14 需要 --allow-testing（forky 为 unstable）
#                     - 最新点版本 13.5（2026-05-16），支持周期至 2030 年
#                     - 更新 --help 升级路径说明
#   v3.3  2026-06-09  安全加固：等待 APT 锁正常释放；支持 .sources；取消默认改网卡、重启网络、写 MBR 和 autoremove；补充测试、CI 与开发文档
#   v3.3.1 2026-06-09 新增 --preflight 深度检查（initramfs 预检、LD_PRELOAD 注入检测、失败诊断），优化升级后 initramfs 去重
#   v3.4  2026-06-10  代码审查与优化
#                     - 修复 dpkg --audit / --configure -a 可能触发 ERR 陷阱导致脚本中断的问题
#                     - 修复 fix_grub_mode() 中 lsblk 磁盘列表 awk 引用空字段的显示缺陷
#                     - 修复 get_current_version 策略4 缺少 forky 代号检测
#                     - 注释全面中文化，统一术语和表述
#   v3.4.1 2026-06-10  紧急修复：跨版本升级 GPG 签名验证失败
#                     - 切换软件源之前更新 debian-archive-keyring，确保包含目标版本的 GPG 密钥
#                     - apt-get update 遇到 NO_PUBKEY 错误时，临时放宽签名验证以安装密钥环后恢复验证
#   v3.4.2 2026-06-10  修复：云镜像 / 容器环境下 initramfs 预检因缺少 /var/tmp 失败
#                     - mkinitramfs 内部 mktemp 依赖 /var/tmp，部分云镜像未预置该目录
#                     - check_initramfs_health() 调用前确保 /var/tmp 存在
#   v3.5  2026-06-10  新增：升级后系统清理模式 --cleanup
#                     - 五步清理：废弃包/孤立依赖 → rc 残留配置 → 旧内核 → APT 缓存 → 旧 dpkg 配置
#                     - 清理前后显示磁盘用量对比，操作安全可重复执行
#   v3.6  2026-06-10  VPS 兼容性全面加固
#                     - ARM64 (aarch64) 架构支持：fix_grub_mode 自动检测 uname -m
#                     - 容器环境检测 (OpenVZ/LXC/Docker)：自动跳过 GRUB 和 /boot 相关操作
#                     - 非交互终端安全降级：缺失 /dev/tty 时不再崩溃（cron/systemd 环境）
#                     - EFI 目录多策略检测：findmnt → 常见路径 → /etc/fstab
#                     - 网络检测 HTTP 回退：ICMP 被阻断时尝试 wget/curl 检查镜像源
#                     - self-update CDN 回退：GitHub 不可达时自动尝试 jsDelivr CDN
#                     - GPG→404 错误分支顺序修复：两种错误同时出现时恢复路径可达
#                     - 日志文件拆分：apt-upgrade / dist-upgrade / initramfs 独立保存
#                     - 关联数组重构版本元数据：新增 Debian 版本只需追加三条记录
#                     - fix_only_mode 添加 stop_apt_units 防止定时任务抢占锁
#                     - mirror 无效值主动警告、wget 缺失提示、blkid sudo 前缀等细节修复
#   v3.7  2026-07-04  自动化与 VPS 升级成功率优化
#                     - 稳定版相邻升级默认自动继续，测试版仍需显式确认
#                     - 增加低内存 / NAT VPS 资源门槛，不合理环境在切源前停止
#                     - 低内存但可升级的 VPS 自动创建临时 swap，退出时清理
#                     - Debian / Ubuntu 共用 apt update 恢复路径，Ubuntu 使用 ubuntu-keyring
#                     - 修正 Ubuntu 26.04 LTS 代号为 resolute
#   v3.7.1 2026-07-04  品牌与启动风险确认
#                     - 项目展示名更名为 DistroLift
#                     - 真实升级前显示能力、适用范围和风险清单，确认一次后继续自动化流程
#   v3.7.2 2026-07-04  调整启动风险页结构
#                     - 将项目菜单与真实升级确认拆分，真实升级继续保留 YES 风险确认
#   v3.7.3 2026-07-04  简化默认入口体验
#                     - --preflight 保持安静预检，不显示欢迎页和风险确认
#                     - README 推荐 sudo bash distro_upgrade.sh 方式运行
#   v3.7.4 2026-07-04  启动页前移到第一屏
#                     - 默认升级入口先显示脚本信息、用途、风险和 YES 确认
#                     - 用户确认后再执行系统检查，后续稳定版流程减少交互
#   v3.7.5 2026-07-11  安全与可靠性加固
#                     - APT 临时签名验证放宽状态在正常或异常退出时均恢复
#                     - sudo 模式显式传递 DEBIAN_FRONTEND=noninteractive
#                     - 清理模式安全处理特殊文件名，自更新改为原子替换
#   v3.7.6 2026-07-12  失败路径与自更新信任加固
#                     - APT 恢复失败不再阻断 swap 和 systemd 单元清理
#                     - 消除 trusted=yes 写入与恢复状态标记之间的中断窗口
#                     - 自更新拒绝降级，并校验固定 tag 的 GitHub/CDN 内容一致性
#   v3.7.7 2026-07-12  切源前状态保护
#                     - dpkg 配置和损坏依赖修复失败时在切源前停止
#                     - 已有主 sources.list 备份失败时拒绝覆盖
#                     - 自更新临时文件纳入统一运行目录清理
#   v3.8.0 2026-07-13  VPS 存储拓扑与密钥安全加固
#                     - 取消自动 trusted=yes 密钥环安装，签名失败时安全停止
#                     - 原始主源在任何修改前备份，覆盖前不再重复备份
#                     - 支持 LVM/dm/mdraid 父磁盘解析，多磁盘拓扑不自动猜测
#                     - dpkg audit 命令失败硬阻断，未知架构拒绝 GRUB 修复
#   v3.8.1 2026-07-24  审查优化与自更新加固
#                     - 命令行参数完整解析后再执行，组合选项不再受顺序影响
#                     - 自更新校验固定标签版本，当前脚本备份失败时拒绝覆盖
#                     - 移除运行时第三方访问统计，减少无关网络请求
#   v3.8.2 2026-08-28  GRUB 升级中断修复与引导器受控写入
#                     - 常规升级不再让 grub-pc 在 dist-upgrade 事务内执行 grub-install
#                       （预设 install_devices 为空 + install_devices_empty=true），
#                       grub-install 失败不再中断整机升级
#                     - 升级完成后对唯一明确的 BIOS 引导盘做一次受控、全程记录日志的
#                       grub-install；失败只告警并要求 --fix-grub，同时阻止自动/快速重启
#                     - --fix-grub 检查 grub-install 真实退出码，失败不再假报成功，
#                       按 GPT 缺 bios_grub / 文件系统不支持 blocklists / 设备无法解析归因
#                     - 新增 grub-pc 配置失败的升级诊断分支
#   v3.8.3 2026-08-29  修复 lsblk 树形前缀污染 GRUB 目标磁盘
#                     - 物理磁盘解析强制使用 raw 输出并只接受绝对 /dev 路径，
#                       避免 `-/dev/vda、├─/dev/vda 等树枝字符传入 grub-install
#   v3.8.4 2026-10-13  审查修复：日志目录、终端降级与手动选盘加固
#                     - pre_upgrade_preparation / fix_only_mode 先创建运行日志目录，
#                       initramfs 预检被跳过时 dpkg 修复不再因 tee 失败被误判失败
#                     - /dev/tty 存在但无法打开（cron/systemd 无控制终端）时，
#                       交互确认降级为取消/默认值，不再异常退出
#                     - --check / --version 检测不到系统版本时给出明确错误并正常退出
#                     - --fix-grub 手动选择磁盘改用 raw lsblk 输出并只接受 /dev/ 路径
#   v3.8.5 2026-12-18  全项目审计修复与跨发行版加固
#                     - get_old_kernels 仅匹配带版本号的具体内核包，避免 --cleanup 误删
#                       Ubuntu / Debian 云镜像内核元包（如 linux-image-generic、linux-image-cloud-*）
#                     - --fix-grub UEFI 模式按发行版动态设置 --bootloader-id（debian/ubuntu）
#                     - 统一收口 /dev/tty 可打开性探测与 safe_read，消除 --allow-testing 路径
#                       在无控制终端环境触发 exec 0</dev/tty 异常退出的隐患
#                     - check_system / check_upgrade / cleanup_mode 统一使用 POSIX df (-P)，
#                       避免 LVM 长设备名折行导致容量解析异常
#                     - 收敛 ubuntu_upgrade 版本检测并修复 --check 对非 LTS Ubuntu 与
#                       Debian 14 testing 的状态提示，清理未调用的死函数 clean_old_kernels
# =============================================================================
# 使用方法:
#   sudo bash distro_upgrade.sh              # 正常升级（稳定版，默认）
#   sudo bash distro_upgrade.sh --allow-testing  # 允许升级到 Debian 14 Forky
#   sudo bash distro_upgrade.sh --check      # 检查升级状态
#   sudo bash distro_upgrade.sh --fix-grub   # 专门修复 GRUB
#   sudo bash distro_upgrade.sh --help       # 查看完整帮助
# =============================================================================
# 注意事项:
#   - 需要 root 或 sudo 权限
#   - 发行版升级有中断、网络失联、软件源不兼容、无法启动等风险
#   - 升级前必须创建 VPS / 云盘快照，另行备份业务数据和关键配置
#   - VPS 用户请确保有 VNC / 串口 / 控制台访问，以防重启后 SSH 断开
#   - 小内存 / NAT VPS 会先做资源门槛检查，过低配置不强行升级
#   - 默认仅支持 Debian 与 Ubuntu LTS 相邻升级，其他系统后续单独扩展
#   - Debian 13 (Trixie) 于 2025-08-09 正式发布为 stable，当前最新为 13.5
#   - Debian 12 (Bookworm) 已进入 oldstable，仍在安全支持期内
# =============================================================================

set -Ee -o pipefail

# ── 脚本元信息 ────────────────────────────────────────────────────────────────
PROJECT_NAME="DistroLift"
PROJECT_SUBTITLE="Debian / Ubuntu LTS 自动逐级升级工具"
SCRIPT_VERSION="3.8.5"
SCRIPT_NAME="distro_upgrade.sh"
SCRIPT_DATE="2026-12-18"
SCRIPT_REPO="https://raw.githubusercontent.com/everett7623/DistroLift/main/distro_upgrade.sh"
# GitHub 在国内可能被阻断，提供 CDN 回退地址
SCRIPT_REPO_CDN="https://cdn.jsdelivr.net/gh/everett7623/DistroLift@main/distro_upgrade.sh"
RUN_ID="$(date +%Y%m%d_%H%M%S)_$$"
RUN_DIR="${TMPDIR:-/tmp}/distrolift-${RUN_ID}"
APT_UPDATE_LOG="${RUN_DIR}/apt-update.log"
APT_UPGRADE_LOG="${RUN_DIR}/apt-upgrade.log"
APT_DIST_UPGRADE_LOG="${RUN_DIR}/apt-dist-upgrade.log"
INITRAMFS_POST_LOG="${RUN_DIR}/initramfs-post.log"
KEEP_RUN_DIR=0
STOPPED_APT_UNITS=()
TEMP_SWAP_FILE=""
TEMP_SWAP_CREATED=0
STARTUP_RISK_CONFIRMED=0
INTRO_BANNER_SHOWN=0
# 升级前准备阶段探测的引导信息，供升级后受控写入引导器使用
BOOT_MODE=""
BOOT_DISK=""
# 磁盘上的引导器尚未确认更新时置 1：阻止自动/快速重启并以非零码退出
BOOTLOADER_ACTION_REQUIRED=0

# ── VPS 资源门槛 ──────────────────────────────────────────────────────────────
MIN_ROOT_FREE_MB="${MIN_ROOT_FREE_MB:-2048}"
MIN_BOOT_FREE_MB="${MIN_BOOT_FREE_MB:-120}"
RECOMMENDED_BOOT_FREE_MB="${RECOMMENDED_BOOT_FREE_MB:-200}"
MIN_PHYSICAL_MEM_MB="${MIN_PHYSICAL_MEM_MB:-384}"
LOW_MEM_MB="${LOW_MEM_MB:-1024}"
MIN_COMBINED_MEM_SWAP_MB="${MIN_COMBINED_MEM_SWAP_MB:-1024}"
TARGET_COMBINED_MEM_SWAP_MB="${TARGET_COMBINED_MEM_SWAP_MB:-1536}"
MAX_TEMP_SWAP_MB="${MAX_TEMP_SWAP_MB:-2048}"

# ── 颜色定义 ──────────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
PURPLE='\033[0;35m'
NC='\033[0m'

# ── 日志函数 ──────────────────────────────────────────────────────────────────
log_info()    { echo -e "${BLUE}[INFO]${NC}    $(date '+%H:%M:%S') - $1" >&2; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $(date '+%H:%M:%S') - $1" >&2; }
log_warning() { echo -e "${YELLOW}[WARNING]${NC} $(date '+%H:%M:%S') - $1" >&2; }
log_error()   { echo -e "${RED}[ERROR]${NC}   $(date '+%H:%M:%S') - $1" >&2; }
log_debug()   {
    if [[ "${DEBUG:-0}" == "1" ]]; then
        echo -e "${PURPLE}[DEBUG]${NC}   $(date '+%H:%M:%S') - $1" >&2
    fi
}

# ── 全局变量 ──────────────────────────────────────────────────────────────────
USE_SUDO=""
MIRROR_BASE="http://deb.debian.org/debian"
MIRROR_SECURITY="http://deb.debian.org/debian-security"

# ── Ubuntu 镜像选择 ──────────────────────────────────────────────────────────
get_ubuntu_mirror_info() {
    local arch host="" path mirror_url security_url
    arch=$(uname -m)

    case "${MIRROR:-default}" in
        cn|china)
            host="mirrors.aliyun.com"
            ;;
        tuna)
            host="mirrors.tuna.tsinghua.edu.cn"
            ;;
        ustc)
            host="mirrors.ustc.edu.cn"
            ;;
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
                echo "ports.ubuntu.com|${mirror_url}|${security_url}"
                ;;
            *)
                echo "archive.ubuntu.com|${mirror_url}|${security_url}"
                ;;
        esac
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
        # 完全无交互终端（cron / systemd / 无控制终端容器），返回默认值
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
            *) echo "❌ 请输入 'YES' 确认，或 'no'/'回车' 取消" ;;
        esac
    done
}

# ── 启动模式检测 ──────────────────────────────────────────────────────────────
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

    # 某些 VPS 的虚拟块设备没有完整父子关系；仅在系统中恰好只有一块磁盘时回退。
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

# ── 配置镜像源（支持 --mirror 参数）─────────────────────────────────────────
set_mirror() {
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
        *)
            if [[ "${MIRROR:-default}" != "default" ]]; then
                log_warning "未知镜像参数 '${MIRROR}'，回退到 Debian 官方源（支持: cn|tuna|ustc）"
            else
                log_debug "使用 Debian 官方源"
            fi
            ;;
    esac
}

# ── 版本信息映射（关联数组，新增版本只需追加一条记录）─────────────────────
# 未来 Debian 15 发布时，只需添加 [15] 条目到以下三个数组中即可
declare -A DEBIAN_CODENAME=(
    [8]="jessie"    [9]="stretch"   [10]="buster"
    [11]="bullseye" [12]="bookworm" [13]="trixie"   [14]="forky"
)
declare -A DEBIAN_STATUS=(
    [8]="archived"      [9]="archived"      [10]="archived"
    [11]="oldoldstable" [12]="oldstable"    [13]="stable"       [14]="testing"
)
# 标准相邻升级路径（不含 STABLE_ONLY 门控逻辑）
declare -A DEBIAN_NEXT=(
    [8]="9"  [9]="10"  [10]="11"  [11]="12"  [12]="13"
)

# ── Ubuntu LTS 版本映射 ──────────────────────────────────────────────────────
declare -A UBUNTU_CODENAME=(
    [20.04]="focal" [22.04]="jammy" [24.04]="noble" [26.04]="resolute"
)
declare -A UBUNTU_STATUS=(
    [20.04]="oldlts" [22.04]="oldlts" [24.04]="lts" [26.04]="lts"
)
declare -A UBUNTU_NEXT=(
    [20.04]="22.04" [22.04]="24.04" [24.04]="26.04"
)

get_os_id() {
    grep "^ID=" /etc/os-release 2>/dev/null | cut -d'=' -f2 | tr -d '"'
}

get_version_info() {
    local version="$1"
    local os_id="${2:-$(get_os_id)}"
    local codename status

    if [[ "$os_id" == "ubuntu" ]]; then
        codename="${UBUNTU_CODENAME[$version]:-unknown}"
        status="${UBUNTU_STATUS[$version]:-unsupported}"
        echo "${codename}|${status}"
        return
    fi

    codename="${DEBIAN_CODENAME[$version]:-unknown}"
    status="${DEBIAN_STATUS[$version]:-unknown}"
    echo "${codename}|${status}"
}

get_next_version() {
    local version="$1"
    local os_id="${2:-$(get_os_id)}"

    if [[ "$os_id" == "ubuntu" ]]; then
        echo "${UBUNTU_NEXT[$version]:-}"
        return
    fi

    local nxt="${DEBIAN_NEXT[$version]:-}"
    # Debian 13 → 14 受 STABLE_ONLY 门控（14 为 testing）
    if [[ "$version" == "13" ]]; then
        [[ "${STABLE_ONLY:-1}" == "1" ]] && echo "" || echo "14"
        return
    fi
    echo "$nxt"
}

# ── 当前版本检测（多策略，容错）──────────────────────────────────────────────
get_current_version() {
    local version_id=""
    local os_id
    os_id=$(get_os_id)

    log_debug "开始检测系统版本..."

    # Ubuntu 版本优先保留 major.minor（如 22.04）
    if [[ "$os_id" == "ubuntu" ]]; then
        if [[ -f /etc/os-release ]]; then
            version_id=$(grep "^VERSION_ID=" /etc/os-release \
                         | cut -d'"' -f2 | tr -d '[:space:]' 2>/dev/null || true)
            log_debug "ubuntu os-release VERSION_ID: '$version_id'"
        fi

        if [[ -z "$version_id" || ! "$version_id" =~ ^[0-9]+\.[0-9]+$ ]] \
           && command -v lsb_release >/dev/null 2>&1; then
            local uv
            uv=$(lsb_release -rs 2>/dev/null | tr -d '[:space:]')
            [[ "$uv" =~ ^[0-9]+\.[0-9]+$ ]] && version_id="$uv"
            log_debug "ubuntu lsb_release: '$uv'"
        fi

        if [[ -z "$version_id" || ! "$version_id" =~ ^[0-9]+\.[0-9]+$ ]]; then
            log_error "无法确定 Ubuntu 版本，调试信息："
            log_error "  os-release          : $(grep VERSION /etc/os-release 2>/dev/null || echo '不存在')"
            log_error "  内核版本            : $(uname -r)"
            echo ""
            return 1
        fi

        log_debug "最终版本: '$version_id'"
        echo "$version_id"
        return
    fi

    # 策略1: /etc/os-release VERSION_ID
    if [[ -f /etc/os-release ]]; then
        version_id=$(grep "^VERSION_ID=" /etc/os-release \
                     | cut -d'"' -f2 | tr -d '[:space:]' 2>/dev/null || true)
        log_debug "os-release VERSION_ID: '$version_id'"
    fi

    # 策略2: /etc/debian_version 推断
    if [[ -z "$version_id" || ! "$version_id" =~ ^[0-9]+$ ]] \
       && [[ -f /etc/debian_version ]]; then
        local dv
        dv=$(cat /etc/debian_version 2>/dev/null || true)
        log_debug "debian_version: '$dv'"
        case "$dv" in
            8.*|jessie*)   version_id="8"  ;;
            9.*|stretch*)  version_id="9"  ;;
            10.*|buster*)  version_id="10" ;;
            11.*|bullseye*)version_id="11" ;;
            12.*|bookworm*)version_id="12" ;;
            13.*|trixie*)  version_id="13" ;;
            14.*|forky*)   version_id="14" ;;
        esac
    fi

    # 策略3: lsb_release
    if [[ -z "$version_id" || ! "$version_id" =~ ^[0-9]+$ ]] \
       && command -v lsb_release >/dev/null 2>&1; then
        local lv
        lv=$(lsb_release -rs 2>/dev/null | cut -d. -f1)
        [[ "$lv" =~ ^[0-9]+$ ]] && version_id="$lv"
        log_debug "lsb_release: '$lv'"
    fi

    # 策略4: apt-cache policy base-files 代号匹配
    if [[ -z "$version_id" || ! "$version_id" =~ ^[0-9]+$ ]]; then
        local ap
        ap=$(apt-cache policy base-files 2>/dev/null | head -20 || true)
        if   echo "$ap" | grep -q "bookworm"; then version_id="12"
        elif echo "$ap" | grep -q "bullseye"; then version_id="11"
        elif echo "$ap" | grep -q "buster";   then version_id="10"
        elif echo "$ap" | grep -q "stretch";  then version_id="9"
        elif echo "$ap" | grep -q "jessie";   then version_id="8"
        elif echo "$ap" | grep -q "trixie";   then version_id="13"
        elif echo "$ap" | grep -q "forky";    then version_id="14"
        fi
        log_debug "apt-cache policy: '$version_id'"
    fi

    if [[ -z "$version_id" || ! "$version_id" =~ ^[0-9]+$ ]]; then
        log_error "无法确定 Debian 版本，调试信息："
        log_error "  /etc/debian_version : $(cat /etc/debian_version 2>/dev/null || echo '不存在')"
        log_error "  os-release          : $(grep VERSION /etc/os-release 2>/dev/null || echo '不存在')"
        log_error "  内核版本            : $(uname -r)"
        echo ""
        return 1
    fi

    log_debug "最终版本: '$version_id'"
    echo "$version_id"
}

# ── 网络配置备份 ──────────────────────────────────────────────────────────────
save_network_config() {
    local backup_dir
    backup_dir="/root/distrolift_backup_${RUN_ID}"
    log_debug "备份网络配置到 $backup_dir"
    $USE_SUDO mkdir -p "$backup_dir/network"
    $USE_SUDO cp -a /etc/network/interfaces* "$backup_dir/network/" 2>/dev/null || true
    $USE_SUDO cp -a /etc/systemd/network/    "$backup_dir/network/" 2>/dev/null || true
    ip addr show  2>/dev/null | $USE_SUDO tee "$backup_dir/network/ip_addr_before.txt" >/dev/null || true
    ip route show 2>/dev/null | $USE_SUDO tee "$backup_dir/network/ip_route_before.txt" >/dev/null || true
    ip -o link show | awk -F': ' '{print $2}' | grep -v lo \
        | $USE_SUDO tee "$backup_dir/network/interface_names.txt" >/dev/null || true
    echo "$backup_dir"
}

# ── 网络配置修复 ──────────────────────────────────────────────────────────────
fix_network_config() {
    local backup_dir="$1"
    log_debug "核对网络接口（不会自动改名或重启网络服务）..."
    [[ -f "$backup_dir/network/interface_names.txt" ]] || return 0

    local old_if
    while read -r old_if; do
        [[ -z "$old_if" ]] && continue
        ip link show "$old_if" >/dev/null 2>&1 \
            || log_warning "升级前的网络接口 $old_if 当前不存在，请在控制台核对网络配置"
    done < "$backup_dir/network/interface_names.txt"
}

# ── 获取旧内核列表（保留当前运行、最新安装内核及所有内核元包）────────────────
# 输出空格分隔的旧内核包名，无旧内核时输出空字符串
get_old_kernels() {
    local cur_k latest_k pkg ver
    cur_k=$(uname -r)
    latest_k=$(find /boot -maxdepth 1 -type f -name 'vmlinuz-*' -printf '%T@ %f\n' 2>/dev/null \
        | sort -nr | awk 'NR==1{sub(/^vmlinuz-/,"",$2); print $2}')

    local result=""
    while read -r pkg; do
        # 仅匹配带版本号的具体内核镜像包，避免误删 Debian/Ubuntu 内核元包
        # （如 linux-image-amd64、linux-image-cloud-amd64、linux-image-generic 等）
        [[ "$pkg" =~ ^linux-image-(unsigned-)?[0-9] ]] || continue
        ver="${pkg#linux-image-unsigned-}"
        ver="${ver#linux-image-}"
        ver="${ver%%:*}"
        if [[ "$ver" != "$cur_k" && "$ver" != "$latest_k" ]]; then
            result="$result $pkg"
        fi
    done < <(dpkg -l 'linux-image-*' 2>/dev/null | awk '/^ii/{print $2}')

    # 去除前导空格
    echo "${result# }"
}

# ── VPS 资源门槛与低内存辅助 ─────────────────────────────────────────────────
get_mem_total_mb() {
    free -m 2>/dev/null | awk 'NR==2{print int($2)}' || echo 0
}

get_swap_total_mb() {
    free -m 2>/dev/null | awk 'NR==3{print int($2)}' || echo 0
}

get_available_mb() {
    local mount_point="$1"
    df -Pm "$mount_point" 2>/dev/null | awk 'NR==2{print int($4)}' || echo 0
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

    if (( mem_total < MIN_PHYSICAL_MEM_MB )); then
        log_error "物理内存仅 ${mem_total}MB，低于 ${MIN_PHYSICAL_MEM_MB}MB 门槛"
        log_error "此类小内存 / NAT VPS 不建议强行做发行版升级，请先扩容或迁移"
        return 1
    fi

    if (( root_avail < MIN_ROOT_FREE_MB )); then
        log_error "根分区可用空间仅 ${root_avail}MB，低于 ${MIN_ROOT_FREE_MB}MB 门槛"
        log_error "请先扩容磁盘或清理空间后再升级"
        return 1
    fi

    if has_separate_boot_mount; then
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

    needed=$(calculate_temp_swap_mb)
    if (( needed > 0 )); then
        if (( combined < MIN_COMBINED_MEM_SWAP_MB )); then
            log_warning "内存 + Swap 仅 ${combined}MB，升级时将尝试创建 ${needed}MB 临时 Swap"
        else
            log_warning "检测到低内存 VPS，升级时将尝试创建 ${needed}MB 临时 Swap 提升成功率"
        fi

        if (( root_avail < MIN_ROOT_FREE_MB + needed )); then
            log_error "创建临时 Swap 后根分区剩余空间不足，当前可用 ${root_avail}MB，需要至少 $((MIN_ROOT_FREE_MB + needed))MB"
            log_error "请先扩容或释放空间；不建议在此配置上强行升级"
            return 1
        fi
    fi
}

prepare_temporary_swap() {
    local needed mem_total swap_total combined root_avail
    needed=$(calculate_temp_swap_mb)
    (( needed <= 0 )) && return 0

    mem_total=$(get_mem_total_mb)
    swap_total=$(get_swap_total_mb)
    combined=$((mem_total + swap_total))
    root_avail=$(get_available_mb /)
    if (( root_avail < MIN_ROOT_FREE_MB + needed )); then
        log_error "根分区空间不足，无法安全创建 ${needed}MB 临时 Swap"
        return 1
    fi

    TEMP_SWAP_FILE="${TEMP_SWAP_FILE:-/var/tmp/distrolift-${RUN_ID}.swap}"
    log_info "创建 ${needed}MB 临时 Swap: $TEMP_SWAP_FILE"
    $USE_SUDO rm -f "$TEMP_SWAP_FILE" 2>/dev/null || true
    if command -v fallocate >/dev/null 2>&1; then
        if ! $USE_SUDO fallocate -l "${needed}M" "$TEMP_SWAP_FILE" 2>/dev/null \
          && ! $USE_SUDO dd if=/dev/zero of="$TEMP_SWAP_FILE" bs=1M count="$needed" >/dev/null 2>&1; then
            log_error "无法创建临时 Swap 文件: $TEMP_SWAP_FILE"
            return 1
        fi
    else
        if ! $USE_SUDO dd if=/dev/zero of="$TEMP_SWAP_FILE" bs=1M count="$needed" >/dev/null 2>&1; then
            log_error "无法创建临时 Swap 文件: $TEMP_SWAP_FILE"
            return 1
        fi
    fi

    if ! $USE_SUDO chmod 600 "$TEMP_SWAP_FILE" \
      || ! $USE_SUDO mkswap "$TEMP_SWAP_FILE" >/dev/null 2>&1 \
      || ! $USE_SUDO swapon "$TEMP_SWAP_FILE" >/dev/null 2>&1; then
        $USE_SUDO swapoff "$TEMP_SWAP_FILE" >/dev/null 2>&1 || true
        $USE_SUDO rm -f "$TEMP_SWAP_FILE" 2>/dev/null || true
        if (( combined < MIN_COMBINED_MEM_SWAP_MB )); then
            log_error "临时 Swap 创建失败，当前内存 + Swap 仅 ${combined}MB，已停止升级"
            return 1
        fi
        log_warning "临时 Swap 创建失败，但当前内存 + Swap 为 ${combined}MB，继续保守升级"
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
    fi
}

# ── 清理无效 / 过期 APT 源（升级前必须执行）──────────────────────────────────
# 解决问题：旧版本 backports、第三方源在升级后代号不匹配，导致 apt update 报 404
clean_apt_sources() {
    local target_codename="$1"
    log_info "备份并暂时禁用附加 APT 源（目标代号: $target_codename）..."

    if [[ -d /etc/apt/sources.list.d ]]; then
        local bak_dir
        bak_dir="/etc/apt/sources.list.d.bak_${RUN_ID}"
        $USE_SUDO cp -a /etc/apt/sources.list.d "$bak_dir"
        log_info "已备份 sources.list.d/ 到 $bak_dir"

        while read -r src_file; do
            [[ -z "$src_file" ]] && continue
            log_warning "暂时禁用附加源: $src_file"
            $USE_SUDO mv "$src_file" "${src_file}.disabled-by-distrolift"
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

    log_success "附加 APT 源已备份并禁用；升级后请逐项检查再恢复"
}

# ── 系统环境检查 ──────────────────────────────────────────────────────────────
check_system() {
    log_info "检查系统环境..."

    local os_id
    os_id=$(grep "^ID=" /etc/os-release 2>/dev/null | cut -d'=' -f2 | tr -d '"')
    if [[ "$os_id" != "debian" && "$os_id" != "ubuntu" ]]; then
        log_error "此脚本仅适用于 Debian / Ubuntu 系统"
        exit 1
    fi

    # 磁盘空间 (根分区 >= 2GB，使用 POSIX df 避免长 LVM 设备名折行)
    local avail_mb
    avail_mb=$(get_available_mb /)
    if (( avail_mb > 0 && avail_mb < MIN_ROOT_FREE_MB )); then
        log_warning "根分区可用空间不足 ${MIN_ROOT_FREE_MB}MB（当前 ${avail_mb}MB），升级可能失败"
    fi

    # /boot 分区空间
    if has_separate_boot_mount; then
        local boot_mb
        boot_mb=$(get_available_mb /boot)
        if (( boot_mb > 0 && boot_mb < RECOMMENDED_BOOT_FREE_MB )); then
            log_warning "/boot 可用空间不足 ${RECOMMENDED_BOOT_FREE_MB}MB（当前 ${boot_mb}MB），请在升级前人工核对并清理旧内核"
        fi
    fi

    # 内存检查
    local avail_mem
    avail_mem=$(get_mem_total_mb)
    if (( avail_mem > 0 && avail_mem < MIN_PHYSICAL_MEM_MB )); then
        log_warning "物理内存低于 ${MIN_PHYSICAL_MEM_MB}MB，后续资源门槛检查可能停止升级"
    elif (( avail_mem > 0 && avail_mem < LOW_MEM_MB )); then
        log_warning "检测到低内存 VPS，升级前会评估并按需创建临时 Swap"
    fi

    # 网络连通性（仅警告，不阻断）
    # ICMP 在某些 VPS 环境被阻断（特别是国内），优先用 HTTP 检测
    local check_host check_url
    check_host="deb.debian.org"
    check_url="${MIRROR_BASE}"
    if [[ "$os_id" == "ubuntu" ]]; then
        local ubuntu_mirror_info
        ubuntu_mirror_info=$(get_ubuntu_mirror_info)
        check_host="${ubuntu_mirror_info%%|*}"
        check_url="${ubuntu_mirror_info#*|}"
        check_url="${check_url%%|*}"
    fi

    local net_ok=0
    if ping -c 1 -W 5 "$check_host" >/dev/null 2>&1; then
        net_ok=1
    elif command -v wget >/dev/null 2>&1 && wget -q --timeout=10 --spider "${check_url}" 2>/dev/null; then
        net_ok=1
    elif command -v curl >/dev/null 2>&1 && curl -s --connect-timeout 10 --head "${check_url}" >/dev/null 2>&1; then
        net_ok=1
    fi
    (( net_ok )) || log_warning "无法连接 ${check_host}（ICMP + HTTP 均失败），请确认网络或使用 --mirror 选项"

    if is_container; then
        log_info "检测到容器环境（OpenVZ / LXC / Docker），跳过 /boot 和 GRUB 相关检查"
    fi
    log_debug "启动模式: $(detect_boot_mode) | 引导磁盘: $(detect_boot_disk || echo '未检测到')"
    log_success "系统环境检查完成"
}

# ── 权限检测 ──────────────────────────────────────────────────────────────────
check_root() {
    if [[ $EUID -eq 0 ]]; then
        USE_SUDO=""
    else
        sudo -n true 2>/dev/null || sudo -v
        USE_SUDO="sudo"
    fi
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
    # mkinitramfs 内部 mktemp 依赖 /var/tmp，部分云镜像未预置该目录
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

diagnose_upgrade_failure() {
    local log_file="$1"
    [[ -f "$log_file" ]] || return 0
    KEEP_RUN_DIR=1

    if grep -q 'grub-pc.*post-installation script\|grub-install failure for\|correct your GRUB install devices\|GRUB install devices before proceeding' "$log_file"; then
        log_error "失败来自 grub-pc 配置：grub-install 写引导盘失败，不是网络或 APT 问题"
        log_error "软件包已基本升级到位，但 dpkg 事务中断，grub-pc 处于未配置状态"
        log_error "排查真实报错: sudo grub-install --target=i386-pc --recheck /dev/<引导盘>"
        log_error "修复: 确认引导盘可写后运行 sudo dpkg --configure -a，再运行 $0 --fix-grub"
    elif grep -q 'hooks/fsck failed\|mkinitramfs_.*\/var\/adm\/' "$log_file"; then
        log_error "失败来自 initramfs fsck hook，不是网络或 APT 下载速度问题"
        log_error "若日志含 /var/adm/<UUID>，优先检查 /etc/ld.so.preload 和异常动态库注入"
        log_error "诊断命令: cat /etc/ld.so.preload; env --unset=LD_PRELOAD ldd /sbin/fsck"
    elif grep -q 'No space left on device' "$log_file"; then
        log_error "磁盘空间不足，请检查: df -h / /boot /var"
    elif grep -q 'Temporary failure resolving\|Could not resolve\|Connection timed out' "$log_file"; then
        log_error "检测到 DNS 或网络连接问题，请检查网络或使用 --mirror"
    elif grep -q 'dpkg was interrupted' "$log_file"; then
        log_error "dpkg 状态中断，请在确认系统安全后运行: dpkg --configure -a"
    fi

    log_error "完整日志保留于: $log_file"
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
    elif grep -qi '/boot/grub.*No such\|/boot.*not a directory\|cannot open .*grub.cfg' "$log_file"; then
        log_error "原因: /boot 或 /boot/grub 结构缺失，或 /boot 未挂载"
        log_error "处理: 确认 /boot 已挂载且可写后重试"
    fi
}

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

run_apt_noninteractive() {
    if [[ -n "$USE_SUDO" ]]; then
        $USE_SUDO env DEBIAN_FRONTEND=noninteractive apt-get "$@"
    else
        DEBIAN_FRONTEND=noninteractive apt-get "$@"
    fi
}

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

apt_update_with_recovery() {
    local keyring_pkg="$1"
    mkdir -p "$RUN_DIR"

    if $USE_SUDO apt-get -o Acquire::Languages=none update 2>&1 | tee "$APT_UPDATE_LOG"; then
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
        find /etc/apt/sources.list.d/ -maxdepth 1 -type f \
            \( -name "*.list" -o -name "*.sources" \) 2>/dev/null \
            | while read -r f; do
                log_warning "  禁用: $f"
                $USE_SUDO mv "$f" "${f}.disabled-by-distrolift" 2>/dev/null || true
            done
    fi

    $USE_SUDO apt-get -o Acquire::Languages=none update || {
        log_error "软件包列表更新失败，请检查网络、DNS 或镜像源配置"
        return 1
    }
}

# ── 升级前准备 ────────────────────────────────────────────────────────────────
pre_upgrade_preparation() {
    local target_codename="$1"
    local os_id="${2:-debian}"
    local keyring_pkg="debian-archive-keyring"
    [[ "$os_id" == "ubuntu" ]] && keyring_pkg="ubuntu-keyring"
    # 日志目录必须先于第一次 tee 创建：initramfs 预检被跳过时没有其他函数会创建它，
    # tee 写日志失败会被 pipefail 误判为 dpkg 修复失败。
    mkdir -p "$RUN_DIR"
    log_info "执行升级前准备工作..."

    stop_apt_units
    wait_for_apt_locks
    check_upgrade_capacity
    prepare_temporary_swap
    check_runtime_injection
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

    # 关键步骤：先在当前源上刷新归档密钥环，降低切换源后的 NO_PUBKEY 风险。
    log_info "更新归档密钥环: $keyring_pkg"
    $USE_SUDO apt-get update 2>/dev/null || log_warning "当前源更新失败，跳过密钥环更新"
    run_apt_noninteractive install -y --reinstall "$keyring_pkg" 2>/dev/null || true

    # 清理旧/无效 sources，避免 404
    clean_apt_sources "$target_codename"

    # GRUB 处理：常规升级流程内不写引导扇区。
    # grub-pc 的 postinst 在 grub-pc/install_devices 非空时会执行 grub-install，
    # 且 DEBIAN_FRONTEND=noninteractive 下 grub-install 失败会直接 exit 1，
    # 中断整个 dist-upgrade 事务，让系统停在"升级到一半"的状态。
    # 这里显式将 grub-pc 预设为"跳过安装、仅重建配置"，引导器写入交给升级后的
    # verify_boot_loader 受控步骤或显式 --fix-grub。
    BOOT_MODE=""
    BOOT_DISK=""
    if is_container; then
        log_info "检测到容器环境，跳过 GRUB 磁盘检测和预设"
    else
        BOOT_MODE=$(detect_boot_mode)
        BOOT_DISK=$(detect_boot_disk)
        log_info "启动模式: $BOOT_MODE | 引导磁盘: ${BOOT_DISK:-未检测到}"

        if [[ -z "$BOOT_DISK" ]]; then
            log_warning "未自动检测到唯一引导磁盘，升级后需显式运行 --fix-grub 修复引导"
            if [[ "${REQUIRE_CONFIRM:-0}" == "1" && "${FORCE:-0}" != "1" ]]; then
                safe_read "是否继续升级？[y/N]: " "" char
                [[ ! $REPLY =~ ^[Yy]$ ]] && { log_info "已取消"; exit 1; }
            else
                log_warning "稳定版自动化模式将继续升级；请确保已准备控制台救援路径"
            fi
        fi

        # 仅 BIOS + 已安装 grub-pc 时需要中和其 postinst 内的 grub-install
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

# ── 升级后引导器校验与受控写入 ───────────────────────────────────────────────
# 常规升级流程内 grub-pc 已被预设为跳过 grub-install（避免中断事务），
# 这里在升级完成后，仅针对"唯一明确的 BIOS 引导磁盘"做一次受控、可追溯的
# grub-install。任何不确定或失败都不阻断脚本，只置位 BOOTLOADER_ACTION_REQUIRED，
# 告警并要求显式运行 --fix-grub，同时阻止自动/快速重启。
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
        log_warning "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_warning "⚠️  未能确定唯一引导磁盘，磁盘上的 GRUB 尚未更新"
        log_warning "⚠️  重启前必须显式运行: $0 --fix-grub"
        log_warning "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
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
        log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_error "⚠️  grub-install 写入 $boot_disk 失败"
        log_error "⚠️  系统包已升级完成，但磁盘引导器仍是旧版本，重启前必须修复"
        log_error "grub-install 输出:"
        sed 's/^/    /' "$grub_log" >&2
        diagnose_grub_install_failure "$grub_log" "$boot_disk"
        log_error "修复: $0 --fix-grub"
        log_error "完整日志: $grub_log"
        log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    fi
}

# ── 升级后修复 ────────────────────────────────────────────────────────────────
post_upgrade_fixes() {
    local backup_dir="$1"
    log_info "执行升级后修复..."

    fix_network_config "$backup_dir"

    # APT 的内核触发器通常已经生成 initramfs；仅在最新内核缺失时补建。
    local latest_kernel=""
    latest_kernel=$(find /boot -maxdepth 1 -type f -name 'vmlinuz-*' -printf '%T@ %f\n' 2>/dev/null \
        | sort -nr | awk 'NR==1{sub(/^vmlinuz-/,"",$2); print $2}')
    if [[ -n "$latest_kernel" ]]; then
        if [[ -s "/boot/initrd.img-$latest_kernel" ]]; then
            log_info "最新内核 initramfs 已存在，跳过重复重建: $latest_kernel"
        else
            log_warning "最新内核缺少 initramfs，开始补建: $latest_kernel"
            if ! $USE_SUDO update-initramfs -c -k "$latest_kernel" 2>&1 \
                | tee "$INITRAMFS_POST_LOG"; then
                diagnose_upgrade_failure "$INITRAMFS_POST_LOG"
                return 1
            fi
        fi
    fi

    # 容器环境无需 GRUB 操作
    if is_container; then
        log_info "容器环境，跳过 GRUB 配置刷新"
    else
        if command -v update-grub >/dev/null 2>&1; then
            log_info "刷新 GRUB 配置"
            $USE_SUDO update-grub || log_warning "GRUB 配置刷新失败，可稍后显式运行 --fix-grub"
        fi
        # 升级期间已阻止 grub-pc 写引导扇区，这里做一次受控写入
        verify_boot_loader
    fi

    # 保留自动安装的包，避免在刚完成升级时误删仍需人工核对的依赖。
    log_info "跳过自动 autoremove；确认服务正常后可手动执行 apt-get autoremove --purge"
    $USE_SUDO apt-get autoclean 2>/dev/null || true

    sync
    log_success "升级后修复完成"
}

# ── 安全重启 ──────────────────────────────────────────────────────────────────
safe_reboot() {
    echo
    echo "╔════════════════════════════════════════╗"
    echo "║           ⚠️  即将重启系统              ║"
    echo "╚════════════════════════════════════════╝"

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

    echo
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  💡 如重启后系统无法启动，救援模式执行:"
    echo "     grub-install /dev/sdX && update-grub"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    for i in 5 4 3 2 1; do echo -n "$i... "; sleep 1; done; echo

    if command -v systemctl >/dev/null 2>&1; then
        $USE_SUDO systemctl reboot
    else
        $USE_SUDO reboot
    fi
}

show_project_intro_banner() {
    local mode="$1"
    local plan="$2"

    [[ "$INTRO_BANNER_SHOWN" == "1" ]] && return 0

    cat >&2 << EOF

╔════════════════════════════════════════════════════════════════════╗
║                    ${PROJECT_NAME}                    ║
║              ${PROJECT_SUBTITLE}              ║
╠════════════════════════════════════════════════════════════════════╣
║ 脚本信息:
║   • 版本: v${SCRIPT_VERSION} (${SCRIPT_DATE})
║   • 项目: https://github.com/everett7623/DistroLift
║   • 支持: Debian 11/12/13，Ubuntu LTS 20.04/22.04/24.04/26.04
║   • 目标: 自动、稳妥、逐级完成主流 VPS 系统升级
║
║ 当前模式: ${mode}
║ 执行计划: ${plan}
║
║ 用途:
║   • 自动执行相邻发行版升级，不跨代跳级
║   • 升级前备份并禁用第三方 APT 源 / backports
║   • 等待 APT 锁，预检 dpkg、initramfs、异常动态库注入
║   • 低内存 VPS 自动评估资源，合理时创建临时 Swap
║   • 升级失败保留日志，不反复重试同一故障
║   • 升级事务内不写 MBR；完成后仅对唯一 BIOS 盘做受控 GRUB 写入
║
║ 项目推广:
║   • 如果脚本帮你省时间，欢迎在 GitHub 点 Star
║   • 建议保存 README 地址，升级失败时按日志和文档排查
║
║ 你必须先确认:
║   1. 已创建整机快照或云盘快照
║   2. 已单独备份数据库、网站文件、密钥和业务配置
║   3. 已准备 VNC / 串口 / 云厂商控制台，SSH 中断也能救援
║   4. 已确认第三方软件支持目标系统版本
║   5. 接受升级期间服务中断、网络失联、无法启动等风险
║
║ 确认后策略:
║   • 稳定版相邻升级尽量自动完成，后续减少交互
║   • 如只想先检查，可退出后运行: sudo bash distro_upgrade.sh --preflight
╚════════════════════════════════════════════════════════════════════╝

EOF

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
        log_warning "强制模式已跳过启动风险确认；请确认快照、备份和控制台访问已准备好"
        STARTUP_RISK_CONFIRMED=1
        return 0
    fi

    if ! has_controlling_tty && [[ ! -t 0 ]]; then
        log_error "无交互终端，无法完成启动风险确认"
        log_error "如已确认快照、业务备份和控制台可用，可在自动化任务中显式使用 --force"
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
    local plan="自动检测当前 Debian / Ubuntu 版本，并执行相邻稳定版升级"
    if [[ "${STABLE_ONLY:-1}" == "0" ]]; then
        plan="自动检测当前 Debian / Ubuntu 版本；Debian 允许 testing 路径"
    fi

    confirm_startup_risk "启动确认" "$plan"
}

# ── 帮助信息 ──────────────────────────────────────────────────────────────────
show_help() {
    cat << EOF
╔══════════════════════════════════════════════════════════════════╗
║       ${PROJECT_NAME} v${SCRIPT_VERSION} (${SCRIPT_DATE})       ║
║           ${PROJECT_SUBTITLE}           ║
╚══════════════════════════════════════════════════════════════════╝

📖 用法: $0 [选项]

🔧 选项:
  -h, --help            显示此帮助
  -v, --version         显示当前系统版本（Debian/Ubuntu）
  -c, --check           检查是否有可用升级
  --preflight           执行升级前深度检查，不切换软件源
  -d, --debug           启用调试模式
  --fix-only            仅修复系统，不升级
  --fix-grub            专门修复 GRUB 引导
  --cleanup             清理升级后的系统垃圾（旧内核、废弃包、残留配置）
  --self-update         从 GitHub 下载最新版本替换当前脚本
  --force               跳过强制确认提示
  --require-confirm     稳定版升级也要求人工确认
  --auto-reboot         升级成功后自动重启（需提前确认控制台可用）
  --stable-only         仅升级到稳定版（Debian 默认，跳过 testing）
  --allow-testing       允许升级到 Debian 14 Forky（testing，仅 Debian）
  --mirror <cn|tuna|ustc>  使用国内镜像源

✨ 功能特性:
  ✅ 自动检测并逐级升级 Debian 11 → 12 → 13
  ✅ 支持 Ubuntu LTS 相邻升级：20.04 → 22.04 → 24.04 → 26.04
  ✅ 稳定版相邻升级默认自动继续，testing 仍需显式确认
  ✅ 低内存 VPS 自动评估资源并按需创建临时 Swap
  ✅ 升级前备份并禁用 backports / 第三方源
  ✅ 兼容 UEFI / BIOS，支持 NVMe、virtio、xen 磁盘
  ✅ 备份并核对网络接口，不自动改名或重启网络
  ✅ 升级前检查 /boot 与根分区空间，升级后支持 --cleanup 清理旧内核
  ✅ 升级事务内不写引导扇区，完成后对唯一 BIOS 盘受控写入 GRUB
  ✅ 国内镜像源一键切换

🔄 升级路径:
  Debian 11 (Bullseye) → 12 (Bookworm) → 13 (Trixie) [当前稳定版]
                         → 14 (Forky)    [testing，需 --allow-testing]
  Ubuntu 20.04 (Focal) → 22.04 (Jammy) → 24.04 (Noble) → 26.04 (Resolute)
  Debian 8-10 的历史脚本仅供迁移研究，不属于当前生产支持范围

💻 示例:
  $0                           # 自动升级到下一稳定版
  $0 --check                   # 检查升级状态
  $0 --preflight               # 检查 initramfs、动态库和 dpkg 状态
  $0 --mirror cn               # 使用阿里云源升级（推荐国内）
  $0 --stable-only             # 仅升级到稳定版（默认行为）
  $0 --require-confirm         # 稳定版也要求人工确认
  $0 --auto-reboot             # 升级成功后自动重启
  $0 --allow-testing           # 升级到 Debian 14 Forky（testing）
  $0 --allow-testing --force   # 强制升级到 Forky，跳过确认
  $0 --fix-grub                # 修复引导问题
  $0 --cleanup                 # 清理升级后残留（旧内核、废弃包）
  $0 --self-update             # 自动更新到脚本最新版本
  $0 --debug                   # 调试模式

⚠️  注意:
  • VPS 用户请确保有 VNC / 串口 / 控制台访问权限
  • 升级前请创建系统快照或数据备份
  • 极低内存或磁盘不足的 NAT VPS 会在切换软件源前停止
  • Debian 13 (Trixie) 为当前推荐稳定版，支持至 2030 年
  • Debian 14 (Forky) 处于 testing，不建议生产环境使用
  • Ubuntu 仅支持 LTS 相邻升级，不执行跨代跳级
EOF
}

# ── 检查升级状态 ──────────────────────────────────────────────────────────────
check_upgrade() {
    local os_id
    os_id=$(get_os_id)
    if [[ "$os_id" == "ubuntu" ]]; then
        check_upgrade_ubuntu
        return
    fi

    local cur nxt cur_info nxt_info cur_name cur_stat nxt_name nxt_stat
    cur=$(get_current_version) || true
    if [[ -z "$cur" ]]; then
        log_error "无法确定 Debian 版本，请检查 /etc/os-release 与 /etc/debian_version"
        return 1
    fi
    cur_info=$(get_version_info "$cur")
    cur_name=$(echo "$cur_info" | cut -d'|' -f1)
    cur_stat=$(echo "$cur_info" | cut -d'|' -f2)
    nxt=$(get_next_version "$cur")

    echo "═══════════════════════════════════════════"
    echo "  🔍 Debian 升级状态检查"
    echo "═══════════════════════════════════════════"
    echo "  当前版本: Debian $cur ($cur_name) [$cur_stat]"

    if [[ -z "$nxt" ]]; then
        if (( cur < 11 )); then
            echo "  状    态: 已归档，不属于统一主脚本的自动升级范围"
            echo "  提    示: 请阅读 scripts/README.md 和 Debian 官方 Release Notes"
        elif [[ "$cur_stat" == "testing" ]]; then
            echo "  状    态: 🧪 当前为测试版本，暂无后续可升级版本"
        else
            echo "  状    态: ✅ 已是最新稳定版本"
            echo "  提    示: 可用 --allow-testing 升级到 Debian 14 (forky) [testing]"
        fi
    else
        nxt_info=$(get_version_info "$nxt")
        nxt_name=$(echo "$nxt_info" | cut -d'|' -f1)
        nxt_stat=$(echo "$nxt_info" | cut -d'|' -f2)
        echo "  可升级到: Debian $nxt ($nxt_name) [$nxt_stat]"
        [[ "$nxt_stat" =~ testing|unstable ]] \
            && echo "  ⚠️  非稳定版本，生产环境请使用 --stable-only"
    fi

    echo "───────────────────────────────────────────"
    echo "  启动模式: $(detect_boot_mode)"
    local _boot_disk
    _boot_disk=$(detect_boot_disk)
    echo "  引导磁盘: ${_boot_disk:-未检测到}"
    echo "  根分区:   $(df -Ph / | awk 'NR==2{printf "已用 %s，可用 %s", $3, $4}')"

    if has_separate_boot_mount; then
        echo "  /boot:    $(df -Ph /boot | awk 'NR==2{printf "已用 %s，可用 %s", $3, $4}')"
    fi

    echo "  内存:     $(free -h | awk 'NR==2{printf "已用 %s / 总计 %s", $3, $2}')"

    if ping -c 1 -W 5 deb.debian.org >/dev/null 2>&1; then
        echo "  网络:     ✅ 可连接 deb.debian.org"
    elif { command -v wget >/dev/null 2>&1 && wget -q --timeout=10 --spider "${MIRROR_BASE}" 2>/dev/null; } \
      || { command -v curl >/dev/null 2>&1 && curl -s --connect-timeout 10 --head "${MIRROR_BASE}" >/dev/null 2>&1; }; then
        echo "  网络:     ⚡ ICMP 不可达但 HTTP 可达（可能被阻断 ICMP）"
    else
        echo "  网络:     ⚠️  无法连接 deb.debian.org（ICMP + HTTP 均失败）"
    fi

    local load_avg
    load_avg=$(uptime | awk -F'load average:' '{print $2}' | awk '{print $1}' | tr -d ',')
    echo "  系统负载: $load_avg"

    local broken
    broken=$(dpkg --get-selections 2>/dev/null | grep -c "deinstall" || true)
    [[ "$broken" =~ ^[0-9]+$ ]] || broken=0
    (( broken > 0 )) \
        && echo "  软件包:   ⚠️  发现 $broken 个问题包" \
        || echo "  软件包:   ✅ 正常"

    echo "═══════════════════════════════════════════"

    # 升级建议
    echo "📝 升级建议:"
    if [[ -n "$nxt" ]]; then
        local adv_info adv_stat adv_name
        adv_info=$(get_version_info "$nxt")
        adv_name=$(echo "$adv_info" | cut -d'|' -f1)
        adv_stat=$(echo "$adv_info" | cut -d'|' -f2)
        if [[ "$adv_stat" == "stable" ]]; then
            echo "  ✅ 推荐升级到 Debian $nxt ($adv_name) - 当前稳定版"
            echo "  🔍 升级前建议先深度预检: $0 --preflight"
            echo "  🚀 执行升级:             $0"
        elif [[ "$adv_stat" == "oldstable" || "$adv_stat" == "oldoldstable" ]]; then
            echo "  ✅ 可升级到 Debian $nxt ($adv_name) - 旧稳定版（$adv_stat）"
            echo "  💡 建议升级完成后继续运行脚本再升一级到当前稳定版"
            echo "  🚀 执行升级: $0"
        elif [[ "$adv_stat" =~ testing ]]; then
            echo "  ⚠️  可升级到 Debian $nxt ($adv_name) - 测试版 (testing)"
            echo "  🧪 测试环境升级: $0 --allow-testing"
            echo "  🛡️  保持稳定版本: $0 --stable-only  (推荐)"
        else
            echo "  ❌ 不建议升级到 Debian $nxt ($adv_name) - 当前状态为 $adv_stat"
        fi
    elif (( cur < 11 )); then
        echo "  📚 Debian $cur 已归档，请参考 scripts/README.md 规划分阶段迁移"
    elif [[ "$cur_stat" == "testing" ]]; then
        echo "  🧪 当前已在测试版 Debian $cur ($cur_name)，暂无后续大版本目标"
    else
        echo "  ✅ 当前为最新稳定版 (Debian $cur)"
        echo "  🧪 如需升级到 Forky: $0 --allow-testing"
        echo "  🛡️  保持稳定版推荐:   $0 --stable-only (默认)"
    fi

    echo "═══════════════════════════════════════════"
}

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

    echo "═══════════════════════════════════════════"
    echo "  🔍 Ubuntu LTS 升级状态检查"
    echo "═══════════════════════════════════════════"
    echo "  当前版本: Ubuntu $cur ($cur_name) [$cur_stat]"

    if [[ -z "$nxt" ]]; then
        if [[ "$cur_stat" == "unsupported" ]]; then
            echo "  状    态: ⚠️  当前版本不在支持列表（仅支持 LTS: 20.04, 22.04, 24.04, 26.04）"
        else
            echo "  状    态: ✅ 已是最新支持的 LTS 版本"
        fi
    else
        nxt_info=$(get_version_info "$nxt" "ubuntu")
        nxt_name=$(echo "$nxt_info" | cut -d'|' -f1)
        nxt_stat=$(echo "$nxt_info" | cut -d'|' -f2)
        echo "  可升级到: Ubuntu $nxt ($nxt_name) [$nxt_stat]"
    fi

    echo "───────────────────────────────────────────"
    echo "  启动模式: $(detect_boot_mode)"
    local _boot_disk
    _boot_disk=$(detect_boot_disk)
    echo "  引导磁盘: ${_boot_disk:-未检测到}"
    echo "  根分区:   $(df -Ph / | awk 'NR==2{printf "已用 %s，可用 %s", $3, $4}')"

    if has_separate_boot_mount; then
        echo "  /boot:    $(df -Ph /boot | awk 'NR==2{printf "已用 %s，可用 %s", $3, $4}')"
    fi

    echo "  内存:     $(free -h | awk 'NR==2{printf "已用 %s / 总计 %s", $3, $2}')"

    local ubuntu_mirror_info ubuntu_ping_host ubuntu_check_url
    ubuntu_mirror_info=$(get_ubuntu_mirror_info)
    ubuntu_ping_host="${ubuntu_mirror_info%%|*}"
    ubuntu_check_url="${ubuntu_mirror_info#*|}"
    ubuntu_check_url="${ubuntu_check_url%%|*}"

    if ping -c 1 -W 5 "$ubuntu_ping_host" >/dev/null 2>&1; then
        echo "  网络:     ✅ 可连接 ${ubuntu_ping_host}"
    elif { command -v wget >/dev/null 2>&1 && wget -q --timeout=10 --spider "$ubuntu_check_url" 2>/dev/null; } \
      || { command -v curl >/dev/null 2>&1 && curl -s --connect-timeout 10 --head "$ubuntu_check_url" >/dev/null 2>&1; }; then
        echo "  网络:     ⚡ ICMP 不可达但 HTTP 可达（可能被阻断 ICMP）"
    else
        echo "  网络:     ⚠️  无法连接 ${ubuntu_ping_host}（ICMP + HTTP 均失败）"
    fi

    local load_avg
    load_avg=$(uptime | awk -F'load average:' '{print $2}' | awk '{print $1}' | tr -d ',')
    echo "  系统负载: $load_avg"

    local broken
    broken=$(dpkg --get-selections 2>/dev/null | grep -c "deinstall" || true)
    [[ "$broken" =~ ^[0-9]+$ ]] || broken=0
    (( broken > 0 )) \
        && echo "  软件包:   ⚠️  发现 $broken 个问题包" \
        || echo "  软件包:   ✅ 正常"

    echo "═══════════════════════════════════════════"
    echo "📝 升级建议:"
    if [[ -n "$nxt" ]]; then
        echo "  ✅ 可升级到 Ubuntu $nxt ($nxt_name) [LTS]"
        echo "  🔍 升级前建议先深度预检: $0 --preflight"
        echo "  🚀 执行升级:             $0"
    elif [[ "$cur_stat" == "unsupported" ]]; then
        echo "  ⚠️  仅支持 Ubuntu LTS 相邻升级（20.04 → 22.04 → 24.04 → 26.04）"
    else
        echo "  ✅ 当前已是最新支持的 Ubuntu LTS 版本 (Ubuntu $cur)"
    fi
    echo "═══════════════════════════════════════════"
}

confirm_stable_upgrade() {
    local distro="$1"
    local current="$2"
    local target="$3"
    local target_name="$4"

    if [[ "${REQUIRE_CONFIRM:-0}" == "1" && "${FORCE:-0}" != "1" ]]; then
        safe_read "确认升级到 ${distro} ${target} (${target_name})？[y/N]: " "" char
        [[ ! $REPLY =~ ^[Yy]$ ]] && { log_info "已取消"; exit 0; }
        return
    fi

    log_info "稳定版相邻升级默认自动继续: ${distro} ${current} → ${target} (${target_name})"
    log_info "如需恢复人工确认，可使用 --require-confirm"
}

# ── 主升级流程 ────────────────────────────────────────────────────────────────
main_upgrade() {
    local cur cur_info cur_name cur_stat nxt nxt_info nxt_name nxt_stat
    cur=$(get_current_version) || true
    if [[ -z "$cur" ]]; then
        log_error "无法检测当前版本，退出"
        exit 1
    fi
    if (( cur < 11 )); then
        log_error "Debian $cur 已进入归档范围，统一主脚本不再自动升级该版本"
        log_error "请阅读 scripts/README.md 和对应 Debian Release Notes，制定分阶段迁移方案"
        exit 1
    fi

    cur_info=$(get_version_info "$cur")
    cur_name=$(echo "$cur_info" | cut -d'|' -f1)
    cur_stat=$(echo "$cur_info" | cut -d'|' -f2)
    nxt=$(get_next_version "$cur")

    log_info "════════════════════════════════════════"
    log_info "${PROJECT_NAME} v${SCRIPT_VERSION}"
    log_info "当前: Debian $cur ($cur_name) [$cur_stat]"

    if [[ -z "$nxt" ]]; then
        if [[ "$cur_stat" == "testing" ]]; then
            log_success "🎉 当前已在测试版本 Debian $cur ($cur_name)，暂无后续目标版本"
        else
            log_success "🎉 已是最新稳定版本 Debian $cur"
            log_info "提示: 可用 --allow-testing 升级到 Debian 14 (forky) [testing]"
        fi
        exit 0
    fi

    nxt_info=$(get_version_info "$nxt")
    nxt_name=$(echo "$nxt_info" | cut -d'|' -f1)
    nxt_stat=$(echo "$nxt_info" | cut -d'|' -f2)

    if [[ "$nxt_name" == "unknown" ]]; then
        log_warning "Debian $nxt 尚不支持，当前版本已是最新"
        exit 0
    fi

    log_info "目标: Debian $nxt ($nxt_name) [$nxt_stat]"
    show_startup_risk_banner "Debian" "$cur" "$nxt" "$nxt_name"

    # 稳定版相邻升级默认自动继续；非稳定版本仍需额外确认。
    if [[ "$nxt_stat" =~ testing|unstable ]]; then
        echo
        log_warning "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        log_warning "⚠️  目标为非稳定版本 ($nxt_stat)，不建议生产环境使用"
        log_warning "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        if [[ "${FORCE:-0}" != "1" ]]; then
            get_user_confirmation "输入 'YES' 确认升级到测试版，或回车取消: " \
                || { log_info "已取消"; exit 0; }
        fi
    else
        confirm_stable_upgrade "Debian" "$cur" "$nxt" "$nxt_name"
    fi

    # 备份网络配置
    local backup_dir
    backup_dir=$(save_network_config)

    # 必须在 clean_apt_sources 修改 backports 或附加源之前保存原始主源。
    backup_primary_sources_list "/etc/apt/sources.list.backup.${RUN_ID}"

    # 升级前准备（含清理无效源）
    pre_upgrade_preparation "$nxt_name" "debian"

    # ── 步骤 1：写入新 sources.list ──────────────────────────────────────────
    log_info "步骤 1/4: 更新软件源配置 → $nxt_name"

    local sec_suffix=""
    # Debian 11+ 安全源格式变为 codename-security
    (( nxt >= 11 )) && sec_suffix="-security" || sec_suffix="/updates"

    # Debian 12+ 加入 non-free-firmware
    local nff=""
    (( nxt >= 12 )) && nff=" non-free-firmware"

    $USE_SUDO tee /etc/apt/sources.list > /dev/null << EOF
# Debian $nxt ($nxt_name) - 由 $SCRIPT_NAME v$SCRIPT_VERSION 自动生成
deb ${MIRROR_BASE} ${nxt_name} main contrib non-free${nff}

deb ${MIRROR_SECURITY} ${nxt_name}${sec_suffix} main contrib non-free${nff}

deb ${MIRROR_BASE} ${nxt_name}-updates main contrib non-free${nff}
EOF

    log_success "软件源配置完成"

    # ── 步骤 2：更新包列表 ────────────────────────────────────────────────────
    log_info "步骤 2/4: 更新软件包列表"
    apt_update_with_recovery "debian-archive-keyring" || exit 1

    # ── 步骤 3：执行升级 ──────────────────────────────────────────────────────
    log_info "步骤 3/4: 执行系统升级"

    log_info "  3.1 最小升级 (upgrade)..."
    if ! run_apt_noninteractive upgrade -y \
        -o Dpkg::Options::="--force-confdef" \
        -o Dpkg::Options::="--force-confold" 2>&1 | tee "$APT_UPGRADE_LOG"; then
        log_error "最小升级失败，已停止；不会继续执行完整升级"
        diagnose_upgrade_failure "$APT_UPGRADE_LOG"
        exit 1
    fi

    log_info "  3.2 完整升级 (dist-upgrade)..."
    if ! run_apt_noninteractive dist-upgrade -y \
        -o Dpkg::Options::="--force-confdef" \
        -o Dpkg::Options::="--force-confold" 2>&1 | tee "$APT_DIST_UPGRADE_LOG"; then
        log_error "完整升级失败，已停止自动重试，避免重复执行同一故障"
        diagnose_upgrade_failure "$APT_DIST_UPGRADE_LOG"
        exit 1
    fi

    # ── 步骤 4：修复 ──────────────────────────────────────────────────────────
    log_info "步骤 4/4: 升级后修复"
    post_upgrade_fixes "$backup_dir"

    # ── 验证升级结果 ──────────────────────────────────────────────────────────
    sleep 2
    local new_ver
    new_ver=$(get_current_version) || true

    if [[ "$new_ver" == "$nxt" ]]; then
        echo
        log_success "╔════════════════════════════════════════╗"
        log_success "║  🎉 升级完成！Debian $cur → $nxt ($nxt_name)  ║"
        log_success "╚════════════════════════════════════════╝"
        echo
        log_info "📋 配置备份: $backup_dir"

        if [[ "${BOOTLOADER_ACTION_REQUIRED:-0}" == "1" ]]; then
            echo
            log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            log_error "⚠️  软件包已升级到 Debian $nxt，但磁盘引导器(GRUB)尚未确认更新"
            log_error "⚠️  重启前必须运行并确认成功: $0 --fix-grub"
            log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            exit 1
        fi

        log_info "⚠️  如重启失败，执行: $0 --fix-grub"

        # 检查是否还有后续版本
        local further
        further=$(get_next_version "$nxt")
        if [[ -n "$further" ]]; then
            local further_info
            further_info=$(get_version_info "$further")
            log_info "🚀 后续可继续升级到 Debian $further ($(echo "$further_info" | cut -d'|' -f1))"
        fi

        echo
        if [[ "${AUTO_REBOOT:-0}" == "1" ]]; then
            safe_reboot
        else
            log_info "未启用 --auto-reboot，请在维护窗口内手动重启: sudo reboot"
        fi
    else
        log_error "升级验证失败！期望: $nxt，检测到: $new_ver"
        log_error "请运行 $0 --fix-only 尝试修复"
        exit 1
    fi
}

# ── Ubuntu LTS 升级流程 ────────────────────────────────────────────────────────
ubuntu_upgrade() {
    local version_id
    version_id=$(get_current_version) || true
    if [[ -z "$version_id" ]]; then
        log_error "无法检测当前 Ubuntu 版本，退出"
        exit 1
    fi

    # 验证是否为已知的 LTS 版本
    if [[ -z "${UBUNTU_CODENAME[$version_id]:-}" ]]; then
        log_error "不支持的 Ubuntu 版本: $version_id（仅支持 LTS: 20.04, 22.04, 24.04, 26.04）"
        exit 1
    fi

    local cur_codename="${UBUNTU_CODENAME[$version_id]}"
    local nxt_version="${UBUNTU_NEXT[$version_id]:-}"

    log_info "════════════════════════════════════════"
    log_info "${PROJECT_NAME} v${SCRIPT_VERSION}"
    log_info "当前: Ubuntu $version_id ($cur_codename)"

    if [[ -z "$nxt_version" ]]; then
        log_success "🎉 已是最新支持的 LTS 版本 Ubuntu $version_id ($cur_codename)"
        exit 0
    fi

    local nxt_codename="${UBUNTU_CODENAME[$nxt_version]}"
    log_info "目标: Ubuntu $nxt_version ($nxt_codename)"
    show_startup_risk_banner "Ubuntu" "$version_id" "$nxt_version" "$nxt_codename"

    confirm_stable_upgrade "Ubuntu" "$version_id" "$nxt_version" "$nxt_codename"

    # 升级前准备：资源门槛、锁等待、预检、依赖修复、禁用附加源
    local backup_dir
    backup_dir=$(save_network_config)
    backup_primary_sources_list "/etc/apt/sources.list.backup.${RUN_ID}"
    pre_upgrade_preparation "$nxt_codename" "ubuntu"

    # 确定 Ubuntu 镜像源
    local ubuntu_mirror_info ubuntu_mirror ubuntu_security
    ubuntu_mirror_info=$(get_ubuntu_mirror_info)
    ubuntu_mirror="${ubuntu_mirror_info#*|}"
    ubuntu_mirror="${ubuntu_mirror%%|*}"
    ubuntu_security="${ubuntu_mirror_info##*|}"

    # ── 步骤 1: 备份并替换 sources.list ──────────────────────────────────────
    log_info "步骤 1/4: 更新软件源配置 → $nxt_codename"

    $USE_SUDO tee /etc/apt/sources.list > /dev/null << EOF
# Ubuntu $nxt_version ($nxt_codename) - 由 $SCRIPT_NAME v$SCRIPT_VERSION 自动生成
deb ${ubuntu_mirror} ${nxt_codename} main restricted universe multiverse
deb ${ubuntu_mirror} ${nxt_codename}-updates main restricted universe multiverse
deb ${ubuntu_security} ${nxt_codename}-security main restricted universe multiverse
EOF

    log_success "软件源配置完成"

    # ── 步骤 2: 更新包列表 ────────────────────────────────────────────────────
    log_info "步骤 2/4: 更新软件包列表"
    apt_update_with_recovery "ubuntu-keyring" || exit 1

    # ── 步骤 3: 执行升级 ──────────────────────────────────────────────────────
    log_info "步骤 3/4: 执行系统升级"

    log_info "  3.1 最小升级 (upgrade)..."
    if ! run_apt_noninteractive upgrade -y \
        -o Dpkg::Options::="--force-confdef" \
        -o Dpkg::Options::="--force-confold" 2>&1 | tee "$APT_UPGRADE_LOG"; then
        log_error "最小升级失败"
        diagnose_upgrade_failure "$APT_UPGRADE_LOG"
        exit 1
    fi

    log_info "  3.2 完整升级 (dist-upgrade)..."
    if ! run_apt_noninteractive dist-upgrade -y \
        -o Dpkg::Options::="--force-confdef" \
        -o Dpkg::Options::="--force-confold" 2>&1 | tee "$APT_DIST_UPGRADE_LOG"; then
        log_error "完整升级失败"
        diagnose_upgrade_failure "$APT_DIST_UPGRADE_LOG"
        exit 1
    fi

    # ── 步骤 4: 升级后修复与验证 ──────────────────────────────────────────────
    log_info "步骤 4/4: 升级后修复与验证"
    post_upgrade_fixes "$backup_dir"
    sleep 2
    local new_ver
    new_ver=$(get_current_version) || true

    if [[ "$new_ver" == "$nxt_version" ]]; then
        echo
        log_success "╔════════════════════════════════════════╗"
        log_success "║  🎉 升级完成！Ubuntu $version_id → $nxt_version ($nxt_codename)  ║"
        log_success "╚════════════════════════════════════════╝"
        echo
        log_info "📋 配置备份: $backup_dir"

        if [[ "${BOOTLOADER_ACTION_REQUIRED:-0}" == "1" ]]; then
            echo
            log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            log_error "⚠️  软件包已升级到 Ubuntu $nxt_version，但磁盘引导器(GRUB)尚未确认更新"
            log_error "⚠️  重启前必须运行并确认成功: $0 --fix-grub"
            log_error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            exit 1
        fi

        # 检查是否还有后续版本
        local further="${UBUNTU_NEXT[$nxt_version]:-}"
        if [[ -n "$further" ]]; then
            log_info "🚀 后续可继续升级到 Ubuntu $further (${UBUNTU_CODENAME[$further]})"
        fi

        echo
        if [[ "${AUTO_REBOOT:-0}" == "1" ]]; then
            safe_reboot
        else
            log_info "未启用 --auto-reboot，请在维护窗口内手动重启: sudo reboot"
        fi
    else
        log_error "升级验证失败！期望: $nxt_version，检测到: $new_ver"
        log_error "请检查系统状态并手动确认"
        exit 1
    fi
}

# ── 快速 GRUB 修复 ────────────────────────────────────────────────────────────
fix_grub_quick() {
    if is_container; then
        log_info "容器环境，跳过 GRUB 修复"
        return 0
    fi
    log_info "执行保守 GRUB 修复..."
    $USE_SUDO update-grub 2>/dev/null \
        || $USE_SUDO grub-mkconfig -o /boot/grub/grub.cfg 2>/dev/null || true

    if [[ ! -f /boot/grub/grub.cfg ]]; then
        log_warning "GRUB 配置不存在；请确认引导磁盘后显式运行: $0 --fix-grub"
    fi

    sync; sync
    log_success "保守 GRUB 修复完成"
}

# ── 获取 GRUB 目标架构 ────────────────────────────────────────────────────────
# 根据 uname -m 返回 GRUB 安装目标和包名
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

# ── 检测是否为容器环境（OpenVZ / LXC / Docker）────────────────────────────
is_container() {
    # systemd-detect-virt --container 是最可靠的方法
    if command -v systemd-detect-virt >/dev/null 2>&1; then
        systemd-detect-virt --container >/dev/null 2>&1 && return 0
    fi
    # 后备：检查常见容器标志
    [[ -f /.dockerenv ]] && return 0
    grep -qE 'docker|lxc|container' /proc/1/environ 2>/dev/null && return 0
    # OpenVZ/Virtuozzo: /proc/vz 或 /proc/bc 存在
    [[ -d /proc/vz || -d /proc/bc ]] && return 0
    return 1
}

# ── 获取 EFI 目录 ──────────────────────────────────────────────────────────────
get_efi_dir() {
    # 方式1: findmnt 查找 ESP 挂载点
    if command -v findmnt >/dev/null 2>&1; then
        local esp
        # 优先选择路径包含 efi/EFI 的 vfat 挂载点
        esp=$(findmnt -n -o TARGET -t vfat 2>/dev/null \
            | awk 'tolower($0) ~ /efi/ && !found {print; found=1}')
        # 回退：取第一个 vfat 挂载（兼容只有单一 ESP 的系统）
        [[ -z "$esp" ]] && esp=$(findmnt -n -o TARGET -t vfat 2>/dev/null \
            | awk 'NR==1 {print}')
        [[ -n "$esp" ]] && echo "$esp" && return
    fi
    # 方式2: 检查常见路径
    for d in /boot/efi /efi /boot/EFI; do
        [[ -d "$d" ]] && echo "$d" && return
    done
    # 方式3: /etc/fstab 查找 vfat 挂载
    awk '$3=="vfat" && /\/boot|\/efi/{print $2; exit}' /etc/fstab 2>/dev/null
}

# ── GRUB 专项修复模式 ─────────────────────────────────────────────────────────
fix_grub_mode() {
    log_info "═══════════════════════════════════════════"
    log_info "🔧 GRUB 引导修复模式"
    log_info "═══════════════════════════════════════════"

    # 容器环境跳过 GRUB 操作
    if is_container; then
        log_warning "检测到容器环境，无需 GRUB 引导修复"
        log_info "容器使用宿主内核引导，跳过所有 GRUB 步骤"
        return 0
    fi

    local boot_mode boot_disk
    boot_mode=$(detect_boot_mode)
    boot_disk=$(detect_boot_disk)

    log_info "启动模式: $boot_mode | 架构: $(uname -m) | 引导磁盘: ${boot_disk:-未检测到}"

    # 解析 GRUB 目标架构
    local grub_info efi_target bios_target efi_pkg bios_pkg
    if ! grub_info=$(get_grub_target); then
        log_error "无法为当前架构选择安全的 GRUB 目标"
        return 1
    fi
    efi_target=$(echo "$grub_info" | cut -d'|' -f1)
    bios_target=$(echo "$grub_info" | cut -d'|' -f2)
    efi_pkg=$(echo "$grub_info"    | cut -d'|' -f3)
    bios_pkg=$(echo "$grub_info"   | cut -d'|' -f4)

    if [[ -z "$boot_disk" ]]; then
        log_warning "未能自动检测引导磁盘，请手动选择："
        # 与 get_physical_disks_for_device 相同的约束：raw 输出 + 只接受绝对 /dev/ 路径，
        # 避免 lsblk 树形前缀或相对名进入 grub-install。
        local disks=()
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

    # 重装 GRUB 包
    log_info "步骤 1: 重装 GRUB 包"
    if [[ "$boot_mode" == "uefi" ]]; then
        run_apt_noninteractive install --reinstall -y \
            "$efi_pkg" "${efi_pkg}-bin" grub2-common efibootmgr 2>/dev/null || true
    else
        run_apt_noninteractive install --reinstall -y \
            "$bios_pkg" "${bios_pkg}-bin" grub2-common 2>/dev/null || true
    fi

    # 生成 GRUB 配置
    log_info "步骤 2: 生成 GRUB 配置"
    $USE_SUDO grub-mkconfig -o /boot/grub/grub.cfg 2>/dev/null \
        || $USE_SUDO update-grub 2>/dev/null || true

    # 安装 GRUB 到磁盘（检查 grub-install 真实退出码，不再用管道吞掉状态）
    local grub_install_ok=1 grub_target_desc=""
    mkdir -p "$RUN_DIR"
    local grub_log="$RUN_DIR/grub-install-fix.log"
    if [[ "$boot_mode" == "uefi" ]]; then
        local efi_dir bootloader_id="debian"
        [[ "$(get_os_id)" == "ubuntu" ]] && bootloader_id="ubuntu"
        efi_dir=$(get_efi_dir)
        [[ -z "$efi_dir" ]] && efi_dir="/boot/efi"
        grub_target_desc="ESP $efi_dir (bootloader-id: $bootloader_id)"
        log_info "步骤 3: 安装 GRUB（UEFI，EFI 目录: $efi_dir，ID: $bootloader_id）"
        $USE_SUDO grub-install --target="$efi_target" \
            --efi-directory="$efi_dir" \
            --bootloader-id="$bootloader_id" \
            --recheck --force >"$grub_log" 2>&1 || grub_install_ok=0
    elif [[ -n "$boot_disk" ]]; then
        grub_target_desc="$boot_disk"
        log_info "步骤 3: 安装 GRUB 到 $boot_disk（BIOS）"
        $USE_SUDO grub-install --target="$bios_target" \
            --recheck --force "$boot_disk" >"$grub_log" 2>&1 || grub_install_ok=0
    else
        grub_install_ok=0
        log_warning "步骤 3: 未确定引导磁盘，跳过 grub-install（仅重建配置）"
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

    # 最终更新
    log_info "步骤 4: 最终更新配置"
    $USE_SUDO update-grub >/dev/null 2>&1 || true

    # 验证
    local cfg_ok=0 n=0
    if [[ -f /boot/grub/grub.cfg ]]; then
        n=$(grep -c "menuentry " /boot/grub/grub.cfg 2>/dev/null || true)
        [[ "$n" =~ ^[0-9]+$ ]] || n=0
        log_info "GRUB 启动项: $n 个"
        (( n > 0 )) && cfg_ok=1
    else
        log_error "GRUB 配置文件仍不存在！"
    fi

    log_info "═══════════════════════════════════════════"
    if (( grub_install_ok && cfg_ok )); then
        log_success "🎉 GRUB 修复完成，建议重启验证"
        return 0
    fi
    log_error "⚠️  GRUB 修复未完全成功，重启前请人工确认引导器状态"
    log_error "   救援步骤参考 README.md → 「重启后系统无法引导」"
    return 1
}

# ── 仅修复模式 ────────────────────────────────────────────────────────────────
fix_only_mode() {
    log_info "═══════════════════════════════════════════"
    log_info "🔧 系统修复模式"
    log_info "═══════════════════════════════════════════"

    # 同 pre_upgrade_preparation：先建日志目录，避免 tee 失败被误判为修复失败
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

    log_success "系统修复完成"
    log_info "建议运行: $0 --check 查看升级状态"
}

# ── 升级后清理模式 ──────────────────────────────────────────────────────────────
cleanup_mode() {
    log_info "═══════════════════════════════════════════"
    log_info "🧹 升级后系统清理"
    log_info "═══════════════════════════════════════════"

    # 清理前磁盘用量
    local before
    before=$(df -Ph / | awk 'NR==2{printf "已用 %s / 总计 %s (%s)", $3, $2, $5}' 2>/dev/null)
    log_info "清理前根分区: $before"

    # 步骤 1: 清理废弃包和孤立依赖
    log_info "步骤 1/5: 清理废弃包和孤立依赖..."
    $USE_SUDO apt-get autoremove --purge -y 2>&1 | tail -5 || true

    # 步骤 2: 清理 rc 状态残留配置
    log_info "步骤 2/5: 清理已删除包的残留配置..."
    local rc_pkgs
    rc_pkgs=$($USE_SUDO dpkg --list 2>/dev/null | awk '/^rc/{print $2}')
    if [[ -n "$rc_pkgs" ]]; then
        log_info "发现 $(echo "$rc_pkgs" | wc -l) 个残留配置包"
        echo "$rc_pkgs" | xargs -r $USE_SUDO dpkg --purge 2>/dev/null || true
    else
        log_info "无残留配置包"
    fi

    # 步骤 3: 清理旧内核（保留当前和最新）
    log_info "步骤 3/5: 清理旧内核..."
    local old_kernels
    old_kernels=$(get_old_kernels)

    if [[ -n "$old_kernels" ]]; then
        local kernel_count
        kernel_count=$(echo "$old_kernels" | wc -w)
        log_info "移除 $kernel_count 个旧内核: $old_kernels"
        # shellcheck disable=SC2086
        $USE_SUDO apt-get remove --purge -y $old_kernels 2>/dev/null || true
    else
        log_info "无旧内核需清理"
    fi
    # 清理残留的 .old / .bak initramfs 文件
    $USE_SUDO find /boot \( -name "*.old" -o -name "*.bak" \) -delete 2>/dev/null || true

    # 步骤 4: 清理 APT 缓存
    log_info "步骤 4/5: 清理 APT 缓存..."
    $USE_SUDO apt-get autoclean 2>/dev/null || true
    $USE_SUDO apt-get clean 2>/dev/null || true

    # 步骤 5: 清理旧的 dpkg 配置文件
    log_info "步骤 5/5: 清理旧配置文件..."
    local old_configs=()
    mapfile -d '' -t old_configs < <($USE_SUDO find /etc -maxdepth 5 \
        \( -name "*.dpkg-old" -o -name "*.dpkg-dist" -o -name "*.dpkg-bak" \) \
        -type f -print0 2>/dev/null)
    local config_count="${#old_configs[@]}"
    if (( config_count > 0 )); then
        log_info "移除 $config_count 个旧配置文件:"
        local f
        for f in "${old_configs[@]}"; do
            log_debug "  移除: $f"
            $USE_SUDO rm -f -- "$f" 2>/dev/null || true
        done
    else
        log_info "无旧配置文件需清理"
    fi

    # 清理后磁盘用量
    local after
    after=$(df -Ph / | awk 'NR==2{printf "已用 %s / 总计 %s (%s)", $3, $2, $5}' 2>/dev/null)
    log_info "清理后根分区: $after"

    log_success "═══════════════════════════════════════════"
    log_success "🎉 系统清理完成"
    log_success "═══════════════════════════════════════════"
}

# ── 脚本自更新 ──────────────────────────────────────────────────────────────────
get_script_version_from_file() {
    local file="$1"
    awk -F'"' '$1 == "SCRIPT_VERSION=" {print $2; exit}' "$file" 2>/dev/null
}

self_update_mode() {
    local script_path
    script_path="$(realpath "$0")"
    if [[ ! -w "$script_path" ]]; then
        log_error "无写入权限: $script_path"
        log_error "请使用 root 或 sudo 运行: sudo $0 --self-update"
        return 1
    fi

    log_info "═══════════════════════════════════════════"
    log_info "🔄 检查并更新脚本"
    log_info "═══════════════════════════════════════════"

    mkdir -p "$RUN_DIR"
    local tmp_file="$RUN_DIR/self-update-main.sh"
    log_info "当前版本: v${SCRIPT_VERSION}"

    if ! command -v wget >/dev/null 2>&1; then
        log_error "未找到 wget，请先安装: sudo apt-get install wget"
        log_error "也可使用 curl 手动下载: curl -fL --proto '=https' --tlsv1.2 -o distro_upgrade.sh $SCRIPT_REPO"
        rm -f "$tmp_file"
        return 1
    fi

    log_info "下载最新版本..."

    # 尝试主地址（GitHub），失败则使用 CDN 回退（国内网络更稳定）
    local download_url="$SCRIPT_REPO"
    if ! wget -q --https-only --secure-protocol=TLSv1_2 --timeout=15 -O "$tmp_file" "$download_url" 2>/dev/null; then
        log_warning "主地址下载失败，尝试 CDN 回退地址..."
        download_url="$SCRIPT_REPO_CDN"
        if ! wget -q --https-only --secure-protocol=TLSv1_2 --timeout=30 -O "$tmp_file" "$download_url" 2>/dev/null; then
            log_error "所有下载地址均失败，请检查网络或手动下载"
            log_error "  主地址: $SCRIPT_REPO"
            log_error "  CDN  :  $SCRIPT_REPO_CDN"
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
    if ! wget -q --https-only --secure-protocol=TLSv1_2 --timeout=30 -O "$primary_file" "$primary_tag_url" 2>/dev/null \
      || ! wget -q --https-only --secure-protocol=TLSv1_2 --timeout=30 -O "$cdn_file" "$cdn_tag_url" 2>/dev/null; then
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

    # 预检远程脚本语法
    if ! bash -n "$tmp_file" 2>/dev/null; then
        log_error "远程脚本语法检查失败，拒绝更新"
        rm -f "$tmp_file"
        return 1
    fi

    # 备份当前脚本
    local backup
    backup="$(dirname "$script_path")/${SCRIPT_NAME}.v${SCRIPT_VERSION}.${RUN_ID}.bak"
    if ! cp -p -- "$script_path" "$backup" 2>/dev/null; then
        log_error "无法备份当前脚本，已拒绝覆盖: $backup"
        rm -f "$tmp_file"
        return 1
    fi
    log_info "已备份当前版本: $backup"

    # 在同一目录原子替换，避免写入中断留下半个脚本。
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

    log_success "═══════════════════════════════════════════"
    log_success "🎉 更新完成: v${SCRIPT_VERSION} → v${remote_version}"
    log_success "═══════════════════════════════════════════"
    log_info "重新运行以使用新版本: $0 --help"
}

preflight_mode() {
    log_info "执行升级前深度检查（不会切换软件源或升级软件包）..."
    wait_for_apt_locks
    check_upgrade_capacity
    check_runtime_injection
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

    log_success "升级前深度检查通过"
}

# ── 错误恢复 ──────────────────────────────────────────────────────────────────
error_recovery() {
    trap - ERR
    local code="$1"
    KEEP_RUN_DIR=1
    log_error "脚本异常退出（退出码: $code）"
    log_info "已停止自动恢复，避免在根因未解决时重复执行耗时的包管理操作"
    log_info "请查看上方首个错误；确认系统安全后再运行: $0 --fix-only"
}

# ── 清理退出 ──────────────────────────────────────────────────────────────────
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
}
trap cleanup EXIT

# ── 入口 ──────────────────────────────────────────────────────────────────────
main() {
    export LC_ALL=C LANG=C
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
            --preflight|--cleanup|--self-update|--fix-only|--fix-grub)
                action_modes+=("${1#--}")
                action_options+=("$1")
                shift
                ;;
            -d|--debug)   export DEBUG=1; log_debug "调试模式已启用"; shift ;;
            --force)      export FORCE=1; log_warning "强制模式：跳过强制确认"; shift ;;
            --require-confirm) export REQUIRE_CONFIRM=1; shift ;;
            --auto-reboot) export AUTO_REBOOT=1; shift ;;
            --stable-only)  export STABLE_ONLY=1; shift ;;
            --allow-testing) export STABLE_ONLY=0; shift ;;
            --mirror)
                shift
                [[ -z "${1:-}" ]] && { log_error "--mirror 需要参数 (cn|tuna|ustc)"; exit 1; }
                export MIRROR="$1"; shift
                ;;
            *) log_error "未知选项: $1"; echo "使用 '$0 --help' 查看帮助"; exit 1 ;;
        esac
    done

    if (( ${#action_modes[@]} > 1 )); then
        log_error "动作参数只能指定一个: ${action_options[*]}"
        return 1
    fi

    # 默认 STABLE_ONLY=1（安全优先）
    export STABLE_ONLY="${STABLE_ONLY:-1}"

    mode="${action_modes[0]:-upgrade}"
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
            [[ "$os_id" == "ubuntu" ]] && distro="Ubuntu" || distro="Debian"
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

    # OS 类型分流：Ubuntu 走 ubuntu_upgrade，Debian 走 main_upgrade
    os_id=$(get_os_id)
    if [[ "$os_id" == "ubuntu" ]]; then
        ubuntu_upgrade
    else
        main_upgrade
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
