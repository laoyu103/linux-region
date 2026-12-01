#!/usr/bin/env bash
set -euo pipefail

claude_report() {
    if ! command -v python3 >/dev/null || ! command -v curl >/dev/null; then
        error "环境检测需要 python3 和 curl，可用 apt 安装。"
        return 1
    fi
    info "正在检测 Claude 环境，请稍候…"
    python3 - "$current_timezone" "$current_locale" "$cyan" "$reset" <<'PYTHON'
import concurrent.futures
import ipaddress
import json
import os
import platform
import re
import secrets
import subprocess
import sys
import time

zone, configured_locale, color, reset = sys.argv[1:]
base = 'https://ip.net.coffee'
unknown = '未知'


def fetch(url):
    # curl follows the same proxy environment as the user's shell.
    start = time.monotonic()
    result = subprocess.run(['curl', '-q', '-s', '--connect-timeout', '3', '-m', '7',
                             '--max-filesize', '524288', '-w', '\n%{http_code}', url],
                            stdout=subprocess.PIPE)
    body, _, status = result.stdout.rpartition(b'\n')
    elapsed = round((time.monotonic() - start) * 1000)
    if result.returncode:
        reason = '超时' if result.returncode == 28 else f'请求失败 (curl {result.returncode})'
        return '', f'{reason}，{elapsed} ms'
    return (body.decode('utf-8', 'replace') if status.startswith(b'2') else '',
            f'HTTP {status.decode("ascii", "replace")}，{elapsed} ms')


def json_get(path):
    body, _ = fetch(base + path)
    try:
        data = json.loads(body)
    except (ValueError, RecursionError):
        return {}
    return data if isinstance(data, dict) else {}


def ip(value):
    try:
        return str(ipaddress.ip_address(value)) if isinstance(value, str) and '%' not in value else None
    except ValueError:
        return None


def dns_check():
    token = secrets.token_hex(12)
    for index in (1, 2):
        try:
            subprocess.run(['getent', 'ahosts', f'{token}-{index}.d.ip.net.coffee'],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3)
        except FileNotFoundError:
            return []
        except subprocess.TimeoutExpired:
            pass  # The authoritative server may already have seen this lookup.
    for _ in range(2):
        time.sleep(1.5)
        values = json_get('/api/dns/result/' + token).get('dns_servers')
        if isinstance(values, list):
            servers = list(dict.fromkeys(filter(None, map(ip, values))))
            if servers:
                return servers
    return []


def text(value):
    if isinstance(value, bool) or not isinstance(value, (str, int, float)):
        return unknown
    return ''.join(c for c in str(value) if c.isprintable()).strip()[:200] or unknown


def flag(value):
    return '是' if value is True else '否' if value is False else unknown


def section(title):
    print(f'\n{color}{title}{reset}')


def geo_label(data):
    return ' '.join(text(data[k]) for k in ('country', 'region', 'city', 'isp') if data.get(k)) or unknown


with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
    dns = pool.submit(dns_check)
    status = pool.submit(json_get, '/claude/status.json')
    api = pool.submit(fetch, 'https://api.anthropic.com/v1/models')
    domestic = pool.submit(fetch, 'https://myip.ipip.net')
    cf = pool.submit(fetch, 'https://1.1.1.1/cdn-cgi/trace')
    body, website_result = fetch('https://claude.ai/cdn-cgi/trace')
    trace = dict(line.split('=', 1) for line in body.splitlines() if '=' in line)
    claude_ip = ip(trace.get('ip'))
    risk_task = pool.submit(json_get, '/api/iprisk/' + claude_ip) if claude_ip else None
    geo_task = pool.submit(json_get, '/api/geoip/' + claude_ip) if claude_ip else None
    cf_match = re.search(r'^ip=(\S+)', cf.result()[0], re.M)
    cn_match = re.search(r'当前\s*IP\s*[:：]\s*([\da-fA-F:.]+)', domestic.result()[0])
    geo = geo_task.result() if geo_task else {}
    risk = risk_task.result() if risk_task else {}

    section('网络出口')
    print('Claude 出口 IP：', claude_ip or unknown)
    print('Claude 出口归属：', geo_label(geo) if geo else text(trace.get('loc')))
    print('Cloudflare 出口 IP：', (cf_match and ip(cf_match[1])) or unknown)
    print('国内站点出口 IP（IPIP.NET）：', (cn_match and ip(cn_match[1])) or unknown)

    section('Claude 出口信誉（ip.net.coffee 网段数据）')
    print('信誉分：', text(risk.get('trust_score')), '  网段：', text(risk.get('cidr')))
    returned_ip = ip(risk.get('ip'))
    if returned_ip and returned_ip != claude_ip:
        print('风险接口返回的地址：', returned_ip)
    print('ASN：', text(risk.get('asn')), text(risk.get('asOrganization')))
    for label, key in [('住宅', 'isResidential'), ('机房', 'is_datacenter'), ('VPN', 'is_vpn'),
                       ('代理', 'is_proxy'), ('Tor', 'is_tor'), ('滥用记录', 'is_abuser')]:
        print(f'{label}：{flag(risk.get(key))}')

    section('Claude 连通性与服务状态')
    print('Claude 网页 trace：', website_result)
    print('Claude API（无凭据）：', api.result()[1])
    service = status.result()
    print('服务整体状态（ip.net.coffee）：', text(service.get('overall') or service.get('overall_indicator')))
    components = service.get('components')
    if isinstance(components, list):
        for item in components:
            if isinstance(item, dict) and item.get('name'):
                print(f'  {text(item["name"])}：{text(item.get("status_cn") or item.get("status"))}')

    section('系统 DNS 解析出口')
    servers = dns.result()
    country = text(geo.get('country_code') or trace.get('loc')).upper()
    if servers:
        for server, data in zip(servers[:8], pool.map(json_get, ['/api/geoip/' + s for s in servers[:8]])):
            cc = text(data.get('country_code')).upper()
            hint = '（与 Claude 出口国家不同）' if unknown not in (cc, country) and cc != country else ''
            print(f'{server}  {geo_label(data)}{hint}')
    else:
        print('未知（未取得本次系统解析的观测结果）')

section('本机环境')
print('运行环境：', 'WSL' if 'microsoft' in platform.release().lower() else platform.system())
print('系统时区：', text(zone), '  出口 IP 时区：', text(risk.get('timezone')))
print('系统 Locale：', text(configured_locale), '  当前 LANG：', text(os.getenv('LANG')))
encoding = subprocess.run(['locale', 'charmap'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
print('字符编码：', text(encoding.stdout.decode('ascii', 'replace').strip()))
print('浏览器 WebRTC、Canvas、WebGL 和 Cookie：未测')
PYTHON
}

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
        error "参数过多，用法：switch-region.sh [us|jp|cn|check]"
        return 1
    fi
    case "${choice,,}" in
        -h|--help|help)
            echo "用法：switch-region.sh [us|jp|cn|check]"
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
        echo "  [4] Claude 环境检测（只读）"
        echo "  [0] 退出程序"
        echo
        printf '%s请输入选项 [0-4]：%s' "$yellow" "$reset"
        if ! read -r choice </dev/tty; then
            error "无法读取交互输入，请直接指定 us、jp、cn 或 check。"
            return 1
        fi
    fi
    case "${choice,,}" in
        4|check) claude_report; return ;;
        1|us) region="🇺🇸 美国 (US)"; timezone=America/Los_Angeles; target_locale=en_US.UTF-8 ;;
        2|jp) region="🇯🇵 日本 (JP)"; timezone=Asia/Tokyo; target_locale=ja_JP.UTF-8 ;;
        3|cn) region="🇨🇳 中国 (CN)"; timezone=Asia/Shanghai; target_locale=zh_CN.UTF-8 ;;
        0|exit|quit) info "👋 已退出程序。"; return 0 ;;
        *) error "无效选项，请输入 0、1、2、3、4 或 us、jp、cn、check。"; return 1 ;;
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
