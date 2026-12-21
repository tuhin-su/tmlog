# shellcheck shell=bash
# lib/core/tmux.sh — Native tmux inspection, hooks, and pipe-pane wrappers

tmux_current_socket() {
    if [[ -n "${TMUX:-}" ]]; then
        printf '%s' "${TMUX%%,*}"
    else
        printf ''
    fi
}

tmux_exec() {
    local socket="$1"
    shift
    if [[ -n "$socket" ]]; then
        tmux -S "$socket" "$@"
    else
        tmux "$@"
    fi
}

tmux_resolve_server() {
    local socket
    socket="$(tmux_current_socket)"
    if [[ -n "$socket" ]]; then
        if ! tmux_exec "$socket" list-sessions >/dev/null 2>&1; then
            die "tmux server at '$socket' is not reachable"
        fi
        printf '%s' "$socket"
        return 0
    fi

    local detected
    detected="$(tmux display-message -p '#{socket_path}' 2>/dev/null || true)"
    if [[ -z "$detected" ]]; then
        die "No active tmux server found. Run inside tmux or start a tmux session."
    fi
    printf '%s' "$detected"
}

tmux_server_alive() {
    local socket="$1"
    [[ -n "$socket" && -S "$socket" ]] || return 1
    tmux_exec "$socket" list-sessions >/dev/null 2>&1
}

# session_id \t session_name \t window_id \t window_index \t pane_id \t pane_pipe
tmux_get_pane_info() {
    local socket="$1"
    local target="${2:-}"
    local fmt='#{session_id}	#{session_name}	#{window_id}	#{window_index}	#{pane_id}	#{pane_pipe}'

    if [[ -n "$target" ]]; then
        tmux_exec "$socket" display-message -t "$target" -p "$fmt" 2>/dev/null
    elif [[ -n "${TMUX_PANE:-}" ]]; then
        tmux_exec "$socket" display-message -t "$TMUX_PANE" -p "$fmt" 2>/dev/null
    else
        tmux_exec "$socket" display-message -p "$fmt" 2>/dev/null
    fi
}

tmux_current_pane_id() {
    local socket="$1"
    if [[ -n "${TMUX_PANE:-}" ]]; then
        tmux_exec "$socket" display-message -t "$TMUX_PANE" -p '#{pane_id}' 2>/dev/null
    else
        tmux_exec "$socket" display-message -p '#{pane_id}' 2>/dev/null
    fi
}

tmux_current_session_info() {
    local socket="$1"
    local fmt='#{session_id}	#{session_name}'
    if [[ -n "${TMUX_PANE:-}" ]]; then
        tmux_exec "$socket" display-message -t "$TMUX_PANE" -p "$fmt" 2>/dev/null
    else
        tmux_exec "$socket" display-message -p "$fmt" 2>/dev/null
    fi
}

tmux_list_window_panes() {
    local socket="$1"
    local window_target="$2"
    local session_prefix=""

    if [[ "$window_target" =~ ^[0-9]+$ && -n "${TMUX_PANE:-}" ]]; then
        local cur_sess
        cur_sess="$(tmux_exec "$socket" display-message -t "$TMUX_PANE" -p '#{session_id}' 2>/dev/null || true)"
        if [[ -n "$cur_sess" ]]; then
            session_prefix="${cur_sess}:"
        fi
    fi

    tmux_exec "$socket" list-panes -t "${session_prefix}${window_target}" -F '#{pane_id}' 2>/dev/null
}

tmux_list_session_panes() {
    local socket="$1"
    local session_target="${2:-}"

    if [[ -z "$session_target" && -n "${TMUX_PANE:-}" ]]; then
        session_target="$(tmux_exec "$socket" display-message -t "$TMUX_PANE" -p '#{session_id}' 2>/dev/null || true)"
    fi

    if [[ -n "$session_target" ]]; then
        tmux_exec "$socket" list-panes -s -t "$session_target" -F '#{pane_id}' 2>/dev/null
    else
        tmux_exec "$socket" list-panes -s -F '#{pane_id}' 2>/dev/null
    fi
}

tmux_list_all_panes() {
    local socket="$1"
    tmux_exec "$socket" list-panes -a -F '#{pane_id}	#{pane_pipe}' 2>/dev/null
}

# Start pipe-pane on a pane, streaming raw bytes through stream_writer.py
tmux_start_pipe_stream() {
    local socket="$1"
    local pane_id="$2"
    local stream_bin="$3"
    local start_mono_ns="$4"
    local writer_py="${TMLOG_LIB_DIR}/recorder/stream_writer.py"

    local cmd
    cmd="exec python3 $(sh_quote "$writer_py") $(sh_quote "$stream_bin") $(sh_quote "$start_mono_ns")"
    tmux_exec "$socket" pipe-pane -O -t "$pane_id" "$cmd"
}

tmux_stop_pipe_pane() {
    local socket="$1"
    local pane_id="$2"
    tmux_exec "$socket" pipe-pane -t "$pane_id"
}
