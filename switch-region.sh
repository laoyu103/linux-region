#!/usr/bin/env bash
set -euo pipefail

claude_report() {
    if ! command -v python3 >/dev/null || ! command -v curl >/dev/null; then
        error "环境检测需要 python3 和 curl，可用 apt 安装。"
        return 1
    fi
    info "正在检测 Claude 环境，请稍候…"
    python3 -u - "$current_timezone" "$current_locale" "$cyan" "$reset" <<'PYTHON'
import concurrent.futures
import ipaddress
import json
import os
import platform
import re
import secrets
import shutil
import unicodedata
import subprocess
import sys
import time

zone, configured_locale, color, reset = sys.argv[1:]
base = 'https://ip.net.coffee'
unknown = '未知'


def fetch(url, *options):
    # curl follows the same proxy environment as the user's shell.
    start = time.monotonic()
    result = subprocess.run(['curl', '-q', '-s', '--connect-timeout', '3', '-m', '7',
                             '--max-filesize', '524288', *options, '-w', '\n%{http_code}', url],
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
    # getent 走系统名称解析链路，不受 HTTP_PROXY / HTTPS_PROXY 控制。
    # 权威端观测到的递归解析器，不一定就是 Claude HTTPS 连接使用的解析器。
    token = secrets.token_hex(12)
    answers = []
    lookup_ok = False
    lookup_timeout = False
    for index in (1, 2):
        try:
            result = subprocess.run(
                ['getent', 'ahosts', f'{token}-{index}.d.ip.net.coffee'],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=3
            )
            lookup_ok = lookup_ok or result.returncode == 0
            for line in result.stdout.decode('utf-8', 'replace').splitlines():
                fields = line.split()
                address = ip(fields[0]) if fields else None
                if address and address not in answers:
                    answers.append(address)
        except FileNotFoundError:
            return {'servers': [], 'answers': [], 'status': '缺少 getent'}
        except subprocess.TimeoutExpired:
            lookup_timeout = True  # 超时也可能已向权威 DNS 发起查询。

    servers = []
    for _ in range(2):
        time.sleep(1.5)
        values = json_get('/api/dns/result/' + token).get('dns_servers')
        if isinstance(values, list):
            servers = list(dict.fromkeys(filter(None, map(ip, values))))
            if servers:
                break
    status = '解析成功' if lookup_ok else '解析超时' if lookup_timeout else '解析未成功'
    return {'servers': servers, 'answers': answers[:6], 'status': status}


def system_nameservers():
    # WSL 的 10.255.255.254 通常是 DNS Tunneling 地址，而非真实上游。
    try:
        with open('/etc/resolv.conf', encoding='utf-8') as conf:
            addresses = []
            for line in conf:
                parts = line.split('#', 1)[0].split()
                if len(parts) >= 2 and parts[0] == 'nameserver':
                    address = ip(parts[1])
                    if address and address not in addresses:
                        addresses.append(address)
            return addresses[:4]
    except OSError:
        return []


def is_common_fake_ip(value):
    # Mihomo 常见 Fake-IP 地址段；仅凭地址段不能证明上游未查询。
    try:
        address = ipaddress.ip_address(value)
        return (isinstance(address, ipaddress.IPv4Address) and
                address in ipaddress.ip_network('198.18.0.0/15'))
    except ValueError:
        return False

def text(value):
    if isinstance(value, bool) or not isinstance(value, (str, int, float)):
        return unknown
    return ''.join(c for c in str(value) if c.isprintable()).strip()[:200] or unknown


width = min(76, shutil.get_terminal_size((76, 24)).columns)


def paint(value, tone):
    return f'\033[{tone}m{value}{reset}' if color and tone else value


def cells(value):
    return sum(2 if unicodedata.east_asian_width(c) in ('W', 'F') else 1
               for c in value if not unicodedata.combining(c))


def row(label, value, tone=''):
    value = text(value)
    space = width - cells(label) - cells(value)
    if space < 1 and label:
        print(paint(label, '90'))
        space = width - cells(value)
    else:
        print(paint(label, '90'), end='')
    print(' ' * max(0, space) + paint(value, '90' if value == unknown else tone))


def section(title):
    print(paint('─' * width, '90'))
    print(paint(title, '1;36'))


def gauge(score):
    if type(score) not in (int, float) or not 0 <= score <= 100:
        row('信誉分', unknown)
        return
    rating, tone = (('信誉优异', '32') if score >= 80 else ('轻微风险', '33') if score >= 50
                    else ('存在风险', '33') if score >= 25 else ('高风险', '31'))
    label = f'{score:g} / 100'
    print(paint(label, '1;' + tone) + ' ' * max(1, width - cells(label + rating)) + paint(rating, tone))
    marker = round(score / 100 * (width - 1))
    palette = (160, 166, 172, 178, 184, 148, 112, 76, 40, 34)
    for i in range(width):
        ratio = i / max(1, width - 1)
        if i < marker:
            tone = f'38;5;{palette[min(int(ratio * len(palette)), len(palette) - 1)]}'
        else:
            tone = '90'
        print(paint('┃' if i == marker else '▉' if i < marker else '░', '1;37' if i == marker else tone), end='')
    print()
    scale = [' '] * width
    for n in (0, 25, 50, 75, 100):
        offset = min(round(n / 100 * (width - 1)), width - len(str(n)))
        scale[offset:offset + len(str(n))] = str(n)
    print(paint(''.join(scale), '90'))


def joined(data, keys, separator=' · '):
    return separator.join(text(data[k]) for k in keys if data.get(k)) or unknown


def http_row(host, result):
    status = re.match(r'HTTP (\d{3})，(\d+ ms)', result)
    if not status:
        row(host, '✗ ' + result, '31')
        return False
    code, elapsed = status.groups()
    if code == '401':
        row(host, f'✓ 可达 · 需认证 (HTTP 401)  {elapsed}', '32')
        return True
    ok = code.startswith('2')
    row(host, f'{"✓ 可达" if ok else "⚠ 异常"} (HTTP {code})  {elapsed}', '32' if ok else '33')
    return ok


def compare(label, left, right):
    if not left or not right or unknown in (left, right):
        print(paint('· ' + label + '：资料不足', '90'))
    elif left == right:
        print(paint('✓ ' + label + '一致', '32'))
    else:
        print(paint('⚠ ' + label + '不同', '33'))


# 所有耗时请求并行提交；只允许主线程打印，防止任务之间输出交错。
# 依赖 Claude 出口的信誉与归属地任务在后台等待 Claude 请求，不阻塞其他项目。
def claude_profile(claude_future):
    body, _ = claude_future.result()
    trace = dict(line.split('=', 1) for line in body.splitlines() if '=' in line)
    address = ip(trace.get('ip'))
    if not address:
        return {'risk': {}, 'geo': {}, 'address': None, 'trace': trace}
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as inner:
        risk_future = inner.submit(json_get, '/api/iprisk/' + address)
        geo_future = inner.submit(json_get, '/api/geoip/' + address)
        return {'risk': risk_future.result(), 'geo': geo_future.result(), 'address': address, 'trace': trace}


def site_ip_info(url, pattern):
    body, _ = fetch(url)
    match = re.search(pattern, body, re.M)
    address = ip(match[1]) if match else None
    return address, json_get('/api/geoip/' + address) if address else {}


def observed_dns():
    result = dns_check()
    addresses = result['servers'][:8]
    if addresses:
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as inner:
            geos = list(inner.map(lambda address: json_get('/api/geoip/' + address), addresses))
        result['geo'] = dict(zip(addresses, geos))
    else:
        result['geo'] = {}
    return result


presets = {'US': '美国', 'JP': '日本', 'CN': '中国'}
support = {'US': '✓ 美国', 'JP': '✓ 日本', 'CN': '⚠ 中国大陆未列入支持地区'}
claude_ip, cf_ip, cn_ip = None, None, None
geo, risk = {}, {}
trace = {}
website_result = ''
web_ok = False
api_ok = False
hosting = None
cc = unknown

print(paint('═' * min(40, width), '36'))
print(paint('    🤖 Claude AI 环境检测报告', '1;36'))
print(paint('═' * min(40, width), '36'))
section('🖥 当前系统环境')
release = platform.release().lower()
locale_match = re.search(r'_([A-Za-z]{2})(?:[.@]|$)', configured_locale)
locale_cc = locale_match[1].upper() if locale_match else None
row('运行环境', 'WSL2' if 'wsl2' in release else 'WSL' if 'microsoft' in release else platform.system())
row('系统区域', presets.get(locale_cc, locale_cc))
row('系统时区', zone)
row('系统 Locale', configured_locale)
offset = time.strftime('%z')
row('当前 UTC 偏移', 'UTC' + offset[:3] + ':' + offset[3:] if offset else unknown)
encoding = subprocess.run(['locale', 'charmap'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
row('字符编码', encoding.stdout.decode('ascii', 'replace').strip())
print(paint('正在并行检测；完成一项立即输出，不必等待全部结束…', '36'), flush=True)

with concurrent.futures.ThreadPoolExecutor(max_workers=11) as pool:
    claude_future = pool.submit(fetch, 'https://claude.ai/cdn-cgi/trace')
    jobs = {
        claude_future: 'claude',
        pool.submit(claude_profile, claude_future): 'profile',
        pool.submit(site_ip_info, 'https://myip.ipip.net',
                    r'当前\s*IP\s*[:：]\s*([\da-fA-F:.]+)'): 'domestic',
        pool.submit(site_ip_info, 'https://1.1.1.1/cdn-cgi/trace',
                    r'^ip=(\S+)'): 'cloudflare',
        pool.submit(fetch, 'https://api6.ipify.org', '-6'): 'ipv6',
        pool.submit(fetch, 'https://www.anthropic.com/cdn-cgi/trace'): 'anthropic',
        pool.submit(fetch, 'https://api.anthropic.com/v1/models'): 'api',
        pool.submit(json_get, '/claude/status.json'): 'status',
        pool.submit(observed_dns): 'dns'
    }
    for future in concurrent.futures.as_completed(jobs):
        kind = jobs[future]
        try:
            result = future.result()
        except Exception as exc:
            row('⚠ 检测失败 [' + kind + ']', str(exc), '33')
            sys.stdout.flush()
            continue

        if kind == 'claude':
            body, website_result = result
            trace = dict(line.split('=', 1) for line in body.splitlines() if '=' in line)
            claude_ip = ip(trace.get('ip'))
            row('🌐 Claude 出口', (trace.get('loc', '') + ' ' + claude_ip)
                if claude_ip else unknown, '32' if claude_ip else '33')
            web_ok = http_row('⚡ claude.ai', website_result)

        elif kind in ('domestic', 'cloudflare'):
            address, data = result
            label = '🌐 国内站点出口 IPv4' if kind == 'domestic' else '🌐 Cloudflare 出口'
            region = text(data.get('country_code')) if data else unknown
            row(label, ((region.upper() + ' ') if region != unknown else '') + address
                if address else unknown)
            if address:
                row('', joined(data, ('region', 'isp')), '90')
            if kind == 'domestic':
                cn_ip = address
            else:
                cf_ip = address

        elif kind == 'ipv6':
            address = ip(result[0].strip())
            row('🌐 IPv6 出口', address if address and ':' in address else '未检测到',
                '90' if not address else '')

        elif kind == 'profile':
            geo, risk = result['geo'], result['risk']
            # as_completed 无法保证依赖任务的打印先后，独立使用 profile 返回的地址。
            profile_ip = result['address']
            cc = text(geo.get('country_code') or result['trace'].get('loc')).upper() if profile_ip else unknown
            section('🛡 Claude IP 信誉与归属')
            gauge(risk.get('trust_score'))
            row('Claude 支持地区', support.get(cc, cc + ' · 待核对' if cc != unknown else unknown),
                '32' if cc in ('US', 'JP') else '33' if cc == 'CN' else '90')
            row('国家地区', joined(geo, ('country_code', 'country')))
            row('所在城市', joined(geo, ('city', 'region'), ', '))
            hosting = risk.get('is_datacenter')
            residential = risk.get('isResidential')
            row('IP 属性', '机房 IP (Hosting)' if hosting is True
                else '住宅 IP' if residential is True else unknown,
                '33' if hosting is True else '')
            row('ASN', 'AS' + str(risk['asn']) if str(risk.get('asn')).isdigit() else unknown)
            row('运营商', risk.get('asOrganization') or geo.get('isp'))
            row('评分网段', risk.get('cidr'), '90')
            returned_ip = ip(risk.get('ip'))
            if returned_ip and returned_ip != profile_ip:
                row('风险接口返回地址', returned_ip, '90')
            for label, key in [('VPN', 'is_vpn'), ('代理 (Proxy)', 'is_proxy'),
                               ('Tor', 'is_tor'), ('机器人 (Crawler)', 'is_crawler'),
                               ('滥用记录', 'is_abuser')]:
                value = risk.get(key)
                row(label, '⚠ 已标记' if value is True else '✓ 未检测到'
                    if value is False else unknown, '33' if value is True else '32')

        elif kind == 'anthropic':
            http_row('⚡ anthropic.com', result[1])

        elif kind == 'api':
            api_ok = http_row('⚡ api.anthropic.com', result[1])

        elif kind == 'status':
            indicator = result.get('overall_indicator')
            row('⚡ Claude 服务状态', result.get('overall') or indicator,
                '32' if indicator == 'none' else '33')
            for item in result.get('components') or []:
                if isinstance(item, dict) and item.get('name'):
                    row('  ' + text(item['name']), item.get('status_cn') or item.get('status'),
                        '32' if item.get('status') == 'operational' else '33')

        elif kind == 'dns':
            section('🔍 系统 DNS 与 UDP 检测')
            servers = result['servers'][:8]
            geo_cache = result['geo']
            resolvers = system_nameservers()
            row('DNS 检测范围', 'getent 系统解析（独立于 HTTP 代理）')
            row('系统 DNS 地址', ', '.join(resolvers) if resolvers else unknown)
            if '10.255.255.254' in resolvers and 'microsoft' in release:
                row('WSL DNS Tunneling', '已使用转发地址（不代表真实上游）', '90')
            row('随机域名解析', result['status'], '90')
            answers = result['answers']
            if answers:
                row('系统 DNS 回包', ', '.join(answers[:3]))
                if any(is_common_fake_ip(address) for address in answers):
                    row('Fake-IP 线索', '命中 198.18.0.0/15（常见 Mihomo Fake-IP）', '32')
            else:
                row('系统 DNS 回包', '无可用结果', '90')
            row('权威 DNS 观测', f'观测到 {len(servers)} 个解析器' if servers else
                '未观测到（缓存 / Fake-IP / 超时等均可能）', '90')
            countries = [text(geo_cache.get(s, {}).get('country_code')).upper() for s in servers]
            for server in servers:
                row('递归 DNS 出口', server)
                row('DNS 服务商', joined(geo_cache.get(server, {}), ('country', 'isp')))
            if 'CN' in countries:
                row('DNS 地区提示', '含中国解析器；需结合分流策略核实', '33')
            elif servers and cc != unknown and any(c != unknown and c != cc for c in countries):
                row('DNS 地区提示', '与 Claude 出口国家不同（不等于泄漏）', '90')
            elif servers:
                row('DNS 地区提示', '未观察到已知的国家差异', '90')
            proxy_env = any(os.environ.get(key) for key in (
                'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'http_proxy', 'https_proxy', 'all_proxy'
            ))
            row('curl 代理环境', '已设置（请求仍受 NO_PROXY 影响）' if proxy_env else '未设置')
            row('DNS 泄漏结论', '仅凭本检测无法判定；需抓包 / DNS 日志', '90')
            row('检测说明', '系统 DNS 和 Claude HTTPS 代理是不同路径', '90')
            row('UDP / WebRTC 泄露', '未测（CLI 环境）', '90')

        sys.stdout.flush()  # 即使被其他程序捕获 stdout，也实时显示已完成项目。

section('📋 综合检测结果')
print(paint('✓ Claude 网页和 API 均可达' if web_ok and api_ok else '⚠ Claude 连通性检查有异常',
            '32' if web_ok and api_ok else '33'))
compare('Claude 出口与 Cloudflare 出口', claude_ip, cf_ip)
compare('出口 IP 时区与系统时区', risk.get('timezone'), zone)
compare('出口国家与系统 Locale 地区', cc, locale_cc)
if hosting is True:
    print(paint('⚠ 当前出口被标记为机房 IP', '33'))
print(paint('═' * min(40, width), '36'))
print(paint('✅ Claude AI 环境检测完成', '32'))
print(paint('IP 评分及风险标记来自 ip.net.coffee。', '90'))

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

    # Windows 默认 Emoji 字体通常把国旗渲染为 U S / J P / C N。
    # WSL 优先使用常见的独立 Emoji 图标；其他 Linux 终端仍保留国旗。
    # 手动覆盖：REGION_ICON_STYLE=flags|symbols|ascii
    local icon_style="${REGION_ICON_STYLE:-auto}"
    local us_icon jp_icon cn_icon
    if [[ "$icon_style" == auto ]]; then
        if grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null; then
            icon_style=symbols
        else
            icon_style=flags
        fi
    fi
    case "$icon_style" in
        flags)   us_icon='🇺🇸'; jp_icon='🇯🇵'; cn_icon='🇨🇳' ;;
        symbols) us_icon='🗽'; jp_icon='🗾'; cn_icon='🐼' ;;
        ascii)   us_icon='[US]'; jp_icon='[JP]'; cn_icon='[CN]' ;;
        *)       error "REGION_ICON_STYLE 仅支持 auto、flags、symbols 或 ascii"; return 1 ;;
    esac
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
        en_US*) current_region="$us_icon 美国 (US)" ;;
        ja_JP*) current_region="$jp_icon 日本 (JP)" ;;
        zh_CN*) current_region="$cn_icon 中国 (CN)" ;;
        *) current_region="🌐 其他区域" ;;
    esac

    # 提权后的执行不会再次显示菜单。
    while [[ -z "$choice" ]]; do
        echo
        info "════════════════════════════════════"
        info "       🌐 Linux 区域环境管理工具"
        info "════════════════════════════════════"
        printf '当前区域：%s\n系统时区：%s\n系统 Locale：%s\n\n' "$current_region" "$current_timezone" "$current_locale"
        info "───────── 区域环境切换 ─────────"
        printf "  [1] %s 美国 (US) - 洛杉矶\n" "$us_icon"
        printf "  [2] %s 日本 (JP) - 东京\n" "$jp_icon"
        printf "  [3] %s 中国 (CN) - 上海\n" "$cn_icon"
        info "───────── 网络环境检测 ─────────"
        echo "  [4] 🤖 Claude AI 环境检测"
        echo
        echo "  [0] 🚪 退出程序"
        info "════════════════════════════════════"
        echo
        printf '%s请输入选项 [0-4]：%s' "$yellow" "$reset"
        if ! read -r choice </dev/tty; then
            error "无法读取交互输入，请直接指定 us、jp、cn 或 check。"
            return 1
        fi
        case "${choice,,}" in
            4|check)
                claude_report || return 1
                printf '\n%s按 Enter 键返回主菜单…%s' "$yellow" "$reset"
                IFS= read -r </dev/tty || return 0
                choice='' ;;
            '') continue ;;
        esac
    done
    case "${choice,,}" in
        4|check) claude_report; return ;;
        1|us) region="$us_icon 美国 (US)"; timezone=America/Los_Angeles; target_locale=en_US.UTF-8 ;;
        2|jp) region="$jp_icon 日本 (JP)"; timezone=Asia/Tokyo; target_locale=ja_JP.UTF-8 ;;
        3|cn) region="$cn_icon 中国 (CN)"; timezone=Asia/Shanghai; target_locale=zh_CN.UTF-8 ;;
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
