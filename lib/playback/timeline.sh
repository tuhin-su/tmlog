# shellcheck shell=bash
# lib/playback/timeline.sh — Speed and timestamp parsing for playback

playback_parse_speed() {
    local raw="$1"
    local val="${raw%x}"
    val="${val%X}"
    case "$val" in
        0.25|0.5|1|1.0|2|2.0|3|3.0|5|5.0|10|10.0)
            printf '%s' "$val"
            ;;
        *)
            die_usage "Unsupported playback speed '$raw'. Supported: 0.25x, 0.5x, 1x, 2x, 3x, 5x, 10x"
            ;;
    esac
}

# Parse HH:MM:SS, MM:SS, or SS into milliseconds
playback_parse_timestamp_ms() {
    local ts="$1"
    if [[ "$ts" =~ ^([0-9]+):([0-9]{2}):([0-9]{2})$ ]]; then
        local h=$((10#${BASH_REMATCH[1]}))
        local m=$((10#${BASH_REMATCH[2]}))
        local s=$((10#${BASH_REMATCH[3]}))
        printf '%d' $(( (h * 3600 + m * 60 + s) * 1000 ))
    elif [[ "$ts" =~ ^([0-9]+):([0-9]{2})$ ]]; then
        local m=$((10#${BASH_REMATCH[1]}))
        local s=$((10#${BASH_REMATCH[2]}))
        printf '%d' $(( (m * 60 + s) * 1000 ))
    elif [[ "$ts" =~ ^[0-9]+$ ]]; then
        printf '%d' $(( 10#$ts * 1000 ))
    else
        die_usage "Invalid timestamp format '$ts' (use HH:MM:SS, MM:SS, or seconds)"
    fi
}
