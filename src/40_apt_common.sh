# shellcheck shell=bash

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
