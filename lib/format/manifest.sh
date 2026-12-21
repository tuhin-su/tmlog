# shellcheck shell=bash
# lib/format/manifest.sh — .tmlog bundle creation and manifest.json management

# Allocate a unique .tmlog directory bundle in output_dir (0700)
bundle_allocate_dir() {
    local output_dir="$1"
    local mode="$2"
    local window_index="$3"
    local pane_id="$4"
    local custom_name="$5"

    local ts base
    ts="$(now_filename_ts)"
    if [[ -n "$custom_name" ]]; then
        base="${custom_name}-${ts}"
    else
        case "$mode" in
            full-session) base="session-${ts}" ;;
            window)       base="window-${window_index}-${ts}" ;;
            *)            base="pane-${pane_id#%}-${ts}" ;;
        esac
    fi

    local suffix=0
    local candidate_name candidate_path
    while true; do
        if [[ "$suffix" -eq 0 ]]; then
            candidate_name="${base}.tmlog"
        else
            candidate_name="${base}-${suffix}.tmlog"
        fi
        candidate_path="${output_dir}/${candidate_name}"

        if [[ ! -e "$candidate_path" ]]; then
            if (umask 077 && mkdir -- "$candidate_path") 2>/dev/null; then
                chmod 0700 -- "$candidate_path"
                (umask 077 && mkdir -p -- "${candidate_path}/streams")
                chmod 0700 -- "${candidate_path}/streams"
                create_file_secure "${candidate_path}/events.jsonl"
                create_file_secure "${candidate_path}/layouts.jsonl"
                ALLOC_BUNDLE_NAME="$candidate_name"
                ALLOC_BUNDLE_PATH="$candidate_path"
                return 0
            fi
        fi
        suffix=$((suffix + 1))
        [[ "$suffix" -gt 10000 ]] && die "Unable to allocate unique .tmlog bundle in $output_dir"
    done
}

# Initialize manifest.json inside bundle_path (0600)
manifest_init() {
    local bundle_path="$1"
    local manifest_path="${bundle_path}/manifest.json"
    local tmp
    tmp="$(umask 077 && mktemp "${manifest_path}.tmp.XXXXXX")"

    python3 - "$tmp" \
        "$REC_ID" \
        "$REC_SESSION_ID" \
        "$REC_SESSION" \
        "$REC_STARTED_AT" \
        "$REC_START_MONO_NS" \
        "$REC_MODE" \
        "$REC_OUTPUT_DIR" \
        "$REC_BUNDLE_NAME" \
        "$REC_NAME" <<'PYEOF'
import json, sys

tmp_path, rec_id, sess_id, sess_name, started_at, start_mono_ns, mode, out_dir, bundle_name, custom_name = sys.argv[1:11]
data = {
    "format": "tmlog",
    "version": 1,
    "recording_id": rec_id,
    "name": custom_name or None,
    "session_id": sess_id,
    "session": sess_name,
    "started_at": started_at,
    "ended_at": None,
    "start_monotonic_ns": int(start_mono_ns),
    "duration_ms": 0,
    "recording_mode": mode,
    "output_directory": out_dir,
    "bundle_name": bundle_name,
    "backend": "tmux-pipe-pane",
    "status": "recording",
    "stop_reason": None,
    "playback_supported": True,
    "playback_default_speed": 1.0,
    "windows": [],
    "panes": [],
    "streams": [],
}
with open(tmp_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
PYEOF

    chmod 0600 -- "$tmp"
    mv -f -- "$tmp" "$manifest_path"
}

# Register a window in manifest.json if not already present
manifest_add_window() {
    local bundle_path="$1"
    local win_id="$2"
    local win_idx="$3"
    local win_name="$4"
    local manifest_path="${bundle_path}/manifest.json"
    local tmp
    tmp="$(umask 077 && mktemp "${manifest_path}.tmp.XXXXXX")"

    python3 - "$manifest_path" "$tmp" "$win_id" "$win_idx" "$win_name" <<'PYEOF'
import json, sys
src, dst, win_id, win_idx, win_name = sys.argv[1:6]
with open(src, "r", encoding="utf-8") as f:
    data = json.load(f)
if not any(w.get("window_id") == win_id for w in data.get("windows", [])):
    data.setdefault("windows", []).append({
        "window_id": win_id,
        "window_index": int(win_idx) if win_idx.isdigit() else win_idx,
        "window_name": win_name,
    })
with open(dst, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
PYEOF

    chmod 0600 -- "$tmp"
    mv -f -- "$tmp" "$manifest_path"
}

# Register a pane and its stream file in manifest.json
manifest_add_pane_stream() {
    local bundle_path="$1"
    local win_id="$2"
    local win_idx="$3"
    local pane_id="$4"
    local pane_idx="$5"
    local stream_rel="$6"
    local width="$7"
    local height="$8"
    local manifest_path="${bundle_path}/manifest.json"
    local tmp
    tmp="$(umask 077 && mktemp "${manifest_path}.tmp.XXXXXX")"

    python3 - "$manifest_path" "$tmp" "$win_id" "$win_idx" "$pane_id" "$pane_idx" "$stream_rel" "$width" "$height" <<'PYEOF'
import json, sys
src, dst, win_id, win_idx, pane_id, pane_idx, stream_rel, w, h = sys.argv[1:10]
with open(src, "r", encoding="utf-8") as f:
    data = json.load(f)
if not any(p.get("pane_id") == pane_id for p in data.get("panes", [])):
    data.setdefault("panes", []).append({
        "pane_id": pane_id,
        "pane_index": int(pane_idx) if pane_idx.isdigit() else pane_idx,
        "window_id": win_id,
        "window_index": int(win_idx) if win_idx.isdigit() else win_idx,
        "initial_width": int(w) if w.isdigit() else 80,
        "initial_height": int(h) if h.isdigit() else 24,
    })
if not any(s.get("pane_id") == pane_id for s in data.get("streams", [])):
    data.setdefault("streams", []).append({
        "pane_id": pane_id,
        "window_id": win_id,
        "file": stream_rel,
        "encoding": "tmlog-stream-v1",
    })
with open(dst, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
PYEOF

    chmod 0600 -- "$tmp"
    mv -f -- "$tmp" "$manifest_path"
}

# Finalize manifest.json on stop or interruption
manifest_finalize() {
    local bundle_path="$1"
    local status="$2"
    local ended_at="$3"
    local stop_reason="$4"
    local manifest_path="${bundle_path}/manifest.json"
    [[ -f "$manifest_path" ]] || return 1

    local tmp
    tmp="$(umask 077 && mktemp "${manifest_path}.tmp.XXXXXX")"
    local now_ns
    now_ns="$(now_monotonic_ns)"

    python3 - "$manifest_path" "$tmp" "$status" "$ended_at" "$stop_reason" "$now_ns" <<'PYEOF'
import json, sys
src, dst, status, ended_at, stop_reason, now_ns = sys.argv[1:7]
with open(src, "r", encoding="utf-8") as f:
    data = json.load(f)
data["status"] = status
data["ended_at"] = ended_at
data["stop_reason"] = stop_reason or None
start_ns = int(data.get("start_monotonic_ns", 0))
if start_ns > 0:
    data["duration_ms"] = max(0, (int(now_ns) - start_ns) // 1_000_000)
with open(dst, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
PYEOF

    chmod 0600 -- "$tmp"
    mv -f -- "$tmp" "$manifest_path"
}

# Reopen manifest.json when joining/resuming an existing .tmlog bundle
manifest_resume() {
    local bundle_path="$1"
    local new_start_mono_ns="$2"
    local manifest_path="${bundle_path}/manifest.json"
    [[ -f "$manifest_path" ]] || return 1

    local tmp
    tmp="$(umask 077 && mktemp "${manifest_path}.tmp.XXXXXX")"

    python3 - "$manifest_path" "$tmp" "$new_start_mono_ns" <<'PYEOF'
import json, sys
src, dst, new_ns = sys.argv[1:4]
with open(src, "r", encoding="utf-8") as f:
    data = json.load(f)
data["status"] = "recording"
data["ended_at"] = None
data["stop_reason"] = None
data["start_monotonic_ns"] = int(new_ns)
with open(dst, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
PYEOF

    chmod 0600 -- "$tmp"
    mv -f -- "$tmp" "$manifest_path"
}
