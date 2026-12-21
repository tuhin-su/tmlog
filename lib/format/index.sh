# shellcheck shell=bash
# lib/format/index.sh — Build playback index.json and validate .tmlog bundles

index_build() {
    local bundle_path="$1"
    [[ -d "$bundle_path" && -f "${bundle_path}/manifest.json" ]] || return 1

    local index_path="${bundle_path}/index.json"
    local tmp
    tmp="$(umask 077 && mktemp "${index_path}.tmp.XXXXXX")"

    python3 - "$bundle_path" "$tmp" <<'PYEOF'
import json, os, struct, sys

MAGIC = b"TMLOGSTR\x01\x00\x00\x00\x00\x00\x00\x00"
FRAME_HDR = struct.Struct("<QI")

bundle_path, out_tmp = sys.argv[1:3]
with open(os.path.join(bundle_path, "manifest.json"), "r", encoding="utf-8") as f:
    manifest = json.load(f)

max_ts_ms = int(manifest.get("duration_ms", 0))
stream_index = {}

for s in manifest.get("streams", []):
    pane_id = s["pane_id"]
    rel_file = s["file"]
    full_path = os.path.join(bundle_path, rel_file)
    keyframes = []
    total_frames = 0
    total_bytes = 0
    corrupted_tail = False

    if os.path.isfile(full_path):
        size = os.path.getsize(full_path)
        with open(full_path, "rb") as sf:
            hdr = sf.read(len(MAGIC))
            if hdr == MAGIC:
                offset = len(MAGIC)
                last_kf_ms = -5000
                while offset + FRAME_HDR.size <= size:
                    raw_hdr = sf.read(FRAME_HDR.size)
                    if len(raw_hdr) < FRAME_HDR.size:
                        corrupted_tail = True
                        break
                    ts_ms, length = FRAME_HDR.unpack(raw_hdr)
                    if offset + FRAME_HDR.size + length > size:
                        corrupted_tail = True
                        break
                    if ts_ms - last_kf_ms >= 1000:
                        keyframes.append({"ts_ms": ts_ms, "byte_offset": offset})
                        last_kf_ms = ts_ms
                    if ts_ms > max_ts_ms:
                        max_ts_ms = ts_ms
                    total_frames += 1
                    total_bytes += length
                    offset += FRAME_HDR.size + length
                    sf.seek(offset)

    stream_index[pane_id] = {
        "file": rel_file,
        "frames": total_frames,
        "payload_bytes": total_bytes,
        "corrupted_tail": corrupted_tail,
        "keyframes": keyframes,
    }

# Also scan events.jsonl & layouts.jsonl for max timestamp
for fname in ("events.jsonl", "layouts.jsonl"):
    fpath = os.path.join(bundle_path, fname)
    if os.path.isfile(fpath):
        with open(fpath, "r", encoding="utf-8", errors="replace") as ef:
            for line in ef:
                line = line.strip()
                if not line:
                    continue
                try:
                    ev = json.loads(line)
                    ts = int(ev.get("ts_ms", 0))
                    if ts > max_ts_ms:
                        max_ts_ms = ts
                except Exception:
                    pass

index_data = {
    "format": "tmlog-index",
    "version": 1,
    "duration_ms": max_ts_ms,
    "streams": stream_index,
}
with open(out_tmp, "w", encoding="utf-8") as f:
    json.dump(index_data, f, indent=2)
    f.write("\n")
PYEOF

    chmod 0600 -- "$tmp"
    mv -f -- "$tmp" "$index_path"
}

bundle_validate() {
    local bundle_path="$1"
    [[ -d "$bundle_path" ]] || die "Recording bundle not found: $bundle_path"
    [[ -f "${bundle_path}/manifest.json" ]] || die "Invalid .tmlog bundle (missing manifest.json): $bundle_path"
    python3 - "$bundle_path" <<'PYEOF'
import json, os, sys
bundle = sys.argv[1]
try:
    with open(os.path.join(bundle, "manifest.json"), "r", encoding="utf-8") as f:
        m = json.load(f)
    if m.get("format") != "tmlog":
        raise ValueError("Unsupported format")
except Exception as e:
    sys.stderr.write(f"[error] Invalid manifest.json in {bundle}: {e}\n")
    sys.exit(1)
PYEOF
}
