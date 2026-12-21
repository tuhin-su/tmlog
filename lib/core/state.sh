# shellcheck shell=bash
# lib/core/state.sh — Persistent state management, locking, and stale-state recovery

TMLOG_STATE_DIR="${TMLOG_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/tmlog}"
TMLOG_RECORDS_DIR="${TMLOG_STATE_DIR}/records"
TMLOG_LOCK_FILE="${TMLOG_STATE_DIR}/state.lock"
TMLOG_NEXT_ID_FILE="${TMLOG_STATE_DIR}/next_id"

_TMLOG_LOCK_DEPTH=0

state_init() {
    if [[ ! -d "$TMLOG_STATE_DIR" ]]; then
        (umask 077 && mkdir -p -- "$TMLOG_STATE_DIR") || die "Cannot create state dir: $TMLOG_STATE_DIR"
        chmod 0700 -- "$TMLOG_STATE_DIR"
    fi
    if [[ ! -d "$TMLOG_RECORDS_DIR" ]]; then
        (umask 077 && mkdir -p -- "$TMLOG_RECORDS_DIR") || die "Cannot create records dir: $TMLOG_RECORDS_DIR"
        chmod 0700 -- "$TMLOG_RECORDS_DIR"
    fi
    if [[ ! -e "$TMLOG_LOCK_FILE" ]]; then
        (umask 077 && : >> "$TMLOG_LOCK_FILE") || die "Cannot create lock file: $TMLOG_LOCK_FILE"
        chmod 0600 -- "$TMLOG_LOCK_FILE"
    fi
}

state_lock_acquire() {
    state_init
    if [[ "$_TMLOG_LOCK_DEPTH" -eq 0 ]]; then
        exec 9>"$TMLOG_LOCK_FILE" || die "Failed to open state lock: $TMLOG_LOCK_FILE"
        if ! flock -w 10 9; then
            die "Timed out waiting for tmlog state lock"
        fi
    fi
    _TMLOG_LOCK_DEPTH=$((_TMLOG_LOCK_DEPTH + 1))
}

state_lock_release() {
    if [[ "$_TMLOG_LOCK_DEPTH" -le 0 ]]; then
        return 0
    fi
    _TMLOG_LOCK_DEPTH=$((_TMLOG_LOCK_DEPTH - 1))
    if [[ "$_TMLOG_LOCK_DEPTH" -eq 0 ]]; then
        flock -u 9 2>/dev/null || true
        exec 9>&- 2>/dev/null || true
    fi
}

state_next_id() {
    local max_num=0
    if [[ -f "$TMLOG_NEXT_ID_FILE" ]]; then
        local stored
        stored="$(cat -- "$TMLOG_NEXT_ID_FILE" 2>/dev/null || true)"
        if [[ "$stored" =~ ^[0-9]+$ ]]; then
            max_num="$stored"
        fi
    fi

    local f base num
    shopt -s nullglob
    for f in "$TMLOG_RECORDS_DIR"/rec-*.state; do
        base="$(basename -- "$f" .state)"
        num="${base#rec-}"
        if [[ "$num" =~ ^[0-9]+$ ]]; then
            num=$((10#$num))
            if [[ "$num" -gt "$max_num" ]]; then
                max_num="$num"
            fi
        fi
    done
    shopt -u nullglob

    local next_num=$((max_num + 1))
    local tmp
    tmp="$(umask 077 && mktemp "${TMLOG_NEXT_ID_FILE}.tmp.XXXXXX")"
    printf '%d\n' "$next_num" > "$tmp"
    chmod 0600 -- "$tmp"
    mv -f -- "$tmp" "$TMLOG_NEXT_ID_FILE"

    printf 'rec-%03d' "$next_num"
}

state_clear_vars() {
    REC_ID=""
    REC_MODE=""          # single-pane | window | full-session
    REC_NAME=""
    REC_TMUX_SERVER=""
    REC_SESSION_ID=""
    REC_SESSION=""
    REC_WINDOW_ID=""
    REC_WINDOW_INDEX=""
    REC_PANE_ID=""       # primary pane (for single-pane) or comma-separated active panes
    REC_PANES_ACTIVE=""  # comma-separated list of currently piped pane IDs
    REC_STARTED_AT=""
    REC_STOPPED_AT=""
    REC_START_MONO_NS=""
    REC_OUTPUT_DIR=""
    REC_BUNDLE_NAME=""
    REC_BUNDLE_PATH=""
    REC_MONITOR_PID=""
    REC_BACKEND="tmux-pipe-pane"
    REC_STATUS=""
    REC_STOP_REASON=""
}

state_save() {
    local state_file="${TMLOG_RECORDS_DIR}/${REC_ID}.state"
    local tmp
    tmp="$(umask 077 && mktemp "${state_file}.tmp.XXXXXX")" || die "Failed to create temp state file"

    {
        printf 'REC_ID=%s\n' "$(b64_encode "$REC_ID")"
        printf 'REC_MODE=%s\n' "$(b64_encode "$REC_MODE")"
        printf 'REC_NAME=%s\n' "$(b64_encode "$REC_NAME")"
        printf 'REC_TMUX_SERVER=%s\n' "$(b64_encode "$REC_TMUX_SERVER")"
        printf 'REC_SESSION_ID=%s\n' "$(b64_encode "$REC_SESSION_ID")"
        printf 'REC_SESSION=%s\n' "$(b64_encode "$REC_SESSION")"
        printf 'REC_WINDOW_ID=%s\n' "$(b64_encode "$REC_WINDOW_ID")"
        printf 'REC_WINDOW_INDEX=%s\n' "$(b64_encode "$REC_WINDOW_INDEX")"
        printf 'REC_PANE_ID=%s\n' "$(b64_encode "$REC_PANE_ID")"
        printf 'REC_PANES_ACTIVE=%s\n' "$(b64_encode "$REC_PANES_ACTIVE")"
        printf 'REC_STARTED_AT=%s\n' "$(b64_encode "$REC_STARTED_AT")"
        printf 'REC_STOPPED_AT=%s\n' "$(b64_encode "$REC_STOPPED_AT")"
        printf 'REC_START_MONO_NS=%s\n' "$(b64_encode "$REC_START_MONO_NS")"
        printf 'REC_OUTPUT_DIR=%s\n' "$(b64_encode "$REC_OUTPUT_DIR")"
        printf 'REC_BUNDLE_NAME=%s\n' "$(b64_encode "$REC_BUNDLE_NAME")"
        printf 'REC_BUNDLE_PATH=%s\n' "$(b64_encode "$REC_BUNDLE_PATH")"
        printf 'REC_MONITOR_PID=%s\n' "$(b64_encode "$REC_MONITOR_PID")"
        printf 'REC_BACKEND=%s\n' "$(b64_encode "$REC_BACKEND")"
        printf 'REC_STATUS=%s\n' "$(b64_encode "$REC_STATUS")"
        printf 'REC_STOP_REASON=%s\n' "$(b64_encode "$REC_STOP_REASON")"
    } > "$tmp"

    chmod 0600 -- "$tmp"
    mv -f -- "$tmp" "$state_file"
}

state_load() {
    local rec_id="$1"
    local state_file="${TMLOG_RECORDS_DIR}/${rec_id}.state"
    [[ -f "$state_file" ]] || return 1

    state_clear_vars
    local key val
    while IFS='=' read -r key val; do
        case "$key" in
            REC_ID)            REC_ID="$(b64_decode "$val")" ;;
            REC_MODE)          REC_MODE="$(b64_decode "$val")" ;;
            REC_NAME)          REC_NAME="$(b64_decode "$val")" ;;
            REC_TMUX_SERVER)   REC_TMUX_SERVER="$(b64_decode "$val")" ;;
            REC_SESSION_ID)    REC_SESSION_ID="$(b64_decode "$val")" ;;
            REC_SESSION)       REC_SESSION="$(b64_decode "$val")" ;;
            REC_WINDOW_ID)     REC_WINDOW_ID="$(b64_decode "$val")" ;;
            REC_WINDOW_INDEX)  REC_WINDOW_INDEX="$(b64_decode "$val")" ;;
            REC_PANE_ID)       REC_PANE_ID="$(b64_decode "$val")" ;;
            REC_PANES_ACTIVE)  REC_PANES_ACTIVE="$(b64_decode "$val")" ;;
            REC_STARTED_AT)    REC_STARTED_AT="$(b64_decode "$val")" ;;
            REC_STOPPED_AT)    REC_STOPPED_AT="$(b64_decode "$val")" ;;
            REC_START_MONO_NS) REC_START_MONO_NS="$(b64_decode "$val")" ;;
            REC_OUTPUT_DIR)    REC_OUTPUT_DIR="$(b64_decode "$val")" ;;
            REC_BUNDLE_NAME)   REC_BUNDLE_NAME="$(b64_decode "$val")" ;;
            REC_BUNDLE_PATH)   REC_BUNDLE_PATH="$(b64_decode "$val")" ;;
            REC_MONITOR_PID)   REC_MONITOR_PID="$(b64_decode "$val")" ;;
            REC_BACKEND)       REC_BACKEND="$(b64_decode "$val")" ;;
            REC_STATUS)        REC_STATUS="$(b64_decode "$val")" ;;
            REC_STOP_REASON)   REC_STOP_REASON="$(b64_decode "$val")" ;;
        esac
    done < "$state_file"
    return 0
}

state_list_ids() {
    state_init
    local f
    shopt -s nullglob
    for f in "$TMLOG_RECORDS_DIR"/rec-*.state; do
        basename -- "$f" .state
    done | sort -V
    shopt -u nullglob
}

# Reconcile all active ("recording") records against live tmux servers & panes
state_reconcile() {
    local -a ids
    mapfile -t ids < <(state_list_ids)
    [[ ${#ids[@]} -eq 0 ]] && return 0

    local -A server_checked
    local -A server_alive
    local -A pane_pipe_map

    local id
    for id in "${ids[@]}"; do
        state_load "$id" || continue
        [[ "$REC_STATUS" == "recording" ]] || continue

        local sock="$REC_TMUX_SERVER"
        if [[ -z "${server_checked[$sock]:-}" ]]; then
            server_checked["$sock"]=1
            if tmux_server_alive "$sock"; then
                server_alive["$sock"]=1
                local p_id p_pipe
                while IFS=$'\t' read -r p_id p_pipe; do
                    [[ -n "$p_id" ]] || continue
                    pane_pipe_map["${sock}|${p_id}"]="$p_pipe"
                done < <(tmux_list_all_panes "$sock")
            else
                server_alive["$sock"]=0
            fi
        fi

        local reason=""
        if [[ "${server_alive[$sock]}" -eq 0 ]]; then
            reason="server_terminated"
        else
            # Check if at least one tracked pane is still alive and piped
            local any_alive=0
            local IFS=','
            local -a tracked_panes
            read -ra tracked_panes <<< "$REC_PANES_ACTIVE"
            local p
            for p in "${tracked_panes[@]}"; do
                [[ -n "$p" ]] || continue
                if [[ "${pane_pipe_map["${sock}|${p}"]:-}" == "1" ]]; then
                    any_alive=1
                    break
                fi
            done
            if [[ "$any_alive" -eq 0 ]]; then
                if [[ ${#tracked_panes[@]} -eq 1 && -z "${pane_pipe_map["${sock}|${tracked_panes[0]}"]:-}" ]]; then
                    reason="pane_deleted"
                else
                    reason="pipe_closed"
                fi
            fi
        fi

        if [[ -n "$reason" ]]; then
            log_verbose "Recovering stale recording $REC_ID: $reason"
            if [[ -n "$REC_MONITOR_PID" ]] && kill -0 "$REC_MONITOR_PID" 2>/dev/null; then
                kill "$REC_MONITOR_PID" 2>/dev/null || true
            fi
            REC_STATUS="interrupted"
            REC_STOPPED_AT="$(now_iso8601)"
            REC_STOP_REASON="$reason"
            state_save
            manifest_finalize "$REC_BUNDLE_PATH" "$REC_STATUS" "$REC_STOPPED_AT" "$REC_STOP_REASON" || true
            index_build "$REC_BUNDLE_PATH" || true
        fi
    done
}

# Find active recording ID that covers a given (tmux_server, pane_id)
state_find_active_by_pane() {
    local sock="$1"
    local pane_id="$2"
    local id
    while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        state_load "$id" || continue
        if [[ "$REC_STATUS" == "recording" && "$REC_TMUX_SERVER" == "$sock" ]]; then
            if [[ ",${REC_PANES_ACTIVE}," == *",${pane_id},"* ]]; then
                printf '%s' "$id"
                return 0
            fi
        fi
    done < <(state_list_ids)
    return 1
}

# Find active recording ID for a given (tmux_server, session_id)
state_find_active_by_session() {
    local sock="$1"
    local sess_id="$2"
    local id
    while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        state_load "$id" || continue
        if [[ "$REC_STATUS" == "recording" && "$REC_TMUX_SERVER" == "$sock" && "$REC_SESSION_ID" == "$sess_id" ]]; then
            printf '%s' "$id"
            return 0
        fi
    done < <(state_list_ids)
    return 1
}
