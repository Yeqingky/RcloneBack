#!/usr/bin/env bash
set -euo pipefail

BACK_DIR="/opt/back"
CONFIG_FILE="$BACK_DIR/.rcloneback.conf"
EXAMPLE_FILE="$BACK_DIR/example.sh"
RAW_EXAMPLE_URL="https://raw.githubusercontent.com/Yeqingky/RcloneBack/main/templates/example.sh"
CRON_TAG_PREFIX="# RcloneBack:"
DEFAULT_TIMEZONE="Asia/Shanghai"
LOG_KEEP_DAYS=30

SELECTED_INDEX=0

info() {
  printf '%s\n' "$*"
}

fail() {
  printf '错误: %s\n' "$*" >&2
  exit 1
}

run_as_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    fail "需要 root 权限执行: $*"
  fi
}

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

install_packages() {
  [ "$#" -gt 0 ] || return 0

  if command_exists apt-get; then
    run_as_root apt-get update
    run_as_root apt-get install -y "$@"
  elif command_exists dnf; then
    run_as_root dnf install -y "$@"
  elif command_exists yum; then
    run_as_root yum install -y "$@"
  elif command_exists pacman; then
    run_as_root pacman -Sy --noconfirm "$@"
  else
    fail "未识别包管理器，请手动安装: $*"
  fi
}

install_dependencies() {
  local missing=()

  command_exists zip || missing+=("zip")
  command_exists unzip || missing+=("unzip")
  command_exists rclone || missing+=("rclone")

  if [ "${#missing[@]}" -gt 0 ]; then
    info "安装依赖: ${missing[*]}"
    install_packages "${missing[@]}"
  fi

  if ! command_exists curl && ! command_exists wget; then
    info "安装下载工具: curl"
    install_packages curl
  fi
}

ensure_back_dir() {
  run_as_root mkdir -p "$BACK_DIR"

  if [ "$(id -u)" -ne 0 ]; then
    run_as_root chown "$(id -u):$(id -g)" "$BACK_DIR"
  fi

  mkdir -p "$BACK_DIR/logs"
}

script_dir() {
  cd "$(dirname "${BASH_SOURCE[0]}")" && pwd
}

fetch_example() {
  local tmp

  [ ! -f "$EXAMPLE_FILE" ] || return 0

  info "初始化示例配置: $EXAMPLE_FILE"
  tmp="$(mktemp)"

  if command_exists curl; then
    if ! curl -fsSL "$RAW_EXAMPLE_URL" -o "$tmp"; then
      rm -f "$tmp"
      tmp=""
    fi
  elif command_exists wget; then
    if ! wget -qO "$tmp" "$RAW_EXAMPLE_URL"; then
      rm -f "$tmp"
      tmp=""
    fi
  else
    rm -f "$tmp"
    tmp=""
  fi

  if [ -z "${tmp:-}" ]; then
    local local_example
    local_example="$(script_dir)/templates/example.sh"
    [ -f "$local_example" ] || fail "无法从 GitHub 拉取 example.sh，且本地模板不存在"
    cp "$local_example" "$EXAMPLE_FILE"
  else
    mv "$tmp" "$EXAMPLE_FILE"
  fi

  chmod +x "$EXAMPLE_FILE"
}

timezone_source() {
  if command_exists timedatectl; then
    timedatectl list-timezones 2>/dev/null && return 0
  fi

  [ -d /usr/share/zoneinfo ] || return 1

  find /usr/share/zoneinfo \
    -type f \
    ! -path '*/posix/*' \
    ! -path '*/right/*' \
    ! -path '*/Etc/*' \
    ! -name '*.tab' \
    ! -name '*.zi' \
    ! -name 'leapseconds' \
    ! -name 'localtime' \
    -printf '%P\n' 2>/dev/null | sort
}

format_utc_offset() {
  local raw="$1"
  local sign="${raw:0:1}"
  local hour="${raw:1:2}"
  local minute="${raw:4:2}"
  printf 'UTC%s%s:%s' "$sign" "$hour" "$minute"
}

print_timezone_list() {
  local tmp
  local offset zone
  tmp="$(mktemp)"

  while IFS= read -r zone; do
    [ -n "$zone" ] || continue
    offset="$(TZ="$zone" date '+%:z' 2>/dev/null || true)"
    [ -n "$offset" ] || continue
    printf '%s\t%s\n' "$(format_utc_offset "$offset")" "$zone"
  done < <(timezone_source) | sort -u > "$tmp"

  awk -F '\t' '
    {
      if ($1 != current) {
        if (current != "") {
          print current "  " zones
        }
        current = $1
        zones = $2
      } else {
        zones = zones " / " $2
      }
    }
    END {
      if (current != "") {
        print current "  " zones
      }
    }
  ' "$tmp"

  rm -f "$tmp"
}

valid_timezone() {
  local timezone="$1"

  [[ "$timezone" != /* ]] || return 1
  [[ "$timezone" != *..* ]] || return 1
  [ -f "/usr/share/zoneinfo/$timezone" ] || return 1
}

write_timezone_config() {
  local timezone="$1"
  local tmp

  tmp="$(mktemp)"
  printf 'RCLONEBACK_TIMEZONE="%s"\n' "$timezone" > "$tmp"
  mv "$tmp" "$CONFIG_FILE"
}

init_timezone() {
  local timezone

  [ ! -f "$CONFIG_FILE" ] || return 0

  info "初始化全局时区配置。可用时区如下，同一 UTC 偏移已合并显示。"
  print_timezone_list
  printf '\n请输入 IANA 时区，默认 %s: ' "$DEFAULT_TIMEZONE"

  while IFS= read -r timezone; do
    timezone="${timezone:-$DEFAULT_TIMEZONE}"
    if valid_timezone "$timezone"; then
      write_timezone_config "$timezone"
      info "已保存时区: $timezone"
      return 0
    fi

    printf '时区无效，请重新输入 IANA 时区，默认 %s: ' "$DEFAULT_TIMEZONE"
  done
}

ensure_initialized() {
  install_dependencies
  ensure_back_dir
  fetch_example
  init_timezone
}

read_script_var() {
  local file="$1"
  local var="$2"
  local line value

  line="$(grep -m 1 -E "^[[:space:]]*${var}[[:space:]]*=" "$file" 2>/dev/null || true)"
  [ -n "$line" ] || return 0

  value="${line#*=}"
  value="${value%%#*}"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"

  if [[ "$value" == \"*\" ]]; then
    value="${value#\"}"
    value="${value%\"}"
  elif [[ "$value" == \'*\' ]]; then
    value="${value#\'}"
    value="${value%\'}"
  fi

  printf '%s' "$value"
}

task_files() {
  find "$BACK_DIR" \
    -maxdepth 1 \
    -type f \
    -name '*.sh' \
    ! -name 'example.sh' \
    ! -name '.*' \
    -print 2>/dev/null | sort
}

task_basename() {
  basename "$1"
}

task_name() {
  local file="$1"
  local name

  name="$(read_script_var "$file" BACKUP_NAME)"
  [ -n "$name" ] || name="${file##*/}"
  printf '%s' "$name"
}

task_source_dir() {
  local file="$1"
  local source_dir

  source_dir="$(read_script_var "$file" SOURCE_DIR)"
  [ -n "$source_dir" ] || source_dir="-"
  printf '%s' "$source_dir"
}

cron_contents() {
  crontab -l 2>/dev/null || true
}

cron_tag_for_file() {
  printf '%s %s' "$CRON_TAG_PREFIX" "$(task_basename "$1")"
}

is_task_added() {
  local file="$1"
  local tag

  tag="$(cron_tag_for_file "$file")"
  cron_contents | grep -Fxq "$tag"
}

cron_expr_for_file() {
  local file="$1"
  local tag

  tag="$(cron_tag_for_file "$file")"
  cron_contents | awk -v tag="$tag" '
    $0 == tag {
      if (getline line > 0) {
        split(line, parts, " ")
        print parts[1] " " parts[2] " " parts[3] " " parts[4] " " parts[5]
      }
    }
  '
}

select_from_array() {
  local prompt="$1"
  local array_name="$2"
  local -n items="$array_name"
  local selected=0
  local key rest

  [ "${#items[@]}" -gt 0 ] || return 1

  tput civis 2>/dev/null || true
  while true; do
    clear
    printf '%s\n\n' "$prompt"

    for i in "${!items[@]}"; do
      if [ "$i" -eq "$selected" ]; then
        printf '> %s\n' "${items[$i]}"
      else
        printf '  %s\n' "${items[$i]}"
      fi
    done

    IFS= read -rsn1 key || true
    if [ "$key" = $'\x1b' ]; then
      IFS= read -rsn2 rest || true
      case "$rest" in
        '[A') selected=$((selected > 0 ? selected - 1 : ${#items[@]} - 1)) ;;
        '[B') selected=$((selected < ${#items[@]} - 1 ? selected + 1 : 0)) ;;
      esac
    elif [ -z "$key" ]; then
      SELECTED_INDEX="$selected"
      tput cnorm 2>/dev/null || true
      return 0
    elif [ "$key" = "q" ] || [ "$key" = "Q" ]; then
      tput cnorm 2>/dev/null || true
      return 1
    fi
  done
}

collect_task_options() {
  local mode="$1"
  local file base status sort_status display
  local rows=()
  local row

  TASK_OPTION_LABELS=()
  TASK_OPTION_FILES=()

  mapfile -t rows < <(
    while IFS= read -r file; do
      [ -n "$file" ] || continue
      base="$(task_basename "$file")"

      if is_task_added "$file"; then
        status="已添加"
        sort_status=0
      else
        status="未添加"
        sort_status=1
      fi

      case "$mode" in
        added)
          [ "$status" = "已添加" ] || continue
          display="$(printf '%s\t%s\t%s\t%s' "$(task_name "$file")" "$base" "$(cron_expr_for_file "$file")" "$(task_source_dir "$file")")"
          ;;
        unadded)
          [ "$status" = "未添加" ] || continue
          display="$(printf '%s\t%s\t%s' "$(task_name "$file")" "$base" "$(task_source_dir "$file")")"
          ;;
        all)
          display="$(printf '%s\t%s\t%s\t%s' "$status" "$(task_name "$file")" "$base" "$(task_source_dir "$file")")"
          ;;
        open)
          display="$(printf '%s\t%s\t%s' "$(task_name "$file")" "$base" "$(task_source_dir "$file")")"
          ;;
        *)
          fail "未知任务列表模式: $mode"
          ;;
      esac

      printf '%s\t%s\t%s\t%s\n' "$sort_status" "$base" "$file" "$display"
    done < <(task_files) | sort -t $'\t' -k1,1n -k2,2
  )

  for row in "${rows[@]}"; do
    IFS=$'\t' read -r _ _ file display <<< "$row"
    TASK_OPTION_FILES+=("$file")
    TASK_OPTION_LABELS+=("$display")
  done
}

show_task_list() {
  local file base status sort_status
  local rows=()
  local row

  printf '%s\t%s\t%s\t%s\n' "状态" "任务名" "脚本文件" "备份目录"
  mapfile -t rows < <(
    while IFS= read -r file; do
      [ -n "$file" ] || continue
      base="$(task_basename "$file")"
      if is_task_added "$file"; then
        status="已添加"
        sort_status=0
      else
        status="未添加"
        sort_status=1
      fi

      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$sort_status" "$base" "$status" "$(task_name "$file")" "$base" "$(task_source_dir "$file")"
    done < <(task_files) | sort -t $'\t' -k1,1n -k2,2
  )

  for row in "${rows[@]}"; do
    printf '%s\n' "${row#*$'\t'*$'\t'}"
  done
}

validate_cron_expr() {
  [[ "$1" =~ ^([^[:space:]]+[[:space:]]+){4}[^[:space:]]+$ ]]
}

add_cron_task() {
  local file="$1"
  local cron_expr="$2"
  local tag log_base command
  local tmp

  tag="$(cron_tag_for_file "$file")"
  log_base="$(basename "$file" .sh)"
  command="/bin/bash '$file' >> '$BACK_DIR/logs/${log_base}_'\$(date +\\%Y_\\%m_\\%d)'.log' 2>&1; find '$BACK_DIR/logs' -type f -name '${log_base}_*.log' -mtime +$LOG_KEEP_DAYS -delete"
  tmp="$(mktemp)"

  cron_contents > "$tmp"
  {
    printf '%s\n' "$tag"
    printf '%s %s\n' "$cron_expr" "$command"
  } >> "$tmp"

  crontab "$tmp"
  rm -f "$tmp"
}

add_task() {
  local file cron_expr
  local schedule_labels=(
    "24小时一次，24:00（默认）"
    "12小时一次，12:00 / 24:00"
    "3天一次，24:00"
    "7天一次，24:00"
    "自定义 cron"
  )
  local schedule_values=(
    "0 0 * * *"
    "0 0,12 * * *"
    "0 0 */3 * *"
    "0 0 */7 * *"
    "__custom__"
  )

  collect_task_options unadded
  if [ "${#TASK_OPTION_FILES[@]}" -eq 0 ]; then
    info "没有可添加的任务脚本。请先在 $BACK_DIR 中创建 .sh 脚本。"
    return 0
  fi

  select_from_array "选择要添加到计划任务的脚本（上下键选择，Enter 确认，q 返回）" TASK_OPTION_LABELS || return 0
  file="${TASK_OPTION_FILES[$SELECTED_INDEX]}"

  select_from_array "选择执行频率（上下键选择，Enter 确认，q 返回）" schedule_labels || return 0
  cron_expr="${schedule_values[$SELECTED_INDEX]}"

  if [ "$cron_expr" = "__custom__" ]; then
    printf '请输入自定义 cron 表达式（5 段，例如 0 3 * * *）: '
    IFS= read -r cron_expr
    validate_cron_expr "$cron_expr" || fail "cron 表达式格式无效"
  fi

  add_cron_task "$file" "$cron_expr"
  info "已添加任务: $(task_name "$file") -> $cron_expr"
}

remove_cron_task() {
  local file="$1"
  local tag
  local tmp

  tag="$(cron_tag_for_file "$file")"
  tmp="$(mktemp)"

  cron_contents | awk -v tag="$tag" '
    $0 == tag {
      skip = 1
      next
    }
    skip == 1 {
      skip = 0
      next
    }
    {
      print
    }
  ' > "$tmp"

  crontab "$tmp"
  rm -f "$tmp"
}

delete_task() {
  local file

  collect_task_options added
  if [ "${#TASK_OPTION_FILES[@]}" -eq 0 ]; then
    info "没有可删除的计划任务。"
    return 0
  fi

  select_from_array "选择要从 crontab 删除的任务（只删除计划任务，不删除脚本文件）" TASK_OPTION_LABELS || return 0
  file="${TASK_OPTION_FILES[$SELECTED_INDEX]}"

  remove_cron_task "$file"
  info "已删除计划任务: $(task_name "$file")"
}

open_task_config() {
  local file editor

  collect_task_options open
  if [ "${#TASK_OPTION_FILES[@]}" -eq 0 ]; then
    info "没有可打开的任务脚本。请先复制并修改 $EXAMPLE_FILE。"
    return 0
  fi

  select_from_array "选择要打开的任务配置（上下键选择，Enter 确认，q 返回）" TASK_OPTION_LABELS || return 0
  file="${TASK_OPTION_FILES[$SELECTED_INDEX]}"
  editor="${EDITOR:-vi}"

  "$editor" "$file"
}

main_menu() {
  local menu_items=(
    "1. 打开任务配置"
    "2. 删除任务"
    "3. 添加任务"
    "4. 查看任务列表"
    "0. 退出"
  )

  while true; do
    select_from_array "RcloneBack 管理菜单" menu_items || return 0
    case "$SELECTED_INDEX" in
      0) open_task_config ;;
      1) delete_task ;;
      2) add_task ;;
      3) clear; show_task_list; printf '\n按 Enter 返回菜单...'; IFS= read -r _ ;;
      4) return 0 ;;
    esac
  done
}

main() {
  ensure_initialized
  main_menu
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
