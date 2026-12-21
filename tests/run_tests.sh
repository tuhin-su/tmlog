#!/usr/bin/env bash
# tests/run_tests.sh — 22-scenario automated test suite for tmlog v2

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
TMLOG_BIN="${REPO_DIR}/bin/tmlog"

PASS_COUNT=0
FAIL_COUNT=0

TEST_ROOT="$(mktemp -d /tmp/tmlog-v2-tests.XXXXXX)"
chmod 0700 "$TEST_ROOT"

export TMUX_TMPDIR="${TEST_ROOT}/tmux-tmp"
mkdir -p "$TMUX_TMPDIR"
chmod 0700 "$TMUX_TMPDIR"

export TMLOG_STATE_DIR="${TEST_ROOT}/state"
export XDG_CONFIG_HOME="${TEST_ROOT}/config"
mkdir -p "$XDG_CONFIG_HOME"

SOCK="${TMUX_TMPDIR}/main.sock"
SOCK_DOOMED="${TMUX_TMPDIR}/doomed.sock"
SOCK_PLAY="${TMUX_TMPDIR}/play.sock"

cleanup() {
    tmux -S "$SOCK" kill-server 2>/dev/null || true
    tmux -S "$SOCK_DOOMED" kill-server 2>/dev/null || true
    tmux -S "$SOCK_PLAY" kill-server 2>/dev/null || true
    rm -rf -- "$TEST_ROOT"
}
trap cleanup EXIT

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '  [PASS] %s\n' "$1"
}

fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf '  [FAIL] %s\n' "$1" >&2
}

assert_eq() {
    local actual="$1" expected="$2" msg="$3"
    if [[ "$actual" == "$expected" ]]; then
        pass "$msg"
    else
        fail "$msg (expected '$expected', got '$actual')"
    fi
}

assert_file_mode() {
    local path="$1" expected_mode="$2" msg="$3"
    local actual_mode
    actual_mode="$(stat -c '%a' "$path" 2>/dev/null || echo missing)"
    assert_eq "$actual_mode" "$expected_mode" "$msg"
}

wait_for_stream_match() {
    local bin_path="$1" pattern="$2"
    local i
    for ((i = 0; i < 40; i++)); do
        if [[ -f "$bin_path" ]] && grep -aq -- "$pattern" "$bin_path" 2>/dev/null; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

wait_for_jsonl_event() {
    local jsonl_path="$1" event_name="$2"
    local i
    for ((i = 0; i < 40; i++)); do
        if [[ -f "$jsonl_path" ]] && grep -q "\"event\":\"${event_name}\"" "$jsonl_path" 2>/dev/null; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

run_tmlog_in_tmux() {
    local pane_id="$1"
    shift
    TMUX="${SOCK},1,0" TMUX_PANE="$pane_id" "$TMLOG_BIN" "$@"
}

printf 'Running tmlog v2 (22-scenario) test suite...\n\n'

# Start isolated main tmux server
tmux -f /dev/null -S "$SOCK" new-session -d -s "FailStation" -n "main" -x 120 -y 36 "bash --norc --noprofile"
PANE0="$(tmux -S "$SOCK" display-message -t FailStation:0.0 -p '#{pane_id}')"

# ---------------------------------------------------------------------------
# 1. Single-pane recording (--pane) + PWD preservation + permissions
# ---------------------------------------------------------------------------
DIR1="${TEST_ROOT}/investigation"
mkdir -p "$DIR1"
cd "$DIR1"
m1_json="$(run_tmlog_in_tmux "$PANE0" start --pane "$PANE0" --json)"
b1_name="$(printf '%s' "$m1_json" | jq -r '.bundle_name')"
b1_path="${DIR1}/${b1_name}"
assert_eq "$(printf '%s' "$m1_json" | jq -r '.output_directory')" "$DIR1" "1a. Single-pane output_directory matches PWD"
assert_eq "$(printf '%s' "$m1_json" | jq -r '.recording_mode')" "single-pane" "1b. Mode is single-pane"

tmux -S "$SOCK" send-keys -t "$PANE0" "echo SINGLE_PANE_OK" Enter
wait_for_stream_match "${b1_path}/streams/pane-${PANE0#%}.bin" "SINGLE_PANE_OK" \
    && pass "1c. Single-pane stream captured output" \
    || fail "1c. Single-pane stream missing output"

cd "${TEST_ROOT}"
run_tmlog_in_tmux "$PANE0" stop --quiet
assert_eq "$(jq -r '.status' "${b1_path}/manifest.json")" "stopped" "1d. Stopped from another directory & manifest finalized"
assert_file_mode "$b1_path" "700" "1e. Bundle directory permissions 0700"
assert_file_mode "${b1_path}/manifest.json" "600" "1f. manifest.json permissions 0600"
assert_file_mode "${b1_path}/streams/pane-${PANE0#%}.bin" "600" "1g. Stream binary permissions 0600"

# ---------------------------------------------------------------------------
# 2, 3, 4, 5, 6, 7, 8, 9, 10, 11. Full-session recording with splits,
# windows, dynamic panes, resize, window switch, ANSI colors
# ---------------------------------------------------------------------------
# Create vertical split, horizontal split, nested split, and second window
PANE_V="$(tmux -S "$SOCK" split-window -h -t "$PANE0" -P -F '#{pane_id}' "bash --norc --noprofile")"
PANE_H="$(tmux -S "$SOCK" split-window -v -t "$PANE0" -P -F '#{pane_id}' "bash --norc --noprofile")"
PANE_N="$(tmux -S "$SOCK" split-window -h -t "$PANE_V" -P -F '#{pane_id}' "bash --norc --noprofile")"
WIN2_PANE="$(tmux -S "$SOCK" new-window -t FailStation -n "ssh-win" -P -F '#{pane_id}' "bash --norc --noprofile")"
tmux -S "$SOCK" select-window -t FailStation:0

SESS_DIR="${TEST_ROOT}/full_session"
mkdir -p "$SESS_DIR"
cd "$SESS_DIR"

sess_json="$(run_tmlog_in_tmux "$PANE0" start --json)"
sess_bundle="${SESS_DIR}/$(printf '%s' "$sess_json" | jq -r '.bundle_name')"
assert_eq "$(printf '%s' "$sess_json" | jq -r '.recording_mode')" "full-session" "2a. Default 'tmlog start' uses full-session mode"
assert_eq "$(printf '%s' "$sess_json" | jq '.panes | length')" "5" "2-5. Full-session captured all 5 initial panes across splits & windows"

# Drive output in multiple panes + ANSI colors + simulated SSH/PTY output
tmux -S "$SOCK" send-keys -t "$PANE0" "echo P0_MASTER" Enter
tmux -S "$SOCK" send-keys -t "$PANE_V" "echo P_VERT_SPLIT" Enter
tmux -S "$SOCK" send-keys -t "$PANE_H" "echo P_HORIZ_SPLIT" Enter
tmux -S "$SOCK" send-keys -t "$PANE_N" "printf '\033[32mANSI_GREEN_NESTED\033[0m\n'" Enter
tmux -S "$SOCK" send-keys -t "$WIN2_PANE" "echo SSH_SIMULATED_BANNER" Enter

wait_for_stream_match "${sess_bundle}/streams/pane-${PANE0#%}.bin" "P0_MASTER" \
    || fail "Pre-check: P0_MASTER missing from pane-${PANE0#%}.bin"
wait_for_stream_match "${sess_bundle}/streams/pane-${PANE_V#%}.bin" "P_VERT_SPLIT" \
    || fail "Pre-check: P_VERT_SPLIT missing from pane-${PANE_V#%}.bin"
wait_for_stream_match "${sess_bundle}/streams/pane-${WIN2_PANE#%}.bin" "SSH_SIMULATED_BANNER" \
    || fail "Pre-check: SSH_SIMULATED_BANNER missing from pane-${WIN2_PANE#%}.bin"

# 6. Dynamic pane creation during recording
DYN_PANE="$(tmux -S "$SOCK" split-window -v -t "$WIN2_PANE" -P -F '#{pane_id}' "bash --norc --noprofile")"
wait_for_jsonl_event "${sess_bundle}/events.jsonl" "pane_created" \
    && pass "6a. Dynamic pane_created event logged" \
    || fail "6a. Dynamic pane_created event missing"

sleep 0.5
tmux -S "$SOCK" send-keys -t "$DYN_PANE" "echo DYNAMIC_PANE_OUT" Enter
if wait_for_stream_match "${sess_bundle}/streams/pane-${DYN_PANE#%}.bin" "DYNAMIC_PANE_OUT"; then
    pass "6b. Dynamically created pane auto-attached and recorded"
else
    fail "6b. Dynamically created pane stream missing output (pane=$DYN_PANE, size=$(stat -c '%s' "${sess_bundle}/streams/pane-${DYN_PANE#%}.bin" 2>/dev/null || echo missing))"
fi

# 8. Window switching
tmux -S "$SOCK" select-window -t FailStation:1
wait_for_jsonl_event "${sess_bundle}/events.jsonl" "window_switched" \
    && pass "8. window_switched event logged" \
    || fail "8. window_switched event missing"

# 9. Pane resizing, window rename & zoom
tmux -S "$SOCK" resize-pane -t "$WIN2_PANE" -y 10
wait_for_jsonl_event "${sess_bundle}/events.jsonl" "layout_changed" \
    && pass "9a. layout_changed event logged on resize" \
    || fail "9a. layout_changed event missing"
wait_for_jsonl_event "${sess_bundle}/events.jsonl" "pane_resized" \
    && pass "9b. pane_resized (position & size) event logged" \
    || fail "9b. pane_resized event missing"

tmux -S "$SOCK" rename-window -t "$WIN2_PANE" "renamed-ssh"
wait_for_jsonl_event "${sess_bundle}/events.jsonl" "window_renamed" \
    && pass "9c. window_renamed event logged" \
    || fail "9c. window_renamed event missing"

tmux -S "$SOCK" resize-pane -Z -t "$WIN2_PANE"
wait_for_jsonl_event "${sess_bundle}/events.jsonl" "window_zoomed" \
    && pass "9d. window_zoomed event logged" \
    || fail "9d. window_zoomed event missing"
tmux -S "$SOCK" resize-pane -Z -t "$WIN2_PANE"

# 7. Dynamic pane deletion
tmux -S "$SOCK" kill-pane -t "$DYN_PANE"
wait_for_jsonl_event "${sess_bundle}/events.jsonl" "pane_closed" \
    && pass "7. pane_closed event logged on pane deletion" \
    || fail "7. pane_closed event missing"

# Verify ANSI colors in stream
wait_for_stream_match "${sess_bundle}/streams/pane-${PANE_N#%}.bin" $'\x1b\\[32mANSI_GREEN_NESTED\x1b\\[0m' \
    && pass "11. ANSI color sequences preserved in binary stream" \
    || fail "11. ANSI color sequences missing"

run_tmlog_in_tmux "$PANE0" stop --session --quiet
assert_eq "$(jq -r '.status' "${sess_bundle}/manifest.json")" "stopped" "Session recording stopped cleanly"

# ---------------------------------------------------------------------------
# 12, 13, 14, 15. Playback speeds (1x, 2x, 3x, 0.5x)
# ---------------------------------------------------------------------------
# Build a controlled timing bundle (0ms -> 800ms) to verify speed scaling
TIMED_BUNDLE="${TEST_ROOT}/timed.tmlog"
mkdir -p "${TIMED_BUNDLE}/streams"
python3 - "$TIMED_BUNDLE" <<'PYEOF'
import json, os, struct
MAGIC = b"TMLOGSTR\x01\x00\x00\x00\x00\x00\x00\x00"
HDR = struct.Struct("<QI")
b = os.sys.argv[1]
manifest = {
    "format": "tmlog", "version": 1, "recording_id": "rec-900",
    "session": "TimedTest", "started_at": "2026-12-21T00:00:00",
    "ended_at": "2026-12-21T00:00:01", "duration_ms": 800,
    "recording_mode": "single-pane", "playback_supported": True,
    "windows": [{"window_id": "@0", "window_index": 0, "window_name": "main"}],
    "panes": [{"pane_id": "%0", "pane_index": 0, "window_id": "@0", "window_index": 0}],
    "streams": [{"pane_id": "%0", "window_id": "@0", "file": "streams/pane-%0.bin", "encoding": "tmlog-stream-v1"}],
}
with open(os.path.join(b, "manifest.json"), "w") as f:
    json.dump(manifest, f)
with open(os.path.join(b, "streams", "pane-%0.bin"), "wb") as f:
    f.write(MAGIC)
    f.write(HDR.pack(0, len(b"FRAME_A\n")) + b"FRAME_A\n")
    f.write(HDR.pack(800, len(b"FRAME_B\n")) + b"FRAME_B\n")
PYEOF

t_1x="$(python3 -c '
import subprocess, time, sys
t0 = time.monotonic()
out = subprocess.check_output([sys.argv[1], "-f", sys.argv[2], "--playback", "1x", "--no-interactive"])
dt = time.monotonic() - t0
assert b"FRAME_A" in out and b"FRAME_B" in out
print(f"{dt:.3f}")
' "$TMLOG_BIN" "$TIMED_BUNDLE")"

t_2x="$(python3 -c '
import subprocess, time, sys
t0 = time.monotonic()
out = subprocess.check_output([sys.argv[1], "-f", sys.argv[2], "--playback", "2x", "--no-interactive"])
dt = time.monotonic() - t0
assert b"FRAME_A" in out and b"FRAME_B" in out
print(f"{dt:.3f}")
' "$TMLOG_BIN" "$TIMED_BUNDLE")"

t_3x="$(python3 -c '
import subprocess, time, sys
t0 = time.monotonic()
out = subprocess.check_output([sys.argv[1], "-f", sys.argv[2], "--playback", "3x", "--no-interactive"])
dt = time.monotonic() - t0
assert b"FRAME_A" in out and b"FRAME_B" in out
print(f"{dt:.3f}")
' "$TMLOG_BIN" "$TIMED_BUNDLE")"

t_half="$(python3 -c '
import subprocess, time, sys
t0 = time.monotonic()
out = subprocess.check_output([sys.argv[1], "-f", sys.argv[2], "--playback", "0.5x", "--no-interactive"])
dt = time.monotonic() - t0
assert b"FRAME_A" in out and b"FRAME_B" in out
print(f"{dt:.3f}")
' "$TMLOG_BIN" "$TIMED_BUNDLE")"

python3 - "$t_1x" "$t_2x" "$t_3x" "$t_half" <<'PYEOF'
import sys
t1, t2, t3, th = map(float, sys.argv[1:5])
assert 0.65 <= t1 <= 1.2, f"1x timing out of range: {t1}"
assert 0.25 <= t2 <= 0.65, f"2x timing out of range: {t2}"
assert 0.15 <= t3 <= 0.50, f"3x timing out of range: {t3}"
assert 1.35 <= th <= 2.2, f"0.5x timing out of range: {th}"
PYEOF
pass "12-15. Playback speed scaling verified (1x=${t_1x}s, 2x=${t_2x}s, 3x=${t_3x}s, 0.5x=${t_half}s)"

# ---------------------------------------------------------------------------
# 16 & 17. Interactive Pause/Resume, Rewind/Fast-forward, Quit via real PTY
# ---------------------------------------------------------------------------
# Launch single-terminal playback inside a tmux pane so stdin is a real TTY
tmux -f /dev/null -S "$SOCK_PLAY" new-session -d -s "ControlTest" -x 100 -y 30 \
    "$TMLOG_BIN playback '$TIMED_BUNDLE' --speed 0.25x"
sleep 0.2
tmux -S "$SOCK_PLAY" send-keys -t ControlTest " "   # Pause
sleep 0.15
cap_pause="$(tmux -S "$SOCK_PLAY" capture-pane -t ControlTest -p)"
[[ "$cap_pause" == *"PAUSED"* ]] && pass "16a. Interactive Space pauses playback" || fail "16a. Expected PAUSED in capture"
tmux -S "$SOCK_PLAY" send-keys -t ControlTest " "   # Resume
tmux -S "$SOCK_PLAY" send-keys -t ControlTest Right # Fast-forward
tmux -S "$SOCK_PLAY" send-keys -t ControlTest Left  # Rewind
tmux -S "$SOCK_PLAY" send-keys -t ControlTest End   # Jump to end
sleep 0.15
cap_end="$(tmux -S "$SOCK_PLAY" capture-pane -t ControlTest -p)"
[[ "$cap_end" == *"FRAME_B"* ]] && pass "17. Interactive seek/End reached FRAME_B" || fail "17. Seek/End failed"
tmux -S "$SOCK_PLAY" send-keys -t ControlTest "q"   # Quit

# ---------------------------------------------------------------------------
# 18. Timestamp seeking (--start / --end)
# ---------------------------------------------------------------------------
seek_out="$("$TMLOG_BIN" playback "$TIMED_BUNDLE" --start 00:00:00 --end 00:00:01 --no-interactive)"
[[ "$seek_out" == *"FRAME_A"* && "$seek_out" == *"FRAME_B"* ]] \
    && pass "18. Timestamp seeking (--start / --end) works" \
    || fail "18. Timestamp seeking failed"

# ---------------------------------------------------------------------------
# 19. Full-session tmux layout reconstruction
# ---------------------------------------------------------------------------
# Run full-session playback targeting isolated SOCK_PLAY with --keep-session
tmux -f /dev/null -S "$SOCK_PLAY" new-session -d -s "Holder" "sleep 30"
play_out="$("$TMLOG_BIN" playback "$sess_bundle" --speed 10x --tmux-socket "$SOCK_PLAY" --no-interactive --keep-session)"
play_sess="$(printf '%s' "$play_out" | awk '/Playback tmux session:/{print $4}')"
if [[ -n "$play_sess" ]]; then
    win_cnt="$(tmux -S "$SOCK_PLAY" list-windows -t "$play_sess" | wc -l)"
    pane_cnt="$(tmux -S "$SOCK_PLAY" list-panes -s -t "$play_sess" | wc -l)"
    [[ "$win_cnt" -eq 2 && "$pane_cnt" -ge 4 ]] \
        && pass "19a. Full-session playback reconstructed 2 windows and $pane_cnt split panes" \
        || fail "19a. Unexpected reconstructed geometry: windows=$win_cnt panes=$pane_cnt"

    # Verify recorded text actually rendered into reconstructed panes
    all_cap=""
    while IFS= read -r rp; do
        all_cap+="$(tmux -S "$SOCK_PLAY" capture-pane -t "$rp" -p)"$'\n'
    done < <(tmux -S "$SOCK_PLAY" list-panes -s -t "$play_sess" -F '#{pane_id}')

    if [[ "$all_cap" == *"P0_MASTER"* && "$all_cap" == *"P_VERT_SPLIT"* && "$all_cap" == *"SSH_SIMULATED_BANNER"* ]]; then
        pass "19b. Synchronized multi-pane output rendered into reconstructed tmux panes"
    else
        fail "19b. Reconstructed panes missing expected recorded output (P0=$([[ "$all_cap" == *"P0_MASTER"* ]] && echo ok || echo no), PV=$([[ "$all_cap" == *"P_VERT_SPLIT"* ]] && echo ok || echo no), SSH=$([[ "$all_cap" == *"SSH_SIMULATED_BANNER"* ]] && echo ok || echo no))"
    fi
    tmux -S "$SOCK_PLAY" kill-session -t "$play_sess" 2>/dev/null || true
else
    fail "19. Failed to start full-session playback"
fi

# ---------------------------------------------------------------------------
# 20. Large recording file (>150KB)
# ---------------------------------------------------------------------------
LARGE_BUNDLE="${TEST_ROOT}/large.tmlog"
cp -r "$TIMED_BUNDLE" "$LARGE_BUNDLE"
python3 - "$LARGE_BUNDLE" <<'PYEOF'
import os, struct, sys
MAGIC = b"TMLOGSTR\x01\x00\x00\x00\x00\x00\x00\x00"
HDR = struct.Struct("<QI")
p = os.path.join(sys.argv[1], "streams", "pane-%0.bin")
with open(p, "wb") as f:
    f.write(MAGIC)
    chunk = b"X" * 4096
    for i in range(40):
        f.write(HDR.pack(i, len(chunk)) + chunk)
PYEOF
large_bytes="$("$TMLOG_BIN" playback "$LARGE_BUNDLE" --speed 10x --no-interactive | wc -c)"
[[ "$large_bytes" -ge 163840 ]] \
    && pass "20. Large recording (>160KB) replayed completely ($large_bytes bytes)" \
    || fail "20. Large recording truncated ($large_bytes bytes)"

# ---------------------------------------------------------------------------
# 21. Corrupted recording recovery (truncated trailing frame)
# ---------------------------------------------------------------------------
CORRUPT_BUNDLE="${TEST_ROOT}/corrupt.tmlog"
cp -r "$TIMED_BUNDLE" "$CORRUPT_BUNDLE"
printf '\x01\x00\x00\x00\x00\x00\x00\x00\xff\x00\x00\x00TRUNC' >> "${CORRUPT_BUNDLE}/streams/pane-%0.bin"
corrupt_out="$("$TMLOG_BIN" playback "$CORRUPT_BUNDLE" --speed 10x --no-interactive)"
[[ "$corrupt_out" == *"FRAME_A"* && "$corrupt_out" == *"FRAME_B"* ]] \
    && pass "21. Corrupted trailing frame recovered cleanly without crash" \
    || fail "21. Corrupted recording recovery failed"

# ---------------------------------------------------------------------------
# 22. Tmux server termination recovery
# ---------------------------------------------------------------------------
tmux -f /dev/null -S "$SOCK_DOOMED" new-session -d -s "Doomed" "bash --norc --noprofile"
PANE_DOOMED="$(tmux -S "$SOCK_DOOMED" display-message -t Doomed:0.0 -p '#{pane_id}')"
DOOMED_DIR="${TEST_ROOT}/doomed"
mkdir -p "$DOOMED_DIR"
cd "$DOOMED_DIR"
doomed_id="$(TMUX="${SOCK_DOOMED},2,0" TMUX_PANE="$PANE_DOOMED" "$TMLOG_BIN" start --json | jq -r '.recording_id')"
tmux -S "$SOCK_DOOMED" kill-server
"$TMLOG_BIN" status --quiet
assert_eq "$("$TMLOG_BIN" show "$doomed_id" --json | jq -r '.status')" "interrupted" "22a. Terminated server marked interrupted"
assert_eq "$("$TMLOG_BIN" show "$doomed_id" --json | jq -r '.stop_reason')" "server_terminated" "22b. Stop reason is server_terminated"

# ---------------------------------------------------------------------------
# 23. Join existing stopped session, show last layout & output, append new work
# ---------------------------------------------------------------------------
join_json="$("$TMLOG_BIN" join "$sess_bundle" --tmux-socket "$SOCK" --detach --json)"
assert_eq "$(printf '%s' "$join_json" | jq -r '.status')" "recording" "23a. Join reopened bundle status to recording"
join_sess="$(tmux -S "$SOCK" list-sessions -F '#{session_name}' | grep '^tmlog-join-' | head -n 1)"
if [[ -n "$join_sess" ]]; then
    j_wins="$(tmux -S "$SOCK" list-windows -t "$join_sess" | wc -l)"
    j_panes="$(tmux -S "$SOCK" list-panes -s -t "$join_sess" | wc -l)"
    [[ "$j_wins" -eq 2 && "$j_panes" -eq 5 ]] \
        && pass "23b. Joined session restored last layout ($j_wins windows, $j_panes panes)" \
        || fail "23b. Joined session layout mismatch: windows=$j_wins panes=$j_panes"

    j_cap=""
    while IFS= read -r jp; do
        j_cap+="$(tmux -S "$SOCK" capture-pane -t "$jp" -p)"$'\n'
    done < <(tmux -S "$SOCK" list-panes -s -t "$join_sess" -F '#{pane_id}')
    [[ "$j_cap" == *"P0_MASTER"* && "$j_cap" == *"SSH_SIMULATED_BANNER"* ]] \
        && pass "23c. Joined panes displayed previous terminal output" \
        || fail "23c. Joined panes missing previous terminal output"

    first_jp="$(tmux -S "$SOCK" list-panes -s -t "$join_sess" -F '#{pane_id}' | head -n 1)"
    tmux -S "$SOCK" send-keys -t "$first_jp" "echo JOIN_APPENDED_WORK" Enter
    sleep 0.4
    TMUX="${SOCK},1,0" TMUX_PANE="$first_jp" "$TMLOG_BIN" stop --session --quiet
    assert_eq "$(jq -r '.status' "${sess_bundle}/manifest.json")" "stopped" "23d. Joined session stopped cleanly"

    comb_out="$("$TMLOG_BIN" playback "$sess_bundle" --mode single --pane "$PANE0" --speed 10x --no-interactive)"
    [[ "$comb_out" == *"P0_MASTER"* && "$comb_out" == *"JOIN_APPENDED_WORK"* ]] \
        && pass "23e. Combined bundle replays both original and appended work" \
        || fail "23e. Combined bundle missing original or appended output"
else
    fail "23. Failed to create joined tmux session"
fi

# ---------------------------------------------------------------------------
# 24. Markdown chronological report export (--report)
# ---------------------------------------------------------------------------
REPORT_MD="${TEST_ROOT}/investigation_report.md"
"$TMLOG_BIN" -f "$sess_bundle" --report "$REPORT_MD" --quiet
assert_file_mode "$REPORT_MD" "600" "24a. Report Markdown file created with 0600 permissions"
python3 - "$REPORT_MD" <<'PYEOF'
import sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    md = f.read()
assert "# tmlog Session Report:" in md, "Missing report title"
assert "## Chronological Timeline" in md, "Missing timeline section"
assert "\x1b[" not in md, "ANSI escape codes were not stripped"
p_orig = md.find("P0_MASTER")
p_ansi = md.find("ANSI_GREEN_NESTED")
p_join = md.find("JOIN_APPENDED_WORK")
assert p_orig != -1 and p_ansi != -1 and p_join != -1, "Missing expected commands/output in report"
assert p_orig < p_join, f"Chronological order wrong: {p_orig} vs {p_join}"
PYEOF
pass "24b. Report contains ANSI-cleaned commands/outputs in chronological timestamp order"

printf '\nResults: %d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
[[ "$FAIL_COUNT" -eq 0 ]]
