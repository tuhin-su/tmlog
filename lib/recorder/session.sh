# shellcheck shell=bash
# lib/recorder/session.sh — Full-session recording & unified start/stop/status/list/show

recorder_start_single() {
    local socket="$1"
    local pane_target="$2"
    local output_dir="$3"
    local custom_name="$4"

    local info
    info="$(tmux_get_pane_info "$socket" "$pane_target")" || die "Pane not found: $pane_target"
    [[ -n "$info" ]] || die "Pane not found: $pane_target"

    local sess_id sess_name win_id win_idx pane_id _pp
    IFS=$'\t' read -r sess_id sess_name win_id win_idx pane_id _pp <<< "$info"

    ensure_dir_secure "$output_dir"
    bundle_allocate_dir "$output_dir" "single-pane" "$win_idx" "$pane_id" "$custom_name"

    state_clear_vars
    REC_ID="$(state_next_id)"
    REC_MODE="single-pane"
    REC_NAME="$custom_name"
    REC_TMUX_SERVER="$socket"
    REC_SESSION_ID="$sess_id"
    REC_SESSION="$sess_name"
    REC_WINDOW_ID="$win_id"
    REC_WINDOW_INDEX="$win_idx"
    REC_PANE_ID="$pane_id"
    REC_PANES_ACTIVE="$pane_id"
    REC_STARTED_AT="$(now_iso8601)"
    REC_START_MONO_NS="$(now_monotonic_ns)"
    REC_OUTPUT_DIR="$output_dir"
    REC_BUNDLE_NAME="$ALLOC_BUNDLE_NAME"
    REC_BUNDLE_PATH="$ALLOC_BUNDLE_PATH"
    REC_BACKEND="tmux-pipe-pane"
    REC_STATUS="recording"

    manifest_init "$REC_BUNDLE_PATH"
    recorder_attach_pane "$socket" "$pane_id" "$REC_BUNDLE_PATH" "$REC_START_MONO_NS"
    recorder_snapshot_single_pane "$socket" "$pane_id" "$REC_BUNDLE_PATH"
    state_save
}

recorder_start_session() {
    local socket="$1"
    local output_dir="$2"
    local custom_name="$3"

    local sess_info
    sess_info="$(tmux_current_session_info "$socket")" || die "Unable to determine current tmux session"
    local sess_id sess_name
    IFS=$'\t' read -r sess_id sess_name <<< "$sess_info"

    local existing_id
    if existing_id="$(state_find_active_by_session "$socket" "$sess_id")"; then
        die "Session '$sess_name' already has an active recording ($existing_id). Stop it first with: tmlog stop"
    fi

    local -a panes=()
    mapfile -t panes < <(tmux_list_session_panes "$socket" "$sess_id")
    [[ ${#panes[@]} -gt 0 ]] || die "No panes found in session: $sess_name"

    local first_info
    first_info="$(tmux_get_pane_info "$socket" "${panes[0]}")"
    local _sid _sname win_id win_idx _pid _pp
    IFS=$'\t' read -r _sid _sname win_id win_idx _pid _pp <<< "$first_info"

    ensure_dir_secure "$output_dir"
    bundle_allocate_dir "$output_dir" "full-session" "$win_idx" "${panes[0]}" "$custom_name"

    state_clear_vars
    REC_ID="$(state_next_id)"
    REC_MODE="full-session"
    REC_NAME="$custom_name"
    REC_TMUX_SERVER="$socket"
    REC_SESSION_ID="$sess_id"
    REC_SESSION="$sess_name"
    REC_WINDOW_ID="$win_id"
    REC_WINDOW_INDEX="$win_idx"
    REC_STARTED_AT="$(now_iso8601)"
    REC_START_MONO_NS="$(now_monotonic_ns)"
    REC_OUTPUT_DIR="$output_dir"
    REC_BUNDLE_NAME="$ALLOC_BUNDLE_NAME"
    REC_BUNDLE_PATH="$ALLOC_BUNDLE_PATH"
    REC_BACKEND="tmux-pipe-pane"
    REC_STATUS="recording"

    manifest_init "$REC_BUNDLE_PATH"

    local -a active_panes=()
    local p
    for p in "${panes[@]}"; do
        recorder_attach_pane "$socket" "$p" "$REC_BUNDLE_PATH" "$REC_START_MONO_NS"
        active_panes+=("$p")
    done

    local IFS=','
    REC_PANE_ID="${active_panes[0]}"
    REC_PANES_ACTIVE="${active_panes[*]}"

    events_start_monitor "$socket" "$sess_id" "$REC_BUNDLE_PATH" "$REC_START_MONO_NS" "full-session"
    state_save
}

recorder_stop_id() {
    local rec_id="$1"
    state_load "$rec_id" || return 1
    [[ "$REC_STATUS" == "recording" ]] || return 1

    events_stop_monitor "$REC_TMUX_SERVER" "$REC_SESSION_ID" "$REC_MONITOR_PID"

    local reason="user_stopped"
    if tmux_server_alive "$REC_TMUX_SERVER"; then
        # Stop pipe-pane on all panes currently in the session/bundle
        local -a panes_to_stop=()
        if [[ "$REC_MODE" == "full-session" ]]; then
            mapfile -t panes_to_stop < <(tmux_list_session_panes "$REC_TMUX_SERVER" "$REC_SESSION_ID" || true)
        elif [[ "$REC_MODE" == "window" ]]; then
            mapfile -t panes_to_stop < <(tmux_list_window_panes "$REC_TMUX_SERVER" "$REC_WINDOW_ID" || true)
        fi
        # Also include tracked panes in case any moved
        local IFS=','
        local -a tracked
        read -ra tracked <<< "$REC_PANES_ACTIVE"
        local p
        for p in "${tracked[@]}" "${panes_to_stop[@]}"; do
            [[ -n "$p" ]] || continue
            tmux_stop_pipe_pane "$REC_TMUX_SERVER" "$p" 2>/dev/null || true
        done
    else
        reason="server_terminated"
    fi

    # Allow stream_writer.py processes a brief moment to flush & close on EOF
    sleep 0.1

    if [[ "$reason" == "user_stopped" ]]; then
        REC_STATUS="stopped"
    else
        REC_STATUS="interrupted"
    fi
    REC_STOPPED_AT="$(now_iso8601)"
    REC_STOP_REASON="$reason"

    manifest_finalize "$REC_BUNDLE_PATH" "$REC_STATUS" "$REC_STOPPED_AT" "$REC_STOP_REASON" || true
    index_build "$REC_BUNDLE_PATH" || true
    state_save
    return 0
}

recorder_print_started() {
    if [[ "$TMLOG_JSON" -eq 1 ]]; then
        cat "${REC_BUNDLE_PATH}/manifest.json"
        return 0
    fi
    [[ "$TMLOG_QUIET" -eq 1 ]] && return 0

    printf 'tmlog v%s\n\n' "$TMLOG_VERSION"
    printf '[+] Recording started (%s)\n\n' "$REC_MODE"
    printf 'ID        : %s\n' "$REC_ID"
    printf 'Session   : %s\n' "$REC_SESSION"
    printf 'Window    : %s\n' "$REC_WINDOW_INDEX"
    printf 'Pane(s)   : %s\n\n' "$REC_PANES_ACTIVE"
    printf 'Directory : %s\n' "$REC_OUTPUT_DIR"
    printf 'Bundle    : %s\n\n' "$REC_BUNDLE_NAME"
    printf 'Status    : RECORDING\n'
}

recorder_print_stopped() {
    if [[ "$TMLOG_JSON" -eq 1 ]]; then
        cat "${REC_BUNDLE_PATH}/manifest.json"
        return 0
    fi
    [[ "$TMLOG_QUIET" -eq 1 ]] && return 0

    printf '[-] Recording stopped\n\n'
    printf 'ID        : %s\n' "$REC_ID"
    printf 'Session   : %s\n' "$REC_SESSION"
    printf 'Directory : %s\n' "$REC_OUTPUT_DIR"
    printf 'Bundle    : %s\n' "$REC_BUNDLE_NAME"
    printf 'Status    : %s\n' "${REC_STATUS^^}"
}

cmd_start() {
    local target_mode="current" # current | pane | window | session
    local target_val=""
    local output_arg=""
    local custom_name=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --pane)
                [[ -n "${2:-}" ]] || die_usage "--pane requires a PANE_ID"
                [[ "$target_mode" == "current" ]] || die_usage "Conflicting target flags: --pane cannot be combined with --$target_mode"
                target_mode="pane"
                target_val="$2"
                shift 2
                ;;
            --window)
                [[ -n "${2:-}" ]] || die_usage "--window requires a WINDOW_INDEX"
                [[ "$target_mode" == "current" ]] || die_usage "Conflicting target flags: --window cannot be combined with --$target_mode"
                target_mode="window"
                target_val="$2"
                shift 2
                ;;
            --session)
                [[ "$target_mode" == "current" ]] || die_usage "Conflicting target flags: --session cannot be combined with --$target_mode"
                target_mode="session"
                shift
                ;;
            --all)
                die_usage "--all is not supported with 'start' (use --window or --session)"
                ;;
            --output)
                [[ -n "${2:-}" ]] || die_usage "--output requires a directory path"
                output_arg="$2"
                shift 2
                ;;
            --name)
                [[ -n "${2:-}" ]] || die_usage "--name requires a value"
                validate_recording_name "$2"
                custom_name="$2"
                shift 2
                ;;
            --json)    TMLOG_JSON=1; shift ;;
            --quiet)   TMLOG_QUIET=1; shift ;;
            --verbose) TMLOG_VERBOSE=1; shift ;;
            -h|--help) cmd_help; return 0 ;;
            *) die_usage "Unknown option for 'start': $1" ;;
        esac
    done

    local output_dir
    if [[ -n "$output_arg" ]]; then
        output_dir="$(resolve_abs_path "$output_arg" "$INVOKING_PWD")"
    elif [[ -n "${TMLOG_DEFAULT_OUTPUT:-}" ]]; then
        output_dir="$(resolve_abs_path "$TMLOG_DEFAULT_OUTPUT" "$INVOKING_PWD")"
    else
        output_dir="$(resolve_abs_path "$INVOKING_PWD" "$INVOKING_PWD")"
    fi

    local socket
    socket="$(tmux_resolve_server)"

    state_lock_acquire
    trap 'state_lock_release' RETURN
    state_reconcile

    case "$target_mode" in
        current)
            local cur_pane
            cur_pane="$(tmux_current_pane_id "$socket")"
            [[ -n "$cur_pane" ]] || die "Unable to determine active tmux pane"
            recorder_start_single "$socket" "$cur_pane" "$output_dir" "$custom_name"
            ;;
        pane)
            recorder_start_single "$socket" "$target_val" "$output_dir" "$custom_name"
            ;;
        window)
            recorder_start_window "$socket" "$target_val" "$output_dir" "$custom_name"
            ;;
        session)
            recorder_start_session "$socket" "$output_dir" "$custom_name"
            ;;
    esac

    recorder_print_started
}

cmd_stop() {
    local target_mode="current" # current | pane | window | session | all
    local target_val=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --pane)
                [[ -n "${2:-}" ]] || die_usage "--pane requires a PANE_ID"
                [[ "$target_mode" == "current" ]] || die_usage "Conflicting target flags: --pane cannot be combined with --$target_mode"
                target_mode="pane"
                target_val="$2"
                shift 2
                ;;
            --window)
                [[ -n "${2:-}" ]] || die_usage "--window requires a WINDOW_INDEX"
                [[ "$target_mode" == "current" ]] || die_usage "Conflicting target flags: --window cannot be combined with --$target_mode"
                target_mode="window"
                target_val="$2"
                shift 2
                ;;
            --session)
                [[ "$target_mode" == "current" ]] || die_usage "Conflicting target flags: --session cannot be combined with --$target_mode"
                target_mode="session"
                shift
                ;;
            --all)
                [[ "$target_mode" == "current" ]] || die_usage "Conflicting target flags: --all cannot be combined with --$target_mode"
                target_mode="all"
                shift
                ;;
            --json)    TMLOG_JSON=1; shift ;;
            --quiet)   TMLOG_QUIET=1; shift ;;
            --verbose) TMLOG_VERBOSE=1; shift ;;
            -h|--help) cmd_help; return 0 ;;
            *) die_usage "Unknown option for 'stop': $1" ;;
        esac
    done

    state_lock_acquire
    trap 'state_lock_release' RETURN
    state_reconcile

    local -a target_ids=()
    if [[ "$target_mode" == "all" ]]; then
        local id
        while IFS= read -r id; do
            [[ -n "$id" ]] || continue
            state_load "$id" || continue
            [[ "$REC_STATUS" == "recording" ]] && target_ids+=("$id")
        done < <(state_list_ids)
        if [[ ${#target_ids[@]} -eq 0 ]]; then
            if [[ "$TMLOG_JSON" -eq 1 ]]; then
                printf '[]\n'
            else
                log_info "No active recordings to stop."
            fi
            return 0
        fi
    else
        local socket
        socket="$(tmux_resolve_server)"
        if [[ "$target_mode" == "session" ]]; then
            local sess_id
            sess_id="$(tmux_current_session_info "$socket" | cut -f1)"
            local found_id
            if found_id="$(state_find_active_by_session "$socket" "$sess_id")"; then
                target_ids+=("$found_id")
            fi
        elif [[ "$target_mode" == "current" ]]; then
            local cur_pane found_id
            cur_pane="$(tmux_current_pane_id "$socket")"
            if found_id="$(state_find_active_by_pane "$socket" "$cur_pane")"; then
                target_ids+=("$found_id")
            else
                local sess_id
                sess_id="$(tmux_current_session_info "$socket" | cut -f1)"
                if found_id="$(state_find_active_by_session "$socket" "$sess_id")"; then
                    target_ids+=("$found_id")
                fi
            fi
        elif [[ "$target_mode" == "pane" ]]; then
            local resolved_pane found_id
            resolved_pane="$(tmux_get_pane_info "$socket" "$target_val" | cut -f5 || true)"
            [[ -n "$resolved_pane" ]] || resolved_pane="$target_val"
            if found_id="$(state_find_active_by_pane "$socket" "$resolved_pane")"; then
                target_ids+=("$found_id")
            fi
        elif [[ "$target_mode" == "window" ]]; then
            local -a panes=()
            mapfile -t panes < <(tmux_list_window_panes "$socket" "$target_val")
            local p found_id
            for p in "${panes[@]}"; do
                if found_id="$(state_find_active_by_pane "$socket" "$p")"; then
                    if [[ " ${target_ids[*]} " != *" ${found_id} "* ]]; then
                        target_ids+=("$found_id")
                    fi
                fi
            done
        fi

        [[ ${#target_ids[@]} -gt 0 ]] || die "No active recording found for target ($target_mode${target_val:+ $target_val})"
    fi

    local -a stopped_ids=()
    local id
    for id in "${target_ids[@]}"; do
        if recorder_stop_id "$id"; then
            stopped_ids+=("$id")
        fi
    done

    if [[ "$TMLOG_JSON" -eq 1 ]]; then
        if [[ ${#stopped_ids[@]} -eq 1 && "$target_mode" != "all" ]]; then
            state_load "${stopped_ids[0]}"
            cat "${REC_BUNDLE_PATH}/manifest.json"
        else
            printf '[\n'
            local i
            for i in "${!stopped_ids[@]}"; do
                state_load "${stopped_ids[$i]}"
                cat "${REC_BUNDLE_PATH}/manifest.json"
                [[ "$i" -lt $((${#stopped_ids[@]} - 1)) ]] && printf ',\n'
            done
            printf ']\n'
        fi
    else
        for id in "${stopped_ids[@]}"; do
            state_load "$id"
            recorder_print_stopped
        done
    fi
}

cmd_status() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --json)    TMLOG_JSON=1; shift ;;
            --quiet)   TMLOG_QUIET=1; shift ;;
            --verbose) TMLOG_VERBOSE=1; shift ;;
            -h|--help) cmd_help; return 0 ;;
            *) die_usage "Unknown option for 'status': $1" ;;
        esac
    done

    state_lock_acquire
    trap 'state_lock_release' RETURN
    state_reconcile

    local -a active_ids=()
    local id
    while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        state_load "$id" || continue
        [[ "$REC_STATUS" == "recording" ]] && active_ids+=("$id")
    done < <(state_list_ids)

    if [[ "$TMLOG_JSON" -eq 1 ]]; then
        printf '[\n'
        local i
        for i in "${!active_ids[@]}"; do
            state_load "${active_ids[$i]}"
            cat "${REC_BUNDLE_PATH}/manifest.json"
            [[ "$i" -lt $((${#active_ids[@]} - 1)) ]] && printf ',\n'
        done
        printf ']\n'
        return 0
    fi

    [[ "$TMLOG_QUIET" -eq 1 ]] && return 0

    if [[ ${#active_ids[@]} -eq 0 ]]; then
        printf 'No active recordings.\n'
        return 0
    fi

    printf 'Active recordings (%d):\n\n' "${#active_ids[@]}"
    for id in "${active_ids[@]}"; do
        state_load "$id"
        printf '  %s  [RECORDING - %s]\n' "$REC_ID" "$REC_MODE"
        printf '    Session   : %s (%s)\n' "$REC_SESSION" "$REC_SESSION_ID"
        printf '    Pane(s)   : %s\n' "$REC_PANES_ACTIVE"
        printf '    Started   : %s\n' "$REC_STARTED_AT"
        printf '    Directory : %s\n' "$REC_OUTPUT_DIR"
        printf '    Bundle    : %s\n\n' "$REC_BUNDLE_NAME"
    done
}

cmd_list() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --all)     shift ;;
            --json)    TMLOG_JSON=1; shift ;;
            --quiet)   TMLOG_QUIET=1; shift ;;
            --verbose) TMLOG_VERBOSE=1; shift ;;
            -h|--help) cmd_help; return 0 ;;
            *) die_usage "Unknown option for 'list': $1" ;;
        esac
    done

    state_lock_acquire
    trap 'state_lock_release' RETURN
    state_reconcile

    local -a ids=()
    mapfile -t ids < <(state_list_ids)

    if [[ "$TMLOG_JSON" -eq 1 ]]; then
        printf '[\n'
        local i
        for i in "${!ids[@]}"; do
            state_load "${ids[$i]}"
            if [[ -f "${REC_BUNDLE_PATH}/manifest.json" ]]; then
                cat "${REC_BUNDLE_PATH}/manifest.json"
                [[ "$i" -lt $((${#ids[@]} - 1)) ]] && printf ',\n'
            fi
        done
        printf ']\n'
        return 0
    fi

    [[ "$TMLOG_QUIET" -eq 1 ]] && return 0

    if [[ ${#ids[@]} -eq 0 ]]; then
        printf 'No recordings found.\n'
        return 0
    fi

    printf '%-9s %-12s %-13s %-14s %-20s %s\n' \
        "ID" "STATUS" "MODE" "SESSION" "STARTED" "BUNDLE PATH"
    printf '%-9s %-12s %-13s %-14s %-20s %s\n' \
        "---------" "------------" "-------------" "--------------" "--------------------" "-----------"
    local id
    for id in "${ids[@]}"; do
        state_load "$id" || continue
        printf '%-9s %-12s %-13s %-14s %-20s %s\n' \
            "$REC_ID" "${REC_STATUS^^}" "$REC_MODE" "${REC_SESSION:0:14}" "${REC_STARTED_AT:0:19}" "$REC_BUNDLE_PATH"
    done
}

cmd_show() {
    local target_id=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --json)    TMLOG_JSON=1; shift ;;
            --quiet)   TMLOG_QUIET=1; shift ;;
            --verbose) TMLOG_VERBOSE=1; shift ;;
            -h|--help) cmd_help; return 0 ;;
            -*) die_usage "Unknown option for 'show': $1" ;;
            *)
                if [[ -z "$target_id" ]]; then
                    target_id="$1"
                else
                    die_usage "Unexpected argument for 'show': $1"
                fi
                shift
                ;;
        esac
    done

    state_lock_acquire
    trap 'state_lock_release' RETURN
    state_reconcile

    if [[ -z "$target_id" ]]; then
        local -a ids=()
        mapfile -t ids < <(state_list_ids)
        [[ ${#ids[@]} -gt 0 ]] || die "No recordings found."
        target_id="${ids[-1]}"
    fi

    state_load "$target_id" || die "Recording not found: $target_id"

    if [[ "$TMLOG_JSON" -eq 1 ]]; then
        cat "${REC_BUNDLE_PATH}/manifest.json"
        return 0
    fi

    [[ "$TMLOG_QUIET" -eq 1 ]] && return 0

    printf 'Recording : %s\n' "$REC_ID"
    printf 'Mode      : %s\n' "$REC_MODE"
    [[ -n "$REC_NAME" ]] && printf 'Name      : %s\n' "$REC_NAME"
    printf 'Status    : %s\n' "${REC_STATUS^^}"
    [[ -n "$REC_STOP_REASON" ]] && printf 'Reason    : %s\n' "$REC_STOP_REASON"
    printf 'Backend   : %s\n' "$REC_BACKEND"
    printf 'Session   : %s (%s)\n' "$REC_SESSION" "$REC_SESSION_ID"
    printf 'Started   : %s\n' "$REC_STARTED_AT"
    [[ -n "$REC_STOPPED_AT" ]] && printf 'Stopped   : %s\n' "$REC_STOPPED_AT"
    printf 'Directory : %s\n' "$REC_OUTPUT_DIR"
    printf 'Bundle    : %s\n' "$REC_BUNDLE_PATH"
}
