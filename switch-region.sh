#!/usr/bin/env bash
set -euo pipefail

main() {
    set -Eeuo pipefail
    local red='' green='' yellow='' cyan='' reset=''
    if [[ -t 1 && "${TERM:-dumb}" != dumb && -z "${NO_COLOR:-}" ]]; then
        red=$'\033[31m'; green=$'\033[32m'; yellow=$'\033[33m'
        cyan=$'\033[36m'; reset=$'\033[0m'
    fi
    info() { printf '%s%s%s\n' "$cyan" "$*" "$reset"; }
    success() { printf '%s%s%s\n' "$green" "$*" "$reset"; }
    warn() { printf '%s%s%s\n' "$yellow" "$*" "$reset"; }
    error() { printf '%s❌ %s%s\n' "$red" "$*" "$reset" >&2; }
    trap 'error "执行失败（第 $LINENO 行），请检查上方错误信息。"' ERR

    local choice="${1:-}" region timezone target_locale
    local current_locale current_timezone current_region config
    if (( $# > 1 )); then
        error "参数过多，用法：switch-region.sh [us|jp|cn]"
        return 1
    fi
    case "${choice,,}" in
        -h|--help|help)
            echo "用法：switch-region.sh [us|jp|cn]"
            echo "不指定参数时进入交互式菜单。"
            return 0 ;;
        0|exit|quit) return 0 ;;
    esac

    if ! command -v apt-get >/dev/null 2>&1; then
        error "仅支持 Debian、Ubuntu 及其衍生系统。"
        return 1
    fi

    current_timezone="$(readlink -f /etc/localtime 2>/dev/null || true)"
    current_timezone="${current_timezone#/usr/share/zoneinfo/}"
    if [[ -z "$current_timezone" || "$current_timezone" == /etc/localtime ]]; then
        current_timezone="$(cat /etc/timezone 2>/dev/null || date +%Z)"
    fi
    current_locale="${LANG:-未知}"
    for config in /etc/locale.conf /etc/default/locale; do
        if [[ -f "$config" ]]; then
            local configured
            configured="$(sed -n 's/^LANG=//p' "$config" | tr -d "\"'" | head -n 1)"
            if [[ -n "$configured" ]]; then
                current_locale="$configured"
                break
            fi
        fi
    done
    case "$current_locale" in
        en_US*) current_region="🇺🇸 美国 (US)" ;;
        ja_JP*) current_region="🇯🇵 日本 (JP)" ;;
        zh_CN*) current_region="🇨🇳 中国 (CN)" ;;
        *) current_region="🌐 其他区域" ;;
    esac

    # 提权后的执行不会再次显示菜单。
    if [[ -z "$choice" ]]; then
        echo
        info "════════════════════════════════════"
        info "       🌐 Linux 区域环境切换工具"
        info "════════════════════════════════════"
        printf '当前区域：%s\n系统时区：%s\n系统 Locale：%s\n\n' "$current_region" "$current_timezone" "$current_locale"
        echo "  [1] 🇺🇸 美国 (US) - 洛杉矶"
        echo "  [2] 🇯🇵 日本 (JP) - 东京"
        echo "  [3] 🇨🇳 中国 (CN) - 上海"
        echo "  [0] 退出程序"
        echo
        printf '%s请输入选项 [0-3]：%s' "$yellow" "$reset"
        if ! read -r choice </dev/tty; then
            error "无法读取交互输入，请直接指定 us、jp 或 cn。"
            return 1
        fi
    fi
    case "${choice,,}" in
        1|us) region="🇺🇸 美国 (US)"; timezone=America/Los_Angeles; target_locale=en_US.UTF-8 ;;
        2|jp) region="🇯🇵 日本 (JP)"; timezone=Asia/Tokyo; target_locale=ja_JP.UTF-8 ;;
        3|cn) region="🇨🇳 中国 (CN)"; timezone=Asia/Shanghai; target_locale=zh_CN.UTF-8 ;;
        0|exit|quit) info "👋 已退出程序。"; return 0 ;;
        *) error "无效选项，请输入 0、1、2、3 或 us、jp、cn。"; return 1 ;;
    esac

    # 使用完整函数提权，避免 /dev/fd 在 sudo 中失效。
    if (( EUID != 0 )); then
        if ! command -v sudo >/dev/null 2>&1; then
            error "未安装 sudo，请使用 root 用户执行。"
            return 1
        fi
        exec sudo bash -c "$(declare -f main); main \"\$@\"" -- "$choice"
    fi

    info "正在切换至 $region..."
    info "[1/5] 正在检查系统依赖..."
    export LC_ALL=C
    unset LANGUAGE TZ
    if ! command -v locale-gen >/dev/null 2>&1 ||
       ! command -v update-locale >/dev/null 2>&1 ||
       [[ ! -f /etc/locale.gen || ! -f "/usr/share/zoneinfo/$timezone" ]]; then
        warn "正在安装 locales 和 tzdata..."
        apt-get update
        DEBIAN_FRONTEND=noninteractive apt-get install -y locales tzdata
    fi
    success "      ✓ 系统依赖检查完成"

    info "[2/5] 正在准备区域语言环境..."
    local loc available
    for loc in en_US.UTF-8 ja_JP.UTF-8 zh_CN.UTF-8; do
        if ! grep -Fqx "$loc UTF-8" /etc/locale.gen; then
            printf '%s UTF-8\n' "$loc" >> /etc/locale.gen
        fi
    done
    available="$(locale -a)"
    if ! grep -Fxiq en_US.utf8 <<< "$available" ||
       ! grep -Fxiq ja_JP.utf8 <<< "$available" ||
       ! grep -Fxiq zh_CN.utf8 <<< "$available"; then
        locale-gen
    fi
    success "      ✓ 区域语言环境准备完成"

    info "[3/5] 正在设置系统时区..."
    if command -v timedatectl >/dev/null 2>&1 &&
       timedatectl set-timezone "$timezone" 2>/dev/null; then
        :
    else
        ln -snf "/usr/share/zoneinfo/$timezone" /etc/localtime
    fi
    printf '%s\n' "$timezone" > /etc/timezone
    success "      ✓ 系统时区设置完成"

    info "[4/5] 正在设置系统区域..."
    update-locale --reset LANG="$target_locale" LC_MESSAGES=en_US.UTF-8
    local var
    while IFS= read -r var; do
        unset "$var"
    done < <(compgen -v LC_ || true)
    export LANG="$target_locale" LC_MESSAGES=en_US.UTF-8
    success "      ✓ 系统区域设置完成"

    info "[5/5] 正在验证环境配置..."
    if ! cmp -s /etc/localtime "/usr/share/zoneinfo/$timezone"; then
        error "系统时区验证失败。"; return 1
    fi
    available="$(locale -a)"
    if ! grep -Fxiq "${target_locale%.UTF-8}.utf8" <<< "$available" ||
       [[ "$(locale charmap)" != UTF-8 ]]; then
        error "系统语言环境验证失败。"; return 1
    fi
    success "      ✓ 环境配置验证通过"
    echo
    success "✅ 区域环境切换成功！"
    printf '  目标区域：%s\n  系统时区：%s\n  系统 Locale：%s\n  命令提示：en_US.UTF-8\n  字符编码：UTF-8\n  当前时间：%s\n' "$region" "$timezone" "$target_locale" "$(date)"
    warn "💡 请重新登录终端，使环境变量生效。"
    if grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null; then
        warn "🐧 检测到 WSL，建议在 Windows PowerShell 执行 wsl --shutdown 后重新进入。"
    fi
    info "验证命令：locale && date"
}

main "$@"
