#!/usr/bin/env bash
# 离线验证精简环境：不联网、不安装软件包、不修改内核参数。
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/xray-setup.sh" help >/dev/null
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

(
    # 隔离系统命令，只暴露一台精简 Debian 已有的工具。
    PATH=$work
    get_pm() { echo apt; }
    unzip() { :; }; curl() { :; }; openssl() { :; }; ss() { :; }; ufw() { :; }
    jq() { :; }
    apt-get() { fail "依赖齐全时不应调用 apt-get: $*"; }
    install_deps >/dev/null

    unset -f unzip jq
    apt-get() {
        case "$*" in
        'update -qq') ;;
        'install -y -qq unzip jq')
            [[ ${DEBIAN_FRONTEND:-} == noninteractive ]] || fail '未使用非交互 debconf'
            unzip() { :; }; jq() { :; }
            ;;
        'install -y -qq jq') : >"$work/jq-attempt"; return 1 ;;
        *) fail "意外的软件包请求: $*" ;;
        esac
    }
    install_deps >/dev/null
    command -v unzip >/dev/null || fail '未安装缺失的必需包'
    command -v jq >/dev/null || fail '未自动安装 jq'

    unset -f jq
    install_deps >"$work/no-jq" 2>&1
    [[ -f $work/jq-attempt && $(<"$work/no-jq") == *'[WARN]'*jq* ]] || fail '缺少 jq 时应尝试安装，失败后给出警告'
    if (unset -f unzip; apt-get() { return 1; }; install_deps) >"$work/no-unzip" 2>&1; then
        fail '缺少必需的 unzip 时不应继续安装'
    fi
    curl() { printf '{\n  "tag_name": "app/v2.12.2"\n}\n'; }
    [[ $(get_api_release_tag 'https://example.invalid/latest') == app/v2.12.2 ]] || fail '无 jq 时未读出版本标签'
)

NETWORK_SYSCTL_CONF=$work/sysctl.conf
sysctl() { return 1; }
if enable_icmp >"$work/log" 2>&1; then fail '内核参数应用失败却返回了成功'; fi
grep -Fq '[WARN]' "$work/log"
if grep -Fq '配置完成' "$work/log"; then fail '内核参数应用失败却提示完成'; fi
sysctl() { [[ $1 == -p && $2 == "$NETWORK_SYSCTL_CONF" ]]; }
enable_icmp >"$work/log"
grep -Fqx 'net.ipv4.icmp_echo_ignore_all = 0' "$NETWORK_SYSCTL_CONF"
grep -Fq '配置完成' "$work/log"
printf 'OK: required dependencies, jq installation and fallback, noninteractive apt, sysctl reporting\n'
