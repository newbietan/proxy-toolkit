#!/usr/bin/env bash
# bash tests/tls.sh — 离线测试，仅依赖 Bash、OpenSSL、Python 3，不调用 install。
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/xray-setup.sh" help >/dev/null
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

HYSTERIA_CONFIG_DIR="$work/hysteria"
XRAY_CONFIG_DIR="$work/xray"
XRAY_DIR="$work/bin"
XRAY_CONFIG="$XRAY_CONFIG_DIR/config.json"
XRAY_LOG="$work/log"
INSTALL_INFO="$XRAY_CONFIG_DIR/install-info.conf"
cert="$HYSTERIA_CONFIG_DIR/server.crt"
name=node.example
pass='test @|&#/%"'
v4=192.0.2.1
v6=2001:db8::1

generate_hysteria_cert "$name" >/dev/null
openssl verify -purpose sslserver -CAfile "$cert" "$cert" >/dev/null
openssl x509 -noout -text -in "$cert" > "$work/cert.txt"
grep -Fq "DNS:$name" "$work/cert.txt"
grep -Fq 'ASN1 OID: prime256v1' "$work/cert.txt"
cp "$cert" "$work/original.crt"
if generate_hysteria_cert 'not a DNS name' >/dev/null 2>&1; then fail 'invalid SAN accepted'; fi
cmp "$cert" "$work/original.crt"

check_links() {
    save_hysteria_info 443 "$3" 20000 21000 "$pass" "$name" "$1" "$2" >/dev/null
    show_info > "$work/show"
    python3 - "$work" "$cert" "$pass" "$name" "$@" <<'PY'
import hashlib, ssl, sys
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlsplit
work, cert, password, sni, v4, v6, hop = sys.argv[1:]
work = Path(work)
pin = hashlib.sha256(ssl.PEM_cert_to_DER_cert(Path(cert).read_text())).hexdigest()
links = [line for line in (work / 'show').read_text().splitlines() if line.startswith('hysteria2://')]
hosts = [v for v in (v4, v6) if v]
assert len(links) == len(hosts)
for link, host in zip(links, hosts):
    uri = urlsplit(link)
    assert uri.hostname == host and uri.port == 443 and unquote(uri.username) == password
    assert uri.fragment == ('Hysteria2' if len(hosts) == 1 else 'Hysteria2-IPv' + ('6' if ':' in host else '4'))
    query = parse_qs(uri.query, keep_blank_values=True, strict_parsing=True)
    assert [value.lower() for value in query.pop('pinSHA256')] == [pin], 'wrong leaf certificate fingerprint'
    expected = {'sni': [sni], 'insecure': ['0']}
    if hop == 'true':
        expected['mport'] = ['20000-21000']
    assert query == expected
PY
}
check_links "$v4" '' false
check_links '' "$v6" false
check_links "$v4" "$v6" true

# 换证后读取当前证书，不使用安装时缓存的指纹。
old_pin=$(cert_sha256 "$cert")
generate_hysteria_cert "$name" >/dev/null
[[ $(cert_sha256 "$cert") != "$old_pin" ]]
if openssl verify -CAfile "$work/original.crt" "$cert" >/dev/null 2>&1; then fail 'old trust accepted new certificate'; fi
check_links "$v4" '' false
mv "$cert" "$work/cdn.crt"
for state in missing corrupt; do
    if [[ $state == corrupt ]]; then printf 'not a certificate\n' > "$cert"; fi
    if show_info > "$work/show" 2>&1; then fail "$state certificate accepted"; fi
    if grep -q 'hysteria2://' "$work/show"; then fail 'unverified link exported'; fi
done

# 只检查配置生成器：不调用 Xray、读取外部证书或接触系统服务。
generate_uuid() { echo '00000000-0000-4000-8000-000000000001'; }
generate_keys() { printf 'Private: test-private\nPublic: test-public\n'; }
generate_short_id() { echo '0123456789abcdef'; }
get_cert_content() { printf '%s|%s\n' "$work/cdn.crt" "$HYSTERIA_CONFIG_DIR/server.key"; }
generate_config direct '' 443 "$name" "$v4" "$v6" >/dev/null
show_info > "$work/show"
[[ $(grep -c '^vless://' "$work/show") == 2 ]]
grep -Fq "@${v4}:443?encryption=none&flow=xtls-rprx-vision&security=reality" "$work/show"
grep -Fq "@[${v6}]:443?encryption=none&flow=xtls-rprx-vision&security=reality" "$work/show"

generate_config cdn "$name" 443 '' "$v4" '' >/dev/null
python3 - "$XRAY_CONFIG" <<'PY'
import json, sys
from pathlib import Path
stream = json.loads(Path(sys.argv[1]).read_text())['inbounds'][0]['streamSettings']
assert stream['security'] == 'tls' and stream['tlsSettings']['minVersion'] == '1.2'
PY
show_info > "$work/show"
grep -Fq 'Full (strict)' "$work/show"
[[ $(grep -c '^vless://' "$work/show") == 1 ]]
grep -Fq "@${name}:443?encryption=none&security=tls" "$work/show"
printf 'OK: certificate, text links for all three modes, rotation, fail-closed export, CDN TLS\n'
