#!/bin/bash

set -euo pipefail

CODEX_DIR="${HOME}/.codex"
AUTH_PATH="${CODEX_DIR}/auth.json"
CONFIG_PATH="${CODEX_DIR}/config.toml"
BACKUP_ROOT="${CODEX_DIR}/backups/codex-key-tool"
CODEXMANAGER_BASE_URL="https://codexmanager.tools.home.arpa/v1"
AUTH_TEMP=""
CONFIG_TEMP=""
BACKUP_DIR=""
WRITE_STARTED=0
WRITE_COMPLETED=0

cleanup() {
    status=$?

    if [ -n "$AUTH_TEMP" ] && [ -e "$AUTH_TEMP" ]; then
        rm -f "$AUTH_TEMP"
    fi
    if [ -n "$CONFIG_TEMP" ] && [ -e "$CONFIG_TEMP" ]; then
        rm -f "$CONFIG_TEMP"
    fi

    if [ "$status" -ne 0 ] && [ "$WRITE_STARTED" -eq 1 ] && [ "$WRITE_COMPLETED" -eq 0 ] && [ -n "$BACKUP_DIR" ]; then
        printf '\n写入失败，正在恢复备份……\n' >&2
        if [ -f "$BACKUP_DIR/auth.json" ]; then
            cp -p "$BACKUP_DIR/auth.json" "$AUTH_PATH"
        elif [ -f "$BACKUP_DIR/auth.json.absent" ]; then
            rm -f "$AUTH_PATH"
        fi

        if [ -f "$BACKUP_DIR/config.toml" ]; then
            cp -p "$BACKUP_DIR/config.toml" "$CONFIG_PATH"
        elif [ -f "$BACKUP_DIR/config.toml.absent" ]; then
            rm -f "$CONFIG_PATH"
        fi
    fi

    if [ "$status" -ne 0 ]; then
        printf '\n操作失败。按回车键关闭窗口。\n' >&2
        read -r _ || true
    fi
    exit "$status"
}
trap cleanup EXIT HUP INT TERM

normalize_base_url() {
    value=$1

    case "$value" in
        http://*|https://*) ;;
        *)
            printf 'CodexManager 地址必须以 http:// 或 https:// 开头。\n' >&2
            return 1
            ;;
    esac

    if [[ "$value" =~ [[:space:][:cntrl:]] ]] || [[ "$value" == *\"* ]] || [[ "$value" == *\\* ]]; then
        printf 'CodexManager 地址不能包含空白、控制字符、双引号或反斜杠。\n' >&2
        return 1
    fi

    while [ "${value%/}" != "$value" ]; do
        value=${value%/}
    done
    case "$value" in
        */v1) ;;
        *) value="${value}/v1" ;;
    esac
    printf '%s' "$value"
}

build_config() {
    source_path=$1
    output_path=$2
    base_url=$3

    awk -v base_url="$base_url" '
        function emit_provider_missing() {
            if (!name_seen) print "name = \"CodexManager\""
            if (!base_seen) print "base_url = \"" base_url "\""
            if (!wire_seen) print "wire_api = \"responses\""
            if (!ws_seen) print "supports_websockets = true"
        }
        function emit_root_if_missing() {
            if (!root_seen && !root_emitted) {
                print "model_provider = \"cm\""
                root_emitted = 1
            }
        }
        BEGIN {
            before_first_section = 1
            in_provider = 0
            provider_seen = 0
        }
        /^[[:space:]]*\[/ {
            emit_root_if_missing()
            before_first_section = 0
            if (in_provider) emit_provider_missing()
            in_provider = ($0 ~ /^[[:space:]]*\[[[:space:]]*model_providers\.cm[[:space:]]*\][[:space:]]*(#.*)?$/)
            if (in_provider) provider_seen = 1
            print
            next
        }
        before_first_section && /^[[:space:]]*model_provider[[:space:]]*=/ {
            print "model_provider = \"cm\""
            root_seen = 1
            next
        }
        in_provider && /^[[:space:]]*name[[:space:]]*=/ {
            print "name = \"CodexManager\""
            name_seen = 1
            next
        }
        in_provider && /^[[:space:]]*base_url[[:space:]]*=/ {
            print "base_url = \"" base_url "\""
            base_seen = 1
            next
        }
        in_provider && /^[[:space:]]*wire_api[[:space:]]*=/ {
            print "wire_api = \"responses\""
            wire_seen = 1
            next
        }
        in_provider && /^[[:space:]]*supports_websockets[[:space:]]*=/ {
            print "supports_websockets = true"
            ws_seen = 1
            next
        }
        { print }
        END {
            emit_root_if_missing()
            if (in_provider) emit_provider_missing()
            if (!provider_seen) {
                print ""
                print "[model_providers.cm]"
                print "name = \"CodexManager\""
                print "base_url = \"" base_url "\""
                print "wire_api = \"responses\""
                print "supports_websockets = true"
            }
        }
    ' "$source_path" > "$output_path"
}

printf '\nCodexManager Key Tool（macOS）\n'
printf '只修改当前用户的 %s 和 %s。\n\n' "$AUTH_PATH" "$CONFIG_PATH"

base_url=$(normalize_base_url "$CODEXMANAGER_BASE_URL")
printf 'CodexManager 地址: %s\n' "$base_url"

printf '平台 Key（输入内容不会显示）: '
IFS= read -r -s api_key
printf '\n'
if [ -z "$api_key" ]; then
    printf '平台 Key 不能为空。\n' >&2
    exit 1
fi
if [[ "$api_key" =~ [[:space:][:cntrl:]] ]]; then
    printf '平台 Key 不能包含空白或控制字符。\n' >&2
    exit 1
fi
if [ "${#api_key}" -gt 512 ]; then
    printf '平台 Key 不能超过 512 个字符。\n' >&2
    exit 1
fi

mkdir -p "$CODEX_DIR" "$BACKUP_ROOT"
chmod 700 "$CODEX_DIR" "$BACKUP_ROOT" 2>/dev/null || true

AUTH_TEMP=$(mktemp "${CODEX_DIR}/.auth.json.codex-key-tool.XXXXXX")
CONFIG_TEMP=$(mktemp "${CODEX_DIR}/.config.toml.codex-key-tool.XXXXXX")
chmod 600 "$AUTH_TEMP" "$CONFIG_TEMP"

escaped_key=${api_key//\\/\\\\}
escaped_key=${escaped_key//\"/\\\"}
printf '{\n  "OPENAI_API_KEY": "%s",\n  "auth_mode": "apikey"\n}\n' "$escaped_key" > "$AUTH_TEMP"

if [ -f "$CONFIG_PATH" ]; then
    build_config "$CONFIG_PATH" "$CONFIG_TEMP" "$base_url"
else
    build_config /dev/null "$CONFIG_TEMP" "$base_url"
fi

timestamp=$(date '+%Y%m%d-%H%M%S')
BACKUP_DIR="${BACKUP_ROOT}/${timestamp}-$$"
mkdir -m 700 "$BACKUP_DIR"

if [ -f "$AUTH_PATH" ]; then
    cp -p "$AUTH_PATH" "$BACKUP_DIR/auth.json"
    chmod 600 "$BACKUP_DIR/auth.json"
else
    : > "$BACKUP_DIR/auth.json.absent"
    chmod 600 "$BACKUP_DIR/auth.json.absent"
fi

if [ -f "$CONFIG_PATH" ]; then
    cp -p "$CONFIG_PATH" "$BACKUP_DIR/config.toml"
    chmod 600 "$BACKUP_DIR/config.toml"
else
    : > "$BACKUP_DIR/config.toml.absent"
    chmod 600 "$BACKUP_DIR/config.toml.absent"
fi

WRITE_STARTED=1
mv -f "$AUTH_TEMP" "$AUTH_PATH"
AUTH_TEMP=""
mv -f "$CONFIG_TEMP" "$CONFIG_PATH"
CONFIG_TEMP=""
chmod 600 "$AUTH_PATH" "$CONFIG_PATH"
WRITE_COMPLETED=1

api_key=""
escaped_key=""

printf '\n导入完成。\n'
printf 'Base URL: %s\n' "$base_url"
printf '备份目录: %s\n' "$BACKUP_DIR"
printf '需要回退时，双击同目录的 RestoreCodexBackup.command。\n'
printf '请完全退出并重新打开 Codex App；如使用 CLI，请重新启动 CLI。\n\n'
printf '按回车键关闭窗口。\n'
read -r _ || true
