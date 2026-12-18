# shellcheck shell=bash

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
