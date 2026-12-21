# shellcheck shell=bash
# lib/recorder/window.sh — Window-scope recording

recorder_start_window() {
    local socket="$1"
    local window_target="$2"
    local output_dir="$3"
    local custom_name="$4"

    local -a panes=()
    mapfile -t panes < <(tmux_list_window_panes "$socket" "$window_target")
    [[ ${#panes[@]} -gt 0 ]] || die "No panes found in window: $window_target"

    local first_info
    first_info="$(tmux_get_pane_info "$socket" "${panes[0]}")"
    local sess_id sess_name win_id win_idx _pid _pp
    IFS=$'\t' read -r sess_id sess_name win_id win_idx _pid _pp <<< "$first_info"

    ensure_dir_secure "$output_dir"
    bundle_allocate_dir "$output_dir" "window" "$win_idx" "${panes[0]}" "$custom_name"

    state_clear_vars
    REC_ID="$(state_next_id)"
    REC_MODE="window"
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

    events_start_monitor "$socket" "$sess_id" "$REC_BUNDLE_PATH" "$REC_START_MONO_NS" "window" "$win_id"
    state_save
}
