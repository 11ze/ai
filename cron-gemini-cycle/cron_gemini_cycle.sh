#!/usr/bin/env bash
# [请勿删除此注释]
# 本脚本通过 macOS launchd（Aqua 会话）触发，不能改回 cron：
# 1. agy 复用 Antigravity App 写入钥匙串的登录态，cron 后台会话无权读取 Keychain。
# 2. launchd 下 /bin/bash 无权读取 iCloud Drive，因此运行副本部署在 ~/.local/bin/cron_gemini_cycle.sh。
# 每次修改本脚本（含 schedules 时间点）后，必须执行：
#   bash "<仓库>/scripts/cron_gemini_cycle.sh" --install
# 以同步运行副本并重新生成/重载 LaunchAgent（~/Library/LaunchAgents/local.cron-gemini-cycle.plist）。
set -u

schedules=(
    "01:20" "06:30" "11:31" "16:32" "20:19"
)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_PATH="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
LOG_PATH="${GEMINI_LOG_PATH:-$HOME/Library/Logs/cron_gemini_cycle.log}"
LAUNCHD_LABEL="${GEMINI_LAUNCHD_LABEL:-local.cron-gemini-cycle}"
INSTALL_BIN_PATH="${GEMINI_INSTALL_BIN_PATH:-$HOME/.local/bin/cron_gemini_cycle.sh}"
LAUNCHD_PLIST_PATH="${GEMINI_LAUNCHD_PLIST_PATH:-$HOME/Library/LaunchAgents/${LAUNCHD_LABEL}.plist}"
LAUNCHCTL_BIN="${GEMINI_LAUNCHCTL_BIN:-launchctl}"
LAUNCHD_DOMAIN="${GEMINI_LAUNCHD_DOMAIN:-gui/$(id -u)}"
LAUNCHD_PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
AGY_BIN="${GEMINI_AGY_BIN:-}"
MODEL="${GEMINI_MODEL:-gemini-4-hydrogen-low}"
EFFORT="${GEMINI_EFFORT:-low}"
PROMPT="${GEMINI_PROMPT:-ping}"
MAX_RETRIES="${GEMINI_MAX_RETRIES:-1}"
RETRY_INTERVAL="${GEMINI_RETRY_INTERVAL:-5}"
PRINT_TIMEOUT="${GEMINI_PRINT_TIMEOUT:-60}"
SKIP_ACTIVE_WINDOW="${GEMINI_SKIP_ACTIVE_WINDOW:-true}"
NOW_EPOCH="${GEMINI_NOW_EPOCH:-}"

log_line() {
    local log_path="$1" message="$2"
    printf '%s %s\n' "$(date "+%Y-%m-%d %H:%M:%S")" "$message" >> "$log_path"
}

fail_log() {
    local log_path="$1" message="$2"
    log_line "$log_path" "ERROR: $message"
    log_line "$log_path" "----------"
    return 1
}

rotate_log() {
    local log_path="$1"
    [[ -f "$log_path" ]] || return 0
    local tmp_log
    tmp_log="$(mktemp "${log_path}.tmp.XXXXXX")" || return 1
    if tail -n 30 "$log_path" > "$tmp_log" && mv "$tmp_log" "$log_path"; then
        return 0
    fi
    rm -f "$tmp_log"
    return 1
}

to_single_line() {
    tr '\r\n' '  ' | sed -E 's/[[:space:]]+$//'
}

xml_escape() {
    printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

extract_json_string() {
    local file="$1" expr="$2"
    jq -r "if (${expr} | type == \"string\") then ${expr} else \"\" end" "$file" 2>/dev/null || true
}

to_abs_path() {
    local target="$1" dir base abs_dir
    if [[ "$target" == /* ]]; then
        printf '%s' "$target"
        return 0
    fi
    dir="$(dirname -- "$target")"
    base="$(basename -- "$target")"
    abs_dir="$(CDPATH="" cd -- "$dir" >/dev/null 2>&1 && pwd)" || return 1
    if [[ "$abs_dir" == "/" ]]; then
        printf '/%s' "$base"
        return 0
    fi
    printf '%s/%s' "$abs_dir" "$base"
}

lookup_in_path() {
    local name="$1" found
    found="$(type -P -- "$name" 2>/dev/null || true)"
    [[ -n "$found" && -f "$found" && -x "$found" ]] || return 1
    to_abs_path "$found"
}

resolve_agy_bin() {
    local explicit_bin="$1" home_dir="$2"
    local candidates candidate

    if [[ -n "$explicit_bin" ]]; then
        if [[ "$explicit_bin" == */* ]]; then
            [[ -f "$explicit_bin" && -x "$explicit_bin" ]] || return 1
            to_abs_path "$explicit_bin"
            return $?
        fi
        lookup_in_path "$explicit_bin"
        return $?
    fi

    if lookup_in_path "agy"; then
        return 0
    fi

    candidates=("/opt/homebrew/bin/agy" "/usr/local/bin/agy")
    if [[ -n "$home_dir" ]]; then
        candidates+=("${home_dir}/.local/bin/agy")
    fi
    for candidate in "${candidates[@]}"; do
        if [[ -f "$candidate" && -x "$candidate" ]]; then
            to_abs_path "$candidate"
            return $?
        fi
    done

    return 1
}

render_launchd_plist() {
    local label="$1" bin_path="$2" log_path="$3" agy_bin="$4" launchd_path="$5"
    local esc_label esc_bin esc_log esc_agy esc_path slot hh mm
    esc_label="$(xml_escape "$label")"
    esc_bin="$(xml_escape "$bin_path")"
    esc_log="$(xml_escape "$log_path")"
    esc_agy="$(xml_escape "$agy_bin")"
    esc_path="$(xml_escape "$launchd_path")"

    cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>${esc_label}</string>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/bash</string>
		<string>${esc_bin}</string>
	</array>
	<key>EnvironmentVariables</key>
	<dict>
		<key>GEMINI_AGY_BIN</key>
		<string>${esc_agy}</string>
		<key>GEMINI_LOG_PATH</key>
		<string>${esc_log}</string>
		<key>PATH</key>
		<string>${esc_path}</string>
	</dict>
	<key>StartCalendarInterval</key>
	<array>
EOF
    for slot in "${schedules[@]}"; do
        hh="${slot%%:*}"
        mm="${slot##*:}"
        cat <<EOF
		<dict>
			<key>Hour</key>
			<integer>$((10#$hh))</integer>
			<key>Minute</key>
			<integer>$((10#$mm))</integer>
		</dict>
EOF
    done
    cat <<EOF
	</array>
	<key>StandardOutPath</key>
	<string>/dev/null</string>
	<key>StandardErrorPath</key>
	<string>/dev/null</string>
</dict>
</plist>
EOF
}

sync_installed_script() {
    local script_path="$1" bin_path="$2"
    local changed=false

    if [[ -L "$bin_path" ]]; then
        rm -f "$bin_path" || return 1
        changed=true
    fi

    if [[ ! -f "$bin_path" ]] || { [[ ! "$script_path" -ef "$bin_path" ]] && ! cmp -s "$script_path" "$bin_path"; }; then
        mkdir -p "$(dirname "$bin_path")" || return 1
        cp -f "$script_path" "$bin_path" || return 1
        changed=true
    fi

    if [[ ! -x "$bin_path" ]]; then
        chmod +x "$bin_path" || return 1
        changed=true
    fi

    printf '%s' "$changed"
}

sync_launchd_plist() {
    local label="$1" bin_path="$2" log_path="$3" agy_bin="$4" launchd_path="$5" plist_path="$6"
    local tmp_plist

    mkdir -p "$(dirname "$plist_path")" || return 1
    tmp_plist="$(mktemp "${plist_path}.tmp.XXXXXX")" || return 1
    if ! render_launchd_plist "$label" "$bin_path" "$log_path" "$agy_bin" "$launchd_path" > "$tmp_plist"; then
        rm -f "$tmp_plist"
        return 1
    fi

    if command -v plutil >/dev/null 2>&1 && ! plutil -lint "$tmp_plist" >/dev/null; then
        rm -f "$tmp_plist"
        return 1
    fi

    if [[ ! -L "$plist_path" && -f "$plist_path" ]] && cmp -s "$tmp_plist" "$plist_path"; then
        rm -f "$tmp_plist"
        printf 'false'
        return 0
    fi

    if ! mv -f "$tmp_plist" "$plist_path"; then
        rm -f "$tmp_plist"
        return 1
    fi

    printf 'true'
}

install_launchd() {
    local label="$1" bin_path="$2" log_path="$3" agy_bin="$4" launchd_path="$5"
    local plist_path="$6" script_path="$7" domain="$8" launchctl_bin="$9"
    local script_changed plist_changed reload_needed=false

    script_changed="$(sync_installed_script "$script_path" "$bin_path")" || return 1
    plist_changed="$(sync_launchd_plist "$label" "$bin_path" "$log_path" "$agy_bin" "$launchd_path" "$plist_path")" || return 1

    if [[ "$plist_changed" == true ]] || ! "$launchctl_bin" print "${domain}/${label}" >/dev/null 2>&1; then
        reload_needed=true
        "$launchctl_bin" bootout "${domain}/${label}" >/dev/null 2>&1 || true
        if ! "$launchctl_bin" bootstrap "$domain" "$plist_path"; then
            echo "Error: failed to bootstrap launchd agent: ${plist_path}" >&2
            return 1
        fi
    fi

    if [[ "$script_changed" == false && "$plist_changed" == false && "$reload_needed" == false ]]; then
        echo "Up to date: $label"
        return 0
    fi

    echo "Updated:"
    echo "  script: $bin_path (changed=$script_changed)"
    echo "  plist:  $plist_path (changed=$plist_changed)"
    echo "  reload: $reload_needed"
    echo "  log:    $log_path"
    return 0
}

uninstall_launchd() {
    local bin_path="$1" plist_path="$2" label="$3" domain="$4" launchctl_bin="$5"
    "$launchctl_bin" bootout "${domain}/${label}" >/dev/null 2>&1 || true
    rm -f "$plist_path" "$bin_path" || return 1
    echo "Uninstalled: $label"
    return 0
}

show_log() {
    local target_log="$1"
    if [[ ! -f "$target_log" ]]; then
        echo "Log file not found: $target_log" >&2
        return 1
    fi
    cat "$target_log"
}

warn_usage_failed() {
    local log_path="$1"
    log_line "$log_path" "WARN: usage pre-check failed, continuing with ping"
    return 1
}

check_active_window() {
    local agy_bin="$1" now_epoch="$2" log_path="$3"
    local usage_out usage_rc reset_time reset_epoch

    usage_out="$(mktemp)"
    usage_rc=0
    "$agy_bin" --no-server usage --json >"$usage_out" 2>/dev/null || usage_rc=$?

    if [[ $usage_rc -ne 0 ]]; then
        rm -f "$usage_out"
        warn_usage_failed "$log_path"
        return 1
    fi

    reset_time="$(jq -er '
        select(type == "object" and .status == "SUCCESS")
        | ([(.command.data.groups // [])[] | (.buckets // [])[] | select(type == "object" and .id == "gemini-5h")] | first) as $b
        | if $b == null then error("missing gemini-5h bucket") else ($b.reset_time // "") end
    ' "$usage_out" 2>/dev/null)"
    local jq_rc=$?
    rm -f "$usage_out"

    if [[ $jq_rc -ne 0 ]]; then
        warn_usage_failed "$log_path"
        return 1
    fi

    [[ -n "$reset_time" ]] || return 1

    reset_epoch="$(jq -rn --arg t "$reset_time" '$t | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601' 2>/dev/null || true)"
    if [[ ! "$reset_epoch" =~ ^[0-9]+$ ]]; then
        warn_usage_failed "$log_path"
        return 1
    fi

    if [[ "$reset_epoch" -gt "$now_epoch" ]]; then
        log_line "$log_path" "SKIP: gemini-5h window already active (reset_time=${reset_time})"
        return 0
    fi
    return 1
}

validate_config() {
    local max_retries="$1" retry_interval="$2" print_timeout="$3"
    local skip_active_window="$4" now_epoch="$5"
    local nonneg_num='^([0-9]+(\.[0-9]+)?|\.[0-9]+)$'
    local zero_num='^0*(\.0*)?$'

    if [[ ! "$max_retries" =~ ^[1-9][0-9]*$ ]]; then
        echo "Error: GEMINI_MAX_RETRIES must be a positive integer: $max_retries" >&2
        return 1
    fi
    if [[ ! "$retry_interval" =~ $nonneg_num ]]; then
        echo "Error: GEMINI_RETRY_INTERVAL must be a non-negative number: $retry_interval" >&2
        return 1
    fi
    if [[ ! "$print_timeout" =~ $nonneg_num || "$print_timeout" =~ $zero_num ]]; then
        echo "Error: GEMINI_PRINT_TIMEOUT must be a positive number: $print_timeout" >&2
        return 1
    fi
    if [[ "$skip_active_window" != "true" && "$skip_active_window" != "false" ]]; then
        echo "Error: GEMINI_SKIP_ACTIVE_WINDOW must be true or false: $skip_active_window" >&2
        return 1
    fi
    if [[ -n "$now_epoch" && ! "$now_epoch" =~ ^[0-9]+$ ]]; then
        echo "Error: GEMINI_NOW_EPOCH must be a non-negative integer: $now_epoch" >&2
        return 1
    fi
    return 0
}

clean_conversation() {
    local agy_bin="$1" conv_id="$2" log_path="$3"
    [[ -n "$conv_id" ]] || return 0
    if ! "$agy_bin" --no-server conversations clean --yes "$conv_id" >/dev/null 2>&1; then
        log_line "$log_path" "WARN: failed to clean conversation ${conv_id}"
    fi
}

run_ping_attempt() {
    local agy_bin="$1" model="$2" effort="$3" print_timeout="$4" prompt="$5"
    local attempt="$6" max_retries="$7" log_path="$8"
    local out_file err_file cmd_rc json_valid conv_id status response agy_error
    local clean_response error_type error_detail safe_body

    out_file="$(mktemp)"
    err_file="$(mktemp)"
    cmd_rc=0
    "$agy_bin" --no-server --model "$model" --effort "$effort" --disable-slash-commands --print-timeout "${print_timeout}s" --output-format json -p "$prompt" >"$out_file" 2>"$err_file" || cmd_rc=$?

    json_valid=false
    if jq -e 'type == "object"' "$out_file" >/dev/null 2>&1; then
        json_valid=true
    fi

    conv_id=""
    status=""
    response=""
    agy_error=""
    if [[ "$json_valid" == true ]]; then
        conv_id="$(extract_json_string "$out_file" ".conversation_id")"
        status="$(extract_json_string "$out_file" ".status")"
        response="$(extract_json_string "$out_file" ".response")"
        agy_error="$(extract_json_string "$out_file" ".error")"
    fi

    clean_conversation "$agy_bin" "$conv_id" "$log_path"

    if [[ $cmd_rc -eq 0 && "$json_valid" == true && "$status" == "SUCCESS" && -n "$response" ]]; then
        clean_response="$(printf '%s' "$response" | to_single_line)"
        log_line "$log_path" "[${model}] ${clean_response}"
        rm -f "$out_file" "$err_file"
        return 0
    fi

    if [[ "$json_valid" == true && -n "$agy_error" ]]; then
        error_type="AGY_ERROR"
        error_detail="$(printf '%s' "$agy_error" | to_single_line | head -c 200)"
    elif [[ $cmd_rc -ne 0 ]]; then
        error_type="EXIT_${cmd_rc}"
        if [[ -s "$err_file" ]]; then
            error_detail="$(head -c 200 "$err_file" | to_single_line)"
        else
            error_detail="$(head -c 200 "$out_file" | to_single_line)"
        fi
    else
        error_type="PARSE_FAIL"
        safe_body="$(head -c 200 "$out_file" | to_single_line)"
        error_detail="status=${status:-<empty>}, body=${safe_body}"
    fi

    rm -f "$out_file" "$err_file"
    log_line "$log_path" "[${model}] ERROR [attempt ${attempt}/${max_retries}] ${error_type}: ${error_detail}"
    return 1
}

main() {
    local action=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --install|--uninstall|--log|--dry-run)
                if [[ -n "$action" ]]; then
                    echo "Options --install, --uninstall, --log, and --dry-run are mutually exclusive" >&2
                    return 1
                fi
                action="${1#--}"
                shift
                ;;
            *)
                echo "Unknown option: $1" >&2
                return 1
                ;;
        esac
    done

    case "$action" in
        install)
            local resolved_install_agy
            if ! resolved_install_agy="$(resolve_agy_bin "$AGY_BIN" "$HOME")"; then
                echo "Error: agy binary not found: ${AGY_BIN:-agy}" >&2
                return 1
            fi
            install_launchd "$LAUNCHD_LABEL" "$INSTALL_BIN_PATH" "$LOG_PATH" "$resolved_install_agy" "$LAUNCHD_PATH" "$LAUNCHD_PLIST_PATH" "$SCRIPT_PATH" "$LAUNCHD_DOMAIN" "$LAUNCHCTL_BIN"
            return $?
            ;;
        uninstall)
            uninstall_launchd "$INSTALL_BIN_PATH" "$LAUNCHD_PLIST_PATH" "$LAUNCHD_LABEL" "$LAUNCHD_DOMAIN" "$LAUNCHCTL_BIN"
            return $?
            ;;
        log)
            show_log "$LOG_PATH"
            return $?
            ;;
    esac

    validate_config "$MAX_RETRIES" "$RETRY_INTERVAL" "$PRINT_TIMEOUT" "$SKIP_ACTIVE_WINDOW" "$NOW_EPOCH" || return 1
    [[ "$action" == "dry-run" ]] && return 0

    local start_time start_time_display now_epoch
    start_time="$(date +%s)"
    start_time_display="$(date "+%Y-%m-%d %H:%M:%S")"
    now_epoch="${NOW_EPOCH:-$start_time}"

    mkdir -p "$(dirname "$LOG_PATH")" 2>/dev/null || true
    rotate_log "$LOG_PATH" || true

    local resolved_agy_bin
    if ! resolved_agy_bin="$(resolve_agy_bin "$AGY_BIN" "$HOME")"; then
        fail_log "$LOG_PATH" "agy binary not found: ${AGY_BIN:-agy}"
        return 1
    fi

    if [[ "$SKIP_ACTIVE_WINDOW" == true ]] && check_active_window "$resolved_agy_bin" "$now_epoch" "$LOG_PATH"; then
        local elapsed_skip=$(( $(date +%s) - start_time ))
        log_line "$LOG_PATH" "- \"${start_time_display}\" + ${elapsed_skip}s"
        return 0
    fi

    local overall_status=1 attempt=1
    while [[ $attempt -le $MAX_RETRIES ]]; do
        if run_ping_attempt "$resolved_agy_bin" "$MODEL" "$EFFORT" "$PRINT_TIMEOUT" "$PROMPT" "$attempt" "$MAX_RETRIES" "$LOG_PATH"; then
            overall_status=0
            break
        fi
        if [[ $attempt -lt $MAX_RETRIES && ! "$RETRY_INTERVAL" =~ ^0*(\.0*)?$ ]]; then
            sleep "$RETRY_INTERVAL"
        fi
        attempt=$((attempt + 1))
    done

    local elapsed=$(( $(date +%s) - start_time ))
    log_line "$LOG_PATH" "- \"${start_time_display}\" + ${elapsed}s"
    return "$overall_status"
}

main "$@"
