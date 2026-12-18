#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_DIR="${ROOT_DIR}/src"
OUT_FILE="${ROOT_DIR}/distro_upgrade.sh"

CHECK_ONLY=0
if [[ "${1:-}" == "--check" ]]; then
    CHECK_ONLY=1
elif [[ $# -gt 0 ]]; then
    printf 'Usage: %s [--check]\n' "$0" >&2
    exit 1
fi

mapfile -t modules < <(LC_ALL=C find "$SRC_DIR" -maxdepth 1 -type f -name '[0-9][0-9]_*.sh' | LC_ALL=C sort)
if (( ${#modules[@]} == 0 )); then
    printf 'ERROR: no source modules found under %s\n' "$SRC_DIR" >&2
    exit 1
fi

tmp_out="$(mktemp)"
trap 'rm -f "$tmp_out"' EXIT

first=1
for mod in "${modules[@]}"; do
    mod_name="$(basename "$mod")"
    if (( first )); then
        # Keep shebang and file header intact from 00_header.sh
        tr -d '\r' < "$mod" >> "$tmp_out"
        first=0
    else
        printf '\n# ── [Module: %s] ──────────────────────────────────────────────────\n' "$mod_name" >> "$tmp_out"
        # Strip module-only shebang / shellcheck shell=bash directives
        tr -d '\r' < "$mod" | awk '
            NR == 1 && /^#!\/(usr\/bin\/env )?bash/ { next }
            NR <= 3 && /^# shellcheck shell=bash/ { next }
            { print }
        ' >> "$tmp_out"
    fi
done

if (( CHECK_ONLY )); then
    if [[ ! -f "$OUT_FILE" ]]; then
        printf 'FAIL: %s does not exist; run make build\n' "$OUT_FILE" >&2
        exit 1
    fi
    if ! diff -u "$OUT_FILE" "$tmp_out"; then
        printf 'FAIL: %s is out of sync with src/*.sh; run make build\n' "$OUT_FILE" >&2
        exit 1
    fi
    printf 'build sync check passed (%d modules)\n' "${#modules[@]}"
    exit 0
fi

mv -f "$tmp_out" "$OUT_FILE"
chmod +x "$OUT_FILE"
printf 'built %s from %d modules\n' "$OUT_FILE" "${#modules[@]}"
