# shellcheck shell=bash
# lib/recorder/join.sh — Join an existing stopped .tmlog session and append to it

cmd_join() {
    local target_arg=""
    local detach=0
    local tmux_socket=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --detach|-d) detach=1; shift ;;
            --tmux-socket)
                [[ -n "${2:-}" ]] || die_usage "--tmux-socket requires a socket path"
                tmux_socket="$2"
                shift 2
                ;;
            --json)    TMLOG_JSON=1; shift ;;
            --quiet)   TMLOG_QUIET=1; shift ;;
            --verbose) TMLOG_VERBOSE=1; shift ;;
            -h|--help) cmd_help; return 0 ;;
            -*) die_usage "Unknown option for 'join': $1" ;;
            *)
                if [[ -z "$target_arg" ]]; then
                    target_arg="$1"
                else
                    die_usage "Unexpected argument for 'join': $1"
                fi
                shift
                ;;
        esac
    done

    [[ -n "$target_arg" ]] || die_usage "join requires a .tmlog path or recording ID (e.g. rec-001)"

    state_lock_acquire
    trap 'state_lock_release' RETURN
    state_reconcile

    local bundle_path=""
    local existing_rec_id=""
    if [[ "$target_arg" =~ ^rec-[0-9]+$ ]] && state_load "$target_arg"; then
        bundle_path="$REC_BUNDLE_PATH"
        existing_rec_id="$REC_ID"
    else
        bundle_path="$(resolve_abs_path "$target_arg" "$INVOKING_PWD")"
    fi

    bundle_validate "$bundle_path"

    # Check if already recording
    local rec_status prev_dur_ms orig_rec_id rec_mode
    IFS=$'\t' read -r rec_status prev_dur_ms orig_rec_id rec_mode < <(
        python3 - "$bundle_path" <<'PYEOF'
import json, os, sys
b = sys.argv[1]
with open(os.path.join(b, "manifest.json"), "r", encoding="utf-8") as f:
    m = json.load(f)
dur = int(m.get("duration_ms", 0))
idx_p = os.path.join(b, "index.json")
if os.path.isfile(idx_p):
    try:
        with open(idx_p, "r", encoding="utf-8") as f:
            dur = max(dur, int(json.load(f).get("duration_ms", 0)))
    except Exception:
        pass
print(f"{m.get('status','')}\t{dur}\t{m.get('recording_id','')}\t{m.get('recording_mode','full-session')}")
PYEOF
    )

    if [[ "$rec_status" == "recording" ]]; then
        die "Recording '$bundle_path' is already active. Stop it first before joining."
    fi

    # Resolve or start tmux server
    if [[ -z "$tmux_socket" ]]; then
        tmux_socket="$(tmux_current_socket)"
        if [[ -z "$tmux_socket" ]]; then
            tmux_socket="$(tmux display-message -p '#{socket_path}' 2>/dev/null || true)"
        fi
    fi

    # Calculate monotonic origin so new chunks/events append seamlessly after prev_dur_ms
    local now_ns resume_mono_ns
    now_ns="$(now_monotonic_ns)"
    resume_mono_ns=$(( now_ns - (prev_dur_ms * 1000000) ))

    local join_py="${TMLOG_LIB_DIR}/recorder/join_session.py"
    local dump_py="${TMLOG_LIB_DIR}/format/dump_stream.py"
    local writer_py="${TMLOG_LIB_DIR}/recorder/stream_writer.py"

    local join_info
    join_info="$(python3 "$join_py" "$tmux_socket" "$bundle_path" "$dump_py" "$writer_py" "$resume_mono_ns")" \
        || die "Failed to restore session from $bundle_path"

    if [[ -z "$tmux_socket" ]]; then
        tmux_socket="$(tmux display-message -p '#{socket_path}' 2>/dev/null || true)"
    fi

    local live_sess_id live_sess_name live_win_id live_win_idx live_panes_csv
    IFS=$'\t' read -r live_sess_id live_sess_name live_win_id live_win_idx live_panes_csv < <(
        python3 - "$join_info" <<'PYEOF'
import json, sys
d = json.loads(sys.argv[1])
print(f"{d['session_id']}\t{d['session_name']}\t{d['first_window_id']}\t{d['first_window_index']}\t{','.join(d['panes'])}")
PYEOF
    )

    local primary_pane="${live_panes_csv%%,*}"

    # Reuse existing state ID if present, otherwise allocate a new one
    if [[ -n "$existing_rec_id" ]] && state_load "$existing_rec_id"; then
        :
    elif [[ -n "$orig_rec_id" ]] && state_load "$orig_rec_id"; then
        :
    else
        state_clear_vars
        REC_ID="$(state_next_id)"
        REC_MODE="full-session"
        REC_OUTPUT_DIR="$(dirname -- "$bundle_path")"
        REC_BUNDLE_NAME="$(basename -- "$bundle_path")"
        REC_BUNDLE_PATH="$bundle_path"
        REC_STARTED_AT="$(now_iso8601)"
    fi

    REC_TMUX_SERVER="$tmux_socket"
    REC_SESSION_ID="$live_sess_id"
    REC_SESSION="$live_sess_name"
    REC_WINDOW_ID="$live_win_id"
    REC_WINDOW_INDEX="$live_win_idx"
    REC_PANE_ID="$primary_pane"
    REC_PANES_ACTIVE="$live_panes_csv"
    REC_START_MONO_NS="$resume_mono_ns"
    REC_STOPPED_AT=""
    REC_STOP_REASON=""
    REC_STATUS="recording"

    manifest_resume "$bundle_path" "$resume_mono_ns"
    events_start_monitor "$tmux_socket" "$live_sess_id" "$bundle_path" "$resume_mono_ns" "full-session"
    state_save

    # Release lock before attaching interactively
    state_lock_release
    trap - RETURN

    if [[ "$detach" -eq 1 ]]; then
        if [[ "$TMLOG_JSON" -eq 1 ]]; then
            cat "${bundle_path}/manifest.json"
        elif [[ "$TMLOG_QUIET" -ne 1 ]]; then
            printf '[+] Joined and resumed recording in %s\n' "$live_sess_name"
            printf 'Bundle : %s\n' "$bundle_path"
            printf 'Attach : tmux attach-session -t %s\n' "$live_sess_name"
        fi
        return 0
    fi

    if [[ -n "${TMUX:-}" ]]; then
        tmux_exec "$tmux_socket" switch-client -t "$live_sess_name"
    else
        tmux_exec "$tmux_socket" attach-session -t "$live_sess_name"
    fi
}
