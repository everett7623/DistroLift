# shellcheck shell=bash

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
