# shellcheck shell=bash
# lib/playback/engine.sh — Playback CLI command handler

cmd_playback() {
    local bundle_arg=""
    local speed="1"
    local start_ms="0"
    local end_ms=""
    local pane_filter=""
    local window_filter=""
    local mode="auto"
    local tmux_socket=""
    local no_interactive=0
    local keep_session=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --speed)
                [[ -n "${2:-}" ]] || die_usage "--speed requires a value (e.g. 2x)"
                speed="$(playback_parse_speed "$2")"
                shift 2
                ;;
            --start)
                [[ -n "${2:-}" ]] || die_usage "--start requires a timestamp (e.g. 00:05:00)"
                start_ms="$(playback_parse_timestamp_ms "$2")"
                shift 2
                ;;
            --end)
                [[ -n "${2:-}" ]] || die_usage "--end requires a timestamp (e.g. 00:15:00)"
                end_ms="$(playback_parse_timestamp_ms "$2")"
                shift 2
                ;;
            --pane)
                [[ -n "${2:-}" ]] || die_usage "--pane requires a PANE_ID"
                pane_filter="$2"
                shift 2
                ;;
            --window)
                [[ -n "${2:-}" ]] || die_usage "--window requires a WINDOW_INDEX"
                window_filter="$2"
                shift 2
                ;;
            --mode)
                [[ -n "${2:-}" ]] || die_usage "--mode requires auto|single|session"
                mode="$2"
                shift 2
                ;;
            --tmux-socket)
                [[ -n "${2:-}" ]] || die_usage "--tmux-socket requires a socket path"
                tmux_socket="$2"
                shift 2
                ;;
            --no-interactive)
                no_interactive=1
                shift
                ;;
            --keep-session)
                keep_session=1
                shift
                ;;
            -h|--help)
                cmd_help
                return 0
                ;;
            -*)
                die_usage "Unknown option for 'playback': $1"
                ;;
            *)
                if [[ -z "$bundle_arg" ]]; then
                    bundle_arg="$1"
                else
                    die_usage "Unexpected argument for 'playback': $1"
                fi
                shift
                ;;
        esac
    done

    [[ -n "$bundle_arg" ]] || die_usage "Playback requires a .tmlog recording path"

    local bundle_path
    bundle_path="$(resolve_abs_path "$bundle_arg" "$INVOKING_PWD")"
    bundle_validate "$bundle_path"

    if [[ -z "$tmux_socket" ]]; then
        tmux_socket="$(playback_resolve_tmux_socket)"
    fi

    playback_run_player \
        "$bundle_path" "$speed" "$start_ms" "$end_ms" \
        "$pane_filter" "$window_filter" "$mode" "$tmux_socket" \
        "$no_interactive" "$keep_session"
}
