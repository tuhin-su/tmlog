# shellcheck shell=bash
# lib/format/streams.sh — Binary stream file helpers

streams_path_for_pane() {
    local bundle_path="$1"
    local pane_id="$2"
    printf '%s/streams/pane-%s.bin' "$bundle_path" "${pane_id#%}"
}

streams_rel_for_pane() {
    local pane_id="$1"
    printf 'streams/pane-%s.bin' "${pane_id#%}"
}

streams_init_file() {
    local stream_path="$1"
    if [[ ! -e "$stream_path" ]]; then
        create_file_secure "$stream_path" || die "Failed to create stream file: $stream_path"
    fi
}
