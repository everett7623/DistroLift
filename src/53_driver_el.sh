# shellcheck shell=bash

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
