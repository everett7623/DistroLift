#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016,SC2317,SC2329
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT_DIR}/distro_upgrade.sh"

fail() {
    printf 'UNIT FAIL: %s\n' "$1" >&2
    exit 1
}

# shellcheck source=../distro_upgrade.sh
source "$SCRIPT"
trap - EXIT

# 1. Multi-OS mappings: Alpine & Rocky/AlmaLinux
[[ "$(get_os_family debian)" == "apt" ]] || fail "debian family"
[[ "$(get_os_family ubuntu)" == "apt" ]] || fail "ubuntu family"
[[ "$(get_os_family alpine)" == "alpine" ]] || fail "alpine family"
[[ "$(get_os_family rocky)" == "el" ]] || fail "rocky family"
[[ "$(get_os_family almalinux)" == "el" ]] || fail "almalinux family"

[[ "$(get_next_version 3.19 alpine)" == "3.20" ]] || fail "Alpine 3.19 -> 3.20"
[[ "$(get_next_version 3.22 alpine)" == "3.23" ]] || fail "Alpine 3.22 -> 3.23"
[[ "$(get_next_version 3.23 alpine)" == "3.24" ]] || fail "Alpine 3.23 -> 3.24"
[[ "$(get_next_version 3.24 alpine)" == "3.25" ]] || fail "Alpine 3.24 -> 3.25"
[[ -z "$(STABLE_ONLY=1 get_next_version 3.25 alpine)" ]] || fail "Alpine 3.25 stable latest"
[[ "$(STABLE_ONLY=0 get_next_version 3.25 alpine)" == "edge" ]] || fail "Alpine 3.25 -> edge beta"
[[ -z "$(STABLE_ONLY=0 get_next_version edge alpine)" ]] || fail "Alpine edge latest"
[[ "$(get_version_info 3.18 alpine)" == "v3.18|eol" ]] || fail "Alpine 3.18 eol"
[[ "$(get_version_info edge alpine)" == "edge|beta" ]] || fail "Alpine edge status"

# Beta / Testing / Interim mappings for Debian & Ubuntu
[[ -z "$(STABLE_ONLY=1 get_next_version 14 debian)" ]] || fail "Debian 14 blocked in stable-only"
[[ "$(STABLE_ONLY=0 get_next_version 14 debian)" == "sid" ]] || fail "Debian 14 -> sid in beta"
[[ -z "$(STABLE_ONLY=0 get_next_version sid debian)" ]] || fail "Debian sid latest"
[[ "$(get_version_info sid debian)" == "sid|unstable" ]] || fail "Debian sid status"

[[ -z "$(STABLE_ONLY=1 get_next_version 26.04 ubuntu)" ]] || fail "Ubuntu 26.04 LTS latest in stable-only"
[[ "$(STABLE_ONLY=0 get_next_version 26.04 ubuntu)" == "26.10" ]] || fail "Ubuntu 26.04 -> 26.10 in beta"
[[ "$(STABLE_ONLY=0 get_next_version 26.10 ubuntu)" == "27.04" ]] || fail "Ubuntu 26.10 -> 27.04 in beta"
[[ -z "$(STABLE_ONLY=0 get_next_version 27.04 ubuntu)" ]] || fail "Ubuntu 27.04 beta latest"
[[ "$(STABLE_ONLY=0 get_next_version 25.04 ubuntu)" == "25.10" ]] || fail "Ubuntu 25.04 -> 25.10 interim"
[[ "$(get_version_info 26.10 ubuntu)" == "stonking|interim" ]] || fail "Ubuntu 26.10 status"
[[ "$(get_version_info 27.04 ubuntu)" == "tenacious|beta" ]] || fail "Ubuntu 27.04 status"

[[ "$(get_next_version 8 rocky)" == "9" ]] || fail "Rocky 8 -> 9"
[[ "$(get_next_version 9 almalinux)" == "10" ]] || fail "AlmaLinux 9 -> 10"
[[ -z "$(get_next_version 10 rocky)" ]] || fail "Rocky 10 latest"
[[ "$(get_el_leapp_data_pkg rocky)" == "leapp-data-rocky" ]] || fail "Rocky leapp data pkg"
[[ "$(get_el_leapp_data_pkg almalinux)" == "leapp-data-almalinux" ]] || fail "Alma leapp data pkg"

# 2. Deb822 & .list source rendering (security + correctness)
deb13_822="$(render_debian_sources 13 trixie deb822)"
grep -q '^Types: deb$' <<<"$deb13_822" || fail "Debian 13 Deb822 missing Types: deb"
grep -q '^Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg$' <<<"$deb13_822" || fail "Debian 13 Deb822 missing Signed-By"
grep -q 'non-free-firmware' <<<"$deb13_822" || fail "Debian 13 Deb822 missing non-free-firmware"
grep -q 'trixie-updates' <<<"$deb13_822" || fail "Debian 13 Deb822 missing trixie-updates"
grep -qi 'deb-src\|Trusted:' <<<"$deb13_822" && fail "Debian 13 Deb822 unsafe entries"

deb14_list="$(render_debian_sources 14 forky list)"
grep -q 'forky-updates' <<<"$deb14_list" && fail "Debian 14 testing should omit -updates to avoid mirror 404"

deb_sid_822="$(render_debian_sources sid sid deb822)"
grep -q '^Suites: sid$' <<<"$deb_sid_822" || fail "Debian sid Deb822 missing Suites: sid"
grep -q 'sid-security\|sid-updates' <<<"$deb_sid_822" && fail "Debian sid must not emit security/updates suites"
grep -q 'non-free-firmware' <<<"$deb_sid_822" || fail "Debian sid missing non-free-firmware"
grep -qi 'deb-src\|Trusted:' <<<"$deb_sid_822" && fail "Debian sid unsafe entries"

ub26_822="$(
    SCRIPT_PATH="$SCRIPT" bash -c '
        source "$SCRIPT_PATH"
        trap - EXIT
        uname() { echo aarch64; }
        MIRROR="cn"
        render_ubuntu_sources 26.04 resolute deb822
    '
)"
grep -q '^URIs: http://mirrors.aliyun.com/ubuntu-ports$' <<<"$ub26_822" || fail "Ubuntu arm64 Deb822 ports URI"
grep -q '^Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg$' <<<"$ub26_822" || fail "Ubuntu Deb822 Signed-By"
grep -qi 'deb-src\|Trusted:' <<<"$ub26_822" && fail "Ubuntu Deb822 unsafe entries"

# 3. Alpine repositories rendering (stable & edge)
alpine_cn="$(MIRROR=cn render_alpine_repositories 3.25)"
grep -q '^https://mirrors.aliyun.com/alpine/v3.25/main$' <<<"$alpine_cn" || fail "Alpine cn main repo"
grep -q '^https://mirrors.aliyun.com/alpine/v3.25/community$' <<<"$alpine_cn" || fail "Alpine cn community repo"
grep -q 'edge' <<<"$alpine_cn" && fail "Alpine stable upgrade should not emit edge"

alpine_edge="$(MIRROR=tuna render_alpine_repositories edge)"
grep -q '^https://mirrors.tuna.tsinghua.edu.cn/alpine/edge/main$' <<<"$alpine_edge" || fail "Alpine edge main repo"
grep -q '^https://mirrors.tuna.tsinghua.edu.cn/alpine/edge/community$' <<<"$alpine_edge" || fail "Alpine edge community repo"
grep -q 'vedge' <<<"$alpine_edge" && fail "Alpine edge must not prepend v prefix"

# 4. CLI =value flags, --ipv4, --no-color, --sources-format, --allow-beta
cli_v41_probe="$(
    SCRIPT_PATH="$SCRIPT" bash -c '
        source "$SCRIPT_PATH"
        trap - EXIT
        log_info() { :; }
        log_debug() { :; }
        check_upgrade() {
            printf "%s|%s|%s|%s|%s|%s\n" "$MIRROR" "$IP_VERSION" "$NO_COLOR_FLAG" "$SOURCES_FORMAT" "$ASSUME_YES" "$STABLE_ONLY"
        }
        main --check --mirror=tuna --ipv4 --no-color --sources-format=deb822 --yes --allow-beta
    '
)"
[[ "$cli_v41_probe" == "tuna|4|1|deb822|1|0" ]] || fail "CLI v4.1 flags parsing failed: $cli_v41_probe"

# 5. Container & Btrfs/ZFS Swap compatibility + Alpine low-resource thresholds
container_swap_probe="$(
    SCRIPT_PATH="$SCRIPT" bash -c '
        source "$SCRIPT_PATH"
        trap - EXIT
        log_info() { :; }
        log_warning() { :; }
        is_container() { return 0; }
        get_mem_total_mb() { echo 512; }
        get_swap_total_mb() { echo 0; }
        get_available_mb() { echo 3072; }
        fallocate() { echo "CALLED_FALLOCATE"; return 1; }
        swapon() { echo "CALLED_SWAPON"; return 1; }
        check_upgrade_capacity debian
        prepare_temporary_swap debian
        echo "OK"
    '
)"
[[ "$container_swap_probe" == "OK" ]] || fail "Container 512MB swap path should not abort or call swapon: $container_swap_probe"

btrfs_swap_probe="$(
    SCRIPT_PATH="$SCRIPT" bash -c '
        source "$SCRIPT_PATH"
        trap - EXIT
        USE_SUDO=""
        calls=""
        rm() { :; }
        truncate() { calls="${calls}truncate,"; }
        chattr() { calls="${calls}chattr,"; }
        dd() { calls="${calls}dd"; }
        fallocate() { calls="${calls}FALLOCATE_BAD"; }
        create_swap_backing_file /tmp/fake.swap 512 btrfs 0
        echo "$calls"
    '
)"
[[ "$btrfs_swap_probe" == "truncate,chattr,dd" ]] || fail "Btrfs swap must use truncate+chattr+dd: $btrfs_swap_probe"

alpine_cap_probe="$(
    SCRIPT_PATH="$SCRIPT" bash -c '
        source "$SCRIPT_PATH"
        trap - EXIT
        log_info() { :; }
        log_error() { :; }
        is_container() { return 1; }
        has_separate_boot_mount() { return 1; }
        get_mem_total_mb() { echo 128; }
        get_swap_total_mb() { echo 0; }
        get_available_mb() { echo 512; }
        check_upgrade_capacity alpine && echo "PASS_128"
        get_mem_total_mb() { echo 32; }
        check_upgrade_capacity alpine && echo "BAD_32" || echo "REJECT_32"
    '
)"
[[ "$alpine_cap_probe" == $'PASS_128\nREJECT_32' ]] || fail "Alpine capacity thresholds incorrect: $alpine_cap_probe"

# 6. Non-GRUB bootloader (e.g. extlinux / systemd-boot) must not set BOOTLOADER_ACTION_REQUIRED
non_grub_probe="$(
    SCRIPT_PATH="$SCRIPT" bash -c '
        source "$SCRIPT_PATH"
        trap - EXIT
        log_info() { :; }
        detect_boot_mode() { echo bios; }
        detect_boot_disk() { echo /dev/vda; }
        has_grub_installed() { return 1; }
        BOOTLOADER_ACTION_REQUIRED=0
        verify_boot_loader
        echo "$BOOTLOADER_ACTION_REQUIRED"
    '
)"
[[ "$non_grub_probe" == "0" ]] || fail "Non-GRUB BIOS system should not flag BOOTLOADER_ACTION_REQUIRED"

# 7. Diagnostic report credential sanitization (secure-code-review)
sanitized="$(
    printf 'deb http://alice:s3cr3tPass@repo.internal/debian trixie main\ntoken = ghp_FakeToken999\npassword: MySecret42\n' \
        | sanitize_sensitive_text
)"
grep -q 's3cr3tPass\|ghp_FakeToken999\|MySecret42' <<<"$sanitized" \
    && fail "sanitize_sensitive_text leaked credentials: $sanitized"
grep -q 'http://\*\*\*:\*\*\*@repo.internal/debian' <<<"$sanitized" \
    || fail "sanitize_sensitive_text did not mask URL basic-auth"
grep -q 'REDACTED' <<<"$sanitized" \
    || fail "sanitize_sensitive_text did not mask token/password lines"

# 8. Pending reboot state guard
state_tmp="$(mktemp)"
state_probe="$(
    SCRIPT_PATH="$SCRIPT" STATE_TMP="$state_tmp" bash -c '
        source "$SCRIPT_PATH"
        trap - EXIT
        log_warning() { :; }
        log_error() { :; }
        STATE_FILE="$STATE_TMP"
        printf "LAST_BOOT_ID=boot-111\nLAST_TO=12\n" >"$STATE_FILE"
        get_current_boot_id() { echo "boot-111"; }
        FORCE=0
        check_pending_reboot_state && echo "BAD_SAME" || echo "BLOCKED_SAME"
        FORCE=1
        check_pending_reboot_state && echo "FORCED_OK"
        get_current_boot_id() { echo "boot-222"; }
        FORCE=0
        check_pending_reboot_state && echo "NEW_BOOT_OK"
    '
)"
rm -f "$state_tmp"
[[ "$state_probe" == $'BLOCKED_SAME\nFORCED_OK\nNEW_BOOT_OK' ]] \
    || fail "pending reboot state guard failed: $state_probe"

# 9. UI NO_COLOR & duration formatting
NO_COLOR=1 init_colors
[[ -z "$RED" && -z "$GREEN" && -z "$BLUE" && -z "$NC" ]] || fail "NO_COLOR did not disable ANSI codes"
[[ "$(format_duration 45)" == "45s" ]] || fail "format_duration seconds"
[[ "$(format_duration 135)" == "2m 15s" ]] || fail "format_duration minutes"

# 10. EL/Leapp preflight safety when leapp is missing or reports inhibitor
el_probe="$(
    SCRIPT_PATH="$SCRIPT" bash -c '
        source "$SCRIPT_PATH"
        trap - EXIT
        log_info() { :; }
        log_error() { :; }
        ui_section() { :; }
        get_os_id() { echo rocky; }
        check_upgrade_capacity() { return 0; }
        command() {
            if [[ "$1" == "-v" && "$2" == "leapp" ]]; then return 1; fi
            if [[ "$1" == "-v" && "$2" == "dnf" ]]; then return 0; fi
            builtin command "$@"
        }
        preflight_el && echo "BAD_NO_LEAPP" || echo "STOPPED_NO_LEAPP"
    '
)"
[[ "$el_probe" == "STOPPED_NO_LEAPP" ]] || fail "EL preflight did not stop when leapp is missing: $el_probe"

printf 'unit tests passed\n'
