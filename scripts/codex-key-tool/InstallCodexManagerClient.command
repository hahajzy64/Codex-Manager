#!/bin/bash

set -euo pipefail

SERVER_IP="192.168.20.36"
SERVER_HOST="codexmanager.tools.home.arpa"
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
CERT_PATH="${SCRIPT_DIR}/CaddyLocalRootCA.crt"
HOSTS_PATH="/etc/hosts"
HOSTS_TEMP=""

cleanup() {
    status=$?
    if [ -n "$HOSTS_TEMP" ] && [ -e "$HOSTS_TEMP" ]; then
        rm -f "$HOSTS_TEMP"
    fi
    if [ "$status" -ne 0 ]; then
        printf '\n安装失败。按回车键关闭窗口。\n' >&2
        read -r _ || true
    fi
    exit "$status"
}
trap cleanup EXIT HUP INT TERM

printf '\nCodexManager 客户端环境安装（macOS）\n'
printf '服务地址: https://%s\n' "$SERVER_HOST"
printf '服务器 IP: %s\n\n' "$SERVER_IP"

if [ ! -f "$CERT_PATH" ]; then
    printf '缺少根证书: %s\n' "$CERT_PATH" >&2
    exit 1
fi

if ! /usr/bin/openssl x509 -in "$CERT_PATH" -noout -checkend 0 >/dev/null 2>&1; then
    printf '根证书无效或已过期。\n' >&2
    exit 1
fi

printf '接下来需要管理员权限来修改 /etc/hosts 并安装系统根证书。\n'
/usr/bin/sudo -v

timestamp=$(date '+%Y%m%d-%H%M%S')
hosts_backup="${HOSTS_PATH}.codexmanager-backup.${timestamp}"
/usr/bin/sudo /bin/cp -p "$HOSTS_PATH" "$hosts_backup"

HOSTS_TEMP=$(mktemp "${TMPDIR:-/tmp}/codexmanager-hosts.XXXXXX")
/usr/bin/awk -v target="$SERVER_HOST" '
    /^[[:space:]]*#/ { print; next }
    {
        found = 0
        for (i = 2; i <= NF; i++) {
            if ($i == target) {
                found = 1
                break
            }
        }
        if (!found) print
    }
' "$HOSTS_PATH" > "$HOSTS_TEMP"
printf '%s %s\n' "$SERVER_IP" "$SERVER_HOST" >> "$HOSTS_TEMP"
/usr/bin/sudo /bin/cp "$HOSTS_TEMP" "$HOSTS_PATH"
/usr/bin/sudo /bin/chmod 644 "$HOSTS_PATH"
rm -f "$HOSTS_TEMP"
HOSTS_TEMP=""

/usr/bin/sudo /usr/bin/security add-trusted-cert \
    -d \
    -r trustRoot \
    -k /Library/Keychains/System.keychain \
    "$CERT_PATH"

/usr/bin/dscacheutil -flushcache
/usr/bin/killall -HUP mDNSResponder 2>/dev/null || true

resolved_ip=$(/usr/bin/dscacheutil -q host -a name "$SERVER_HOST" | /usr/bin/awk '/^ip_address:/ { print $2; exit }')
if [ "$resolved_ip" != "$SERVER_IP" ]; then
    printf 'hosts 验证失败，实际解析为: %s\n' "${resolved_ip:-<空>}" >&2
    exit 1
fi

http_status=$(/usr/bin/curl \
    --silent \
    --show-error \
    --connect-timeout 8 \
    --output /dev/null \
    --write-out '%{http_code}' \
    "https://${SERVER_HOST}/__auth_status")
if [ "$http_status" != "200" ]; then
    printf 'HTTPS 验证失败，状态码: %s\n' "$http_status" >&2
    exit 1
fi

printf '\n安装完成。\n'
printf 'hosts: %s -> %s\n' "$SERVER_HOST" "$SERVER_IP"
printf 'HTTPS: 证书可信，服务返回 200\n'
printf 'hosts 备份: %s\n' "$hosts_backup"
printf '\n下一步双击 CodexKeyTool.command 输入该电脑的平台 Key。\n'
printf '按回车键关闭窗口。\n'
read -r _ || true
