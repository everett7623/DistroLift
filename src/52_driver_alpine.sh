# shellcheck shell=bash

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
    local base
    base=$(get_alpine_mirror_base)
    cat << EOF
# Alpine Linux v${target_ver} - 由 ${SCRIPT_NAME} v${SCRIPT_VERSION} 自动生成
${base}/v${target_ver}/main
${base}/v${target_ver}/community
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
    ui_badge INFO "当前版本" "Alpine Linux v${cur} [${cur_stat}]"
    if [[ -z "$nxt" ]]; then
        if [[ "$cur_stat" == "unsupported" || "$cur_stat" == "eol" ]]; then
            ui_badge WARN "升级状态" "当前版本不在自动升级范围（支持 3.19 → 3.23 相邻升级）"
        else
            ui_badge OK "升级状态" "已是最新支持的 Alpine 稳定分支"
        fi
    else
        ui_badge OK "可升级到" "Alpine Linux v${nxt} [stable]"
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

    log_info "${PROJECT_NAME} v${SCRIPT_VERSION} | 当前: Alpine Linux v${cur} [${cur_stat}]"
    if [[ -z "$nxt" ]]; then
        if [[ "$cur_stat" == "unsupported" || "$cur_stat" == "eol" ]]; then
            log_error "Alpine v${cur} 不在当前支持的相邻升级路径中（3.19 → 3.23）"
            exit 1
        fi
        log_success "已是最新支持的 Alpine Linux 版本 v${cur}"
        exit 0
    fi

    check_pending_reboot_state || exit 1
    show_startup_risk_banner "Alpine Linux" "$cur" "$nxt" "v${nxt}"
    confirm_stable_upgrade "Alpine Linux" "$cur" "$nxt" "v${nxt}"

    if [[ "${DRY_RUN:-0}" == "1" ]]; then
        ui_section "模拟模式 (--dry-run): Alpine v${cur} → v${nxt}"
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

    ui_stage_start 2 3 "切换软件源至 v${nxt} 并执行 apk upgrade --available"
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
        show_upgrade_summary_card "Alpine Linux" "$cur" "$nxt" "v${nxt}" "$backup_dir"
        if [[ "${AUTO_REBOOT:-0}" == "1" ]]; then
            safe_reboot
        else
            log_info "未启用 --auto-reboot，请在维护窗口内手动重启: reboot"
        fi
    else
        log_error "Alpine 升级验证失败！期望: v${nxt}，检测到: v${new_ver:-空}"
        exit 1
    fi
}
