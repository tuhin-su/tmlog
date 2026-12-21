# shellcheck shell=bash
# lib/playback/renderer.sh — Invoke player.py for single-terminal or full-session playback

playback_run_player() {
    local bundle_path="$1"
    local speed="$2"
    local start_ms="$3"
    local end_ms="$4"
    local pane_filter="$5"
    local window_filter="$6"
    local mode="$7"
    local tmux_socket="$8"
    local no_interactive="$9"
    local keep_session="${10}"

    local player_py="${TMLOG_LIB_DIR}/playback/player.py"
    local -a cmd=(python3 "$player_py" "$bundle_path" --speed "$speed" --start-ms "$start_ms" --mode "$mode")

    [[ -n "$end_ms" ]] && cmd+=(--end-ms "$end_ms")
    [[ -n "$pane_filter" ]] && cmd+=(--pane "$pane_filter")
    [[ -n "$window_filter" ]] && cmd+=(--window "$window_filter")
    [[ -n "$tmux_socket" ]] && cmd+=(--tmux-socket "$tmux_socket")
    [[ "$no_interactive" -eq 1 ]] && cmd+=(--no-interactive)
    [[ "$keep_session" -eq 1 ]] && cmd+=(--keep-session)

    "${cmd[@]}"
}
