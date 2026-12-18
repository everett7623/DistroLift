# shellcheck shell=bash

# ── 脚本自更新（固定标签 + GitHub/CDN 双源 SHA-256 + wget/curl 回退）─────────
get_script_version_from_file() {
    local file="$1"
    awk -F'"' '$1 == "SCRIPT_VERSION=" {print $2; exit}' "$file" 2>/dev/null
}

self_update_mode() {
    local script_path
    if command -v realpath >/dev/null 2>&1; then
        script_path="$(realpath "$0")"
    else
        script_path="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
    fi

    if [[ ! -w "$script_path" ]]; then
        log_error "无写入权限: $script_path"
        log_error "请使用 root 或 sudo 运行: sudo $0 --self-update"
        return 1
    fi

    ui_section "检查并安全更新脚本 (--self-update)"
    mkdir -p "$RUN_DIR"
    local tmp_file="$RUN_DIR/self-update-main.sh"
    log_info "当前版本: v${SCRIPT_VERSION}"

    if ! command -v wget >/dev/null 2>&1 && ! command -v curl >/dev/null 2>&1; then
        log_error "未找到 wget 或 curl，无法执行自更新"
        return 1
    fi

    log_info "探测最新版本元数据..."
    local download_url="$SCRIPT_REPO"
    if ! http_download_file "$download_url" "$tmp_file" 15; then
        log_warning "主地址下载失败，尝试 CDN 回退地址..."
        download_url="$SCRIPT_REPO_CDN"
        if ! http_download_file "$download_url" "$tmp_file" 30; then
            log_error "所有下载地址均失败，请检查网络或尝试 --ipv4"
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
    if ! http_download_file "$primary_tag_url" "$primary_file" 30 \
      || ! http_download_file "$cdn_tag_url" "$cdn_file" 30; then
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

    if ! bash -n "$tmp_file" 2>/dev/null; then
        log_error "远程脚本语法检查失败，拒绝更新"
        rm -f "$tmp_file"
        return 1
    fi

    local backup
    backup="$(dirname "$script_path")/${SCRIPT_NAME}.v${SCRIPT_VERSION}.${RUN_ID}.bak"
    if ! cp -p -- "$script_path" "$backup" 2>/dev/null; then
        log_error "无法备份当前脚本，已拒绝覆盖: $backup"
        rm -f "$tmp_file"
        return 1
    fi
    log_info "已备份当前版本: $backup"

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

    log_success "更新完成: v${SCRIPT_VERSION} → v${remote_version}"
    log_info "重新运行以使用新版本: $0 --help"
}

# ── 脱敏系统诊断报告生成 (--report) ──────────────────────────────────────────
sanitize_sensitive_text() {
    sed -E \
        -e 's#(https?://)[^/@[:space:]]+:[^/@[:space:]]+@#\1***:***@#g' \
        -e 's/(password|passwd|token|secret|apikey|api_key)([[:space:]]*[:=][[:space:]]*)[^[:space:]]+/\1\2***REDACTED***/gi'
}

report_mode() {
    local report_file="${TMPDIR:-/tmp}/distrolift-report-${RUN_ID}.txt"
    ui_section "生成脱敏系统诊断报告 (--report)"

    {
        printf '=== DistroLift Diagnostic Report ===\n'
        printf 'Version   : %s (%s)\n' "$SCRIPT_VERSION" "$SCRIPT_DATE"
        printf 'Timestamp : %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
        printf 'OS ID     : %s\n' "$(get_os_id || echo unknown)"
        printf 'Arch      : %s\n' "$(uname -m 2>/dev/null || echo unknown)"
        printf 'Kernel    : %s\n' "$(uname -r 2>/dev/null || echo unknown)"
        printf 'Virt      : %s\n' "$(detect_virt_type)"
        printf 'Boot Mode : %s\n' "$(detect_boot_mode)"
        printf 'Boot Disk : %s\n' "$(detect_boot_disk || echo none)"
        printf 'Mem/Swap  : %sMB / %sMB\n' "$(get_mem_total_mb)" "$(get_swap_total_mb)"
        printf '/usr-merge: bin=%s lib=%s\n\n' "$([[ -L /bin ]] && echo symlink || echo dir)" "$([[ -L /lib ]] && echo symlink || echo dir)"

        printf '--- /etc/os-release ---\n'
        cat /etc/os-release 2>/dev/null || echo '(missing)'

        printf '\n--- Disk Usage (df -Ph) ---\n'
        df -Ph / /boot /var 2>/dev/null || true

        printf '\n--- Block Devices (lsblk raw) ---\n'
        lsblk -d -n -p -r -o NAME,TYPE,SIZE 2>/dev/null || true

        printf '\n--- Repositories (Sanitized) ---\n'
        if [[ -f /etc/apt/sources.list || -d /etc/apt/sources.list.d ]]; then
            grep -RhsE '^(deb|Types:|URIs:|Suites:|Components:|Signed-By:)' \
                /etc/apt/sources.list /etc/apt/sources.list.d 2>/dev/null \
                | sanitize_sensitive_text || true
        elif [[ -f /etc/apk/repositories ]]; then
            sanitize_sensitive_text </etc/apk/repositories 2>/dev/null || true
        elif [[ -d /etc/yum.repos.d ]]; then
            grep -RhsE '^(\[|baseurl=|mirrorlist=|enabled=)' /etc/yum.repos.d 2>/dev/null \
                | sanitize_sensitive_text || true
        fi

        if command -v dpkg >/dev/null 2>&1; then
            printf '\n--- dpkg --audit ---\n'
            dpkg --audit 2>&1 || true
            if command -v apt-mark >/dev/null 2>&1; then
                printf '\n--- apt-mark showhold ---\n'
                apt-mark showhold 2>/dev/null || true
            fi
        fi
    } >"$report_file"

    chmod 600 "$report_file" 2>/dev/null || true
    log_success "脱敏诊断报告已生成: $report_file"
    log_info "提交 Issue 前请再次确认报告中不包含任何私有内网或敏感业务信息"
}
