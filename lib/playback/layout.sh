# shellcheck shell=bash
# lib/playback/layout.sh — Layout inspection helpers for playback

playback_resolve_tmux_socket() {
    local sock=""
    sock="$(tmux_current_socket)"
    if [[ -z "$sock" ]]; then
        sock="$(tmux display-message -p '#{socket_path}' 2>/dev/null || true)"
    fi
    printf '%s' "$sock"
}
