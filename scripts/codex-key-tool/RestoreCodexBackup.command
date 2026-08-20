#!/bin/bash

set -euo pipefail

CODEX_DIR="${HOME}/.codex"
AUTH_PATH="${CODEX_DIR}/auth.json"
CONFIG_PATH="${CODEX_DIR}/config.toml"
BACKUP_ROOT="${CODEX_DIR}/backups/codex-key-tool"
CURRENT_TEMP=""
ROLLBACK_DIR=""
WRITE_STARTED=0
WRITE_COMPLETED=0

valid_backup_item() {
    backup_dir=$1
    item_name=$2
    backup_file="${backup_dir}/${item_name}"
    absent_marker="${backup_file}.absent"

    if [ -f "$backup_file" ] && [ ! -e "$absent_marker" ]; then
        return 0
    fi
    if [ ! -e "$backup_file" ] && [ -f "$absent_marker" ]; then
        return 0
    fi
    return 1
}

backup_current_item() {
    source_path=$1
    item_name=$2
    destination_dir=$3

    if [ -f "$source_path" ]; then
        cp -p "$source_path" "${destination_dir}/${item_name}"
        chmod 600 "${destination_dir}/${item_name}"
    elif [ ! -e "$source_path" ]; then
        : > "${destination_dir}/${item_name}.absent"
        chmod 600 "${destination_dir}/${item_name}.absent"
    else
        printf '无法备份非常规文件: %s\n' "$source_path" >&2
        return 1
    fi
}

restore_item() {
    backup_dir=$1
    item_name=$2
    destination_path=$3
    backup_file="${backup_dir}/${item_name}"
    absent_marker="${backup_file}.absent"

    if [ -f "$backup_file" ] && [ ! -e "$absent_marker" ]; then
        CURRENT_TEMP=$(mktemp "${CODEX_DIR}/.${item_name}.restore.XXXXXX")
        cp -p "$backup_file" "$CURRENT_TEMP"
        chmod 600 "$CURRENT_TEMP"
        mv -f "$CURRENT_TEMP" "$destination_path"
        CURRENT_TEMP=""
        return 0
    fi

    if [ ! -e "$backup_file" ] && [ -f "$absent_marker" ]; then
        rm -f "$destination_path"
        return 0
    fi

    printf '备份项目不完整: %s\n' "$backup_file" >&2
    return 1
}

cleanup() {
    status=$?
    trap - EXIT HUP INT TERM

    if [ -n "$CURRENT_TEMP" ] && [ -e "$CURRENT_TEMP" ]; then
        rm -f "$CURRENT_TEMP"
    fi

    if [ "$status" -ne 0 ] && [ "$WRITE_STARTED" -eq 1 ] && [ "$WRITE_COMPLETED" -eq 0 ] && [ -n "$ROLLBACK_DIR" ]; then
        printf '\n恢复失败，正在回滚到操作前状态……\n' >&2
        set +e
        restore_item "$ROLLBACK_DIR" "auth.json" "$AUTH_PATH"
        restore_item "$ROLLBACK_DIR" "config.toml" "$CONFIG_PATH"
        set -e
    fi

    if [ "$status" -ne 0 ]; then
        printf '\n操作失败。按回车键关闭窗口。\n' >&2
        read -r _ || true
    fi
    exit "$status"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' HUP TERM

printf '\nCodex 备份恢复工具（macOS）\n'
printf '备份目录: %s\n\n' "$BACKUP_ROOT"

if [ ! -d "$BACKUP_ROOT" ]; then
    printf '没有找到备份目录。\n' >&2
    exit 1
fi

BACKUP_DIRS=()
while IFS= read -r candidate; do
    if valid_backup_item "$candidate" "auth.json"; then
        BACKUP_DIRS[${#BACKUP_DIRS[@]}]="$candidate"
    fi
done < <(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d -print | sort -r)

if [ "${#BACKUP_DIRS[@]}" -eq 0 ]; then
    printf '没有找到可恢复的 auth.json 备份。\n' >&2
    exit 1
fi

printf '可用备份（不会显示任何 Key 或 Token）:\n'
for index in "${!BACKUP_DIRS[@]}"; do
    backup_dir=${BACKUP_DIRS[$index]}
    backup_name=$(basename "$backup_dir")
    if valid_backup_item "$backup_dir" "config.toml"; then
        backup_kind='auth.json + config.toml'
    else
        backup_kind='仅 auth.json'
    fi
    printf '  %d) %s  [%s]\n' "$((index + 1))" "$backup_name" "$backup_kind"
done

printf '\n选择备份编号 [1]: '
IFS= read -r selection
selection=${selection:-1}
case "$selection" in
    0|*[!0-9]*)
        printf '备份编号无效。\n' >&2
        exit 1
        ;;
esac
if [ "$selection" -gt "${#BACKUP_DIRS[@]}" ]; then
    printf '备份编号超出范围。\n' >&2
    exit 1
fi

SELECTED_BACKUP=${BACKUP_DIRS[$((selection - 1))]}
RESTORE_CONFIG=0

if valid_backup_item "$SELECTED_BACKUP" "config.toml"; then
    printf '\n恢复范围:\n'
    printf '  1) auth.json + config.toml（推荐，完整恢复登录与 Provider）\n'
    printf '  2) 仅 auth.json\n'
    printf '选择 [1]: '
    IFS= read -r scope
    scope=${scope:-1}
    case "$scope" in
        1) RESTORE_CONFIG=1 ;;
        2) RESTORE_CONFIG=0 ;;
        *)
            printf '恢复范围无效。\n' >&2
            exit 1
            ;;
    esac
fi

if [ "$RESTORE_CONFIG" -eq 1 ]; then
    restore_label='auth.json + config.toml'
else
    restore_label='仅 auth.json'
    printf '\n注意：仅恢复 auth.json 不会修改 config.toml。\n'
    printf '如果 config.toml 仍设置 model_provider = "cm"，Codex App 仍会连接 CodexManager。\n'
fi

printf '\n将从以下备份恢复 %s:\n%s\n' "$restore_label" "$SELECTED_BACKUP"
printf '恢复前会把当前 auth.json 和 config.toml 再备份一次。\n'
printf '输入 RESTORE 确认，其他输入取消: '
IFS= read -r confirmation
if [ "$confirmation" != 'RESTORE' ]; then
    printf '\n已取消，没有修改任何文件。\n'
    printf '按回车键关闭窗口。\n'
    read -r _ || true
    exit 0
fi

mkdir -p "$CODEX_DIR" "$BACKUP_ROOT"
chmod 700 "$CODEX_DIR" "$BACKUP_ROOT" 2>/dev/null || true

timestamp=$(date '+%Y%m%d-%H%M%S')
ROLLBACK_DIR="${BACKUP_ROOT}/${timestamp}-before-restore-$$"
mkdir -m 700 "$ROLLBACK_DIR"
backup_current_item "$AUTH_PATH" "auth.json" "$ROLLBACK_DIR"
backup_current_item "$CONFIG_PATH" "config.toml" "$ROLLBACK_DIR"

WRITE_STARTED=1
restore_item "$SELECTED_BACKUP" "auth.json" "$AUTH_PATH"
if [ "$RESTORE_CONFIG" -eq 1 ]; then
    restore_item "$SELECTED_BACKUP" "config.toml" "$CONFIG_PATH"
fi
chmod 600 "$AUTH_PATH" 2>/dev/null || true
if [ -f "$CONFIG_PATH" ]; then
    chmod 600 "$CONFIG_PATH" 2>/dev/null || true
fi
WRITE_COMPLETED=1

printf '\n恢复完成。\n'
printf '恢复来源: %s\n' "$SELECTED_BACKUP"
printf '操作前状态备份: %s\n' "$ROLLBACK_DIR"
printf '请完全退出并重新打开 Codex App。\n\n'
printf '按回车键关闭窗口。\n'
read -r _ || true
