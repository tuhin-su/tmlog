# shellcheck shell=bash
# lib/recorder/events.sh — Session event monitor lifecycle & tmux hook integration

events_install_hooks() {
    local socket="$1"
    local session_id="$2"
    local monitor_pid="$3"
    local hook_cmd="run-shell -b 'kill -USR1 ${monitor_pid} 2>/dev/null || true'"

    local hook
    for hook in after-new-window after-split-window after-resize-pane pane-exited window-linked window-unlinked after-select-window after-select-pane window-renamed session-window-changed; do
        tmux_exec "$socket" set-hook -t "$session_id" "${hook}[900]" "$hook_cmd" 2>/dev/null || true
    done
}

events_remove_hooks() {
    local socket="$1"
    local session_id="$2"
    tmux_server_alive "$socket" || return 0

    local hook
    for hook in after-new-window after-split-window after-resize-pane pane-exited window-linked window-unlinked after-select-window after-select-pane window-renamed session-window-changed; do
        tmux_exec "$socket" set-hook -u -t "$session_id" "${hook}[900]" 2>/dev/null || true
    done
}

events_start_monitor() {
    local socket="$1"
    local session_id="$2"
    local bundle_path="$3"
    local start_mono_ns="$4"
    local mode="$5"
    local target_window_id="${6:-}"

    local monitor_py="${TMLOG_LIB_DIR}/recorder/session_monitor.py"
    local writer_py="${TMLOG_LIB_DIR}/recorder/stream_writer.py"

    nohup python3 "$monitor_py" \
        "$socket" "$session_id" "$bundle_path" "$start_mono_ns" "$writer_py" "$mode" "$target_window_id" \
        </dev/null >/dev/null 2>&1 &
    local pid=$!
    REC_MONITOR_PID="$pid"

    events_install_hooks "$socket" "$session_id" "$pid"
}

events_stop_monitor() {
    local socket="$1"
    local session_id="$2"
    local monitor_pid="$3"

    events_remove_hooks "$socket" "$session_id"
    if [[ -n "$monitor_pid" ]] && kill -0 "$monitor_pid" 2>/dev/null; then
        kill "$monitor_pid" 2>/dev/null || true
        local i
        for ((i = 0; i < 20; i++)); do
            kill -0 "$monitor_pid" 2>/dev/null || break
            sleep 0.05
        done
    fi
}
