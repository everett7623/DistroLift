# shellcheck shell=bash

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
