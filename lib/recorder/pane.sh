# shellcheck shell=bash
# lib/recorder/pane.sh — Single-pane recording attachment & detachment

# Attach stream_writer.py via tmux pipe-pane to a single pane and register it in manifest
recorder_attach_pane() {
    local socket="$1"
    local pane_target="$2"
    local bundle_path="$3"
    local start_mono_ns="$4"

    local info
    info="$(tmux_get_pane_info "$socket" "$pane_target")" || die "Pane not found: $pane_target"
    [[ -n "$info" ]] || die "Pane not found: $pane_target"

    local sess_id sess_name win_id win_idx pane_id pane_pipe
    IFS=$'\t' read -r sess_id sess_name win_id win_idx pane_id pane_pipe <<< "$info"

    local existing_id
    if existing_id="$(state_find_active_by_pane "$socket" "$pane_id")"; then
        die "Pane $pane_id is already being recorded ($existing_id). Stop it first with: tmlog stop --pane $pane_id"
    fi

    if [[ "$pane_pipe" == "1" ]]; then
        die "Pane $pane_id already has an active tmux pipe-pane process outside tmlog"
    fi

    local extra
    extra="$(tmux_exec "$socket" display-message -t "$pane_id" -p '#{window_name}	#{pane_index}	#{pane_width}	#{pane_height}' 2>/dev/null)"
    local win_name pane_idx pw ph
    IFS=$'\t' read -r win_name pane_idx pw ph <<< "$extra"

    local stream_bin stream_rel
    stream_bin="$(streams_path_for_pane "$bundle_path" "$pane_id")"
    stream_rel="$(streams_rel_for_pane "$pane_id")"
    streams_init_file "$stream_bin"

    if ! tmux_start_pipe_stream "$socket" "$pane_id" "$stream_bin" "$start_mono_ns"; then
        die "Failed to start tmux pipe-pane on pane $pane_id"
    fi

    manifest_add_window "$bundle_path" "$win_id" "$win_idx" "$win_name"
    manifest_add_pane_stream "$bundle_path" "$win_id" "$win_idx" "$pane_id" "$pane_idx" "$stream_rel" "$pw" "$ph"

    ATTACHED_PANE_ID="$pane_id"
    ATTACHED_WIN_ID="$win_id"
    ATTACHED_WIN_IDX="$win_idx"
    ATTACHED_SESS_ID="$sess_id"
    ATTACHED_SESS_NAME="$sess_name"
}

# Capture a single-pane initial layout snapshot in layouts.jsonl
recorder_snapshot_single_pane() {
    local socket="$1"
    local pane_id="$2"
    local bundle_path="$3"

    local info
    info="$(tmux_exec "$socket" display-message -t "$pane_id" -p '#{window_id}	#{window_index}	#{window_name}	#{window_width}	#{window_height}	#{window_layout}	#{pane_index}	#{pane_width}	#{pane_height}	#{pane_left}	#{pane_top}' 2>/dev/null)"
    local wid widx wname ww wh wlayout pidx pw ph pleft ptop
    IFS=$'\t' read -r wid widx wname ww wh wlayout pidx pw ph pleft ptop <<< "$info"

    local layouts_path="${bundle_path}/layouts.jsonl"
    python3 - "$layouts_path" "$wid" "$widx" "$wname" "$ww" "$wh" "$wlayout" "$pane_id" "$pidx" "$pw" "$ph" "$pleft" "$ptop" "$(now_iso8601)" <<'PYEOF'
import json, os, sys
path, wid, widx, wname, ww, wh, wlayout, pid, pidx, pw, ph, pleft, ptop, ts = sys.argv[1:15]
snap = {
    "ts_ms": 0,
    "timestamp": ts,
    "type": "initial_layout",
    "active_window": wid,
    "active_pane": pid,
    "windows": {
        wid: {
            "window_id": wid,
            "window_index": int(widx) if widx.isdigit() else widx,
            "window_name": wname,
            "active": True,
            "width": int(ww) if ww.isdigit() else 80,
            "height": int(wh) if wh.isdigit() else 24,
            "layout": wlayout,
        }
    },
    "panes": {
        pid: {
            "window_id": wid,
            "window_index": int(widx) if widx.isdigit() else widx,
            "pane_id": pid,
            "pane_index": int(pidx) if pidx.isdigit() else pidx,
            "active": True,
            "width": int(pw) if pw.isdigit() else 80,
            "height": int(ph) if ph.isdigit() else 24,
            "left": int(pleft) if pleft.isdigit() else 0,
            "top": int(ptop) if ptop.isdigit() else 0,
        }
    },
}
fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
try:
    os.write(fd, (json.dumps(snap, separators=(",", ":")) + "\n").encode("utf-8"))
finally:
    os.close(fd)
PYEOF
}
