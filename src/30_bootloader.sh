# shellcheck shell=bash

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
