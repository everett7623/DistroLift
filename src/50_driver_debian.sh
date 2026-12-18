# shellcheck shell=bash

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
