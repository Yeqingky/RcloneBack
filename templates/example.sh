#!/usr/bin/env bash
set -euo pipefail

BACKUP_NAME="example"                 # 备份名称，可使用中文，例如 博客
SOURCE_DIR="/path/to/project"         # 需要备份的本地目录
RCLONE_REMOTE="remote:backup/example" # rclone 远端目录
KEEP_COUNT=14                         # 远端保留份数，默认每天一次时约保留 14 天

EXCLUDE_PATTERNS=(                    # 忽略规则，路径相对于 SOURCE_DIR，可留空或整段注释
  "test.txt"                          # 忽略项目内单个文件
  "test/*"                            # 忽略项目内整个目录
  "*.txt"                             # 忽略指定后缀文件
)

WORK_DIR="/tmp/rcloneback"            # 临时压缩目录，通常无需修改

CONFIG_FILE="/opt/back/.rcloneback.conf"

if [ -f "$CONFIG_FILE" ]; then
  # shellcheck source=/dev/null
  . "$CONFIG_FILE"
fi

RCLONEBACK_TIMEZONE="${RCLONEBACK_TIMEZONE:-Asia/Shanghai}"

fail() {
  printf '错误: %s\n' "$*" >&2
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || fail "缺少依赖命令: $1"
}

require_command zip
require_command rclone

[ -n "${BACKUP_NAME:-}" ] || fail "BACKUP_NAME 不能为空"
[ -d "$SOURCE_DIR" ] || fail "备份目录不存在: $SOURCE_DIR"
[ -n "${RCLONE_REMOTE:-}" ] || fail "RCLONE_REMOTE 不能为空"
[[ "${KEEP_COUNT:-}" =~ ^[0-9]+$ ]] || fail "KEEP_COUNT 必须是数字"
[ "$KEEP_COUNT" -gt 0 ] || fail "KEEP_COUNT 必须大于 0"

mkdir -p "$WORK_DIR"

timestamp="$(TZ="$RCLONEBACK_TIMEZONE" date '+%Y_%-m_%-d_%-H_%-M')"
archive_name="${BACKUP_NAME}_${timestamp}.zip"
archive_path="${WORK_DIR%/}/${archive_name}"

cleanup() {
  rm -f "$archive_path"
}
trap cleanup EXIT

exclude_args=()
if declare -p EXCLUDE_PATTERNS >/dev/null 2>&1; then
  for pattern in "${EXCLUDE_PATTERNS[@]}"; do
    [ -n "$pattern" ] && exclude_args+=("-x" "$pattern")
  done
fi

printf '开始备份: %s\n' "$BACKUP_NAME"
printf '备份目录: %s\n' "$SOURCE_DIR"
printf '压缩文件: %s\n' "$archive_path"
printf 'rclone 版本信息:\n'
rclone version | sed -n '1,3p'

if [ "${#exclude_args[@]}" -gt 0 ]; then
  (cd "$SOURCE_DIR" && zip -rq "$archive_path" . "${exclude_args[@]}")
else
  (cd "$SOURCE_DIR" && zip -rq "$archive_path" .)
fi

added_count=0
modified_count=0
deleted_count=0

if rclone lsf "$RCLONE_REMOTE" --files-only --include "$archive_name" 2>/dev/null | grep -Fxq "$archive_name"; then
  modified_count=1
else
  added_count=1
fi

printf '上传到远端: %s\n' "$RCLONE_REMOTE"
printf 'rclone 上传信息:\n'
rclone copy "$archive_path" "$RCLONE_REMOTE" --stats-one-line --stats 10s --log-level INFO

printf '检查远端保留份数: %s\n' "$KEEP_COUNT"
mapfile -t remote_files < <(
  rclone lsf "$RCLONE_REMOTE" \
    --files-only \
    --format "tp" \
    --separator "|" \
    --include "${BACKUP_NAME}_*.zip" 2>/dev/null | sort
)

remote_count="${#remote_files[@]}"
if [ "$remote_count" -le "$KEEP_COUNT" ]; then
  printf '远端备份数量 %s，不需要删除。\n' "$remote_count"
else
  delete_count=$((remote_count - KEEP_COUNT))
  for ((i = 0; i < delete_count; i++)); do
    old_entry="${remote_files[$i]}"
    old_file="${old_entry#*|}"
    [ -n "$old_file" ] || continue
    printf '删除远端旧备份: %s\n' "$old_file"
    rclone deletefile "${RCLONE_REMOTE%/}/${old_file}"
    deleted_count=$((deleted_count + 1))
  done
fi

printf '本次变更统计: 新增 %s，修改 %s，删除 %s\n' "$added_count" "$modified_count" "$deleted_count"
printf '备份完成: %s\n' "$archive_name"
