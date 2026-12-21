# shellcheck shell=bash
# lib/core/utils.sh — Common utility functions for tmlog

TMLOG_VERSION="2.0.0"

# Global verbosity & output flags (set by CLI)
TMLOG_QUIET="${TMLOG_QUIET:-0}"
TMLOG_VERBOSE="${TMLOG_VERBOSE:-0}"
TMLOG_JSON="${TMLOG_JSON:-0}"

log_info() {
    [[ "$TMLOG_QUIET" -eq 1 ]] && return 0
    printf '%s\n' "$*"
}

log_verbose() {
    [[ "$TMLOG_VERBOSE" -eq 1 && "$TMLOG_QUIET" -eq 0 ]] || return 0
    printf '[debug] %s\n' "$*" >&2
}

log_warn() {
    [[ "$TMLOG_QUIET" -eq 1 ]] && return 0
    printf '[!] %s\n' "$*" >&2
}

log_error() {
    printf '[error] %s\n' "$*" >&2
}

die() {
    log_error "$*"
    exit 1
}

die_usage() {
    log_error "$*"
    exit 2
}

# POSIX-sh single-quote escaping for safe embedding in `sh -c` commands
sh_quote() {
    local s="$1"
    s="${s//\'/\'\\\'\'}"
    printf "'%s'" "$s"
}

# JSON string escaping (pure Bash)
json_escape() {
    local s="$1"
    local out=""
    local i ch
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\t'/\\t}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\n'/\\n}"
    local len=${#s}
    for ((i = 0; i < len; i++)); do
        ch="${s:i:1}"
        if [[ "$ch" < $'\x20' ]]; then
            printf -v ch '\\u%04x' "'$ch"
        fi
        out+="$ch"
    done
    printf '"%s"' "$out"
}

# Resolve a path to an absolute canonical path without requiring the leaf to exist
resolve_abs_path() {
    local target="$1"
    local base="${2:-$INVOKING_PWD}"
    if [[ "$target" != /* ]]; then
        target="${base%/}/${target}"
    fi
    if command -v realpath >/dev/null 2>&1; then
        realpath -m -- "$target"
    elif command -v readlink >/dev/null 2>&1; then
        readlink -m -- "$target"
    else
        local IFS='/'
        local -a parts stack
        read -ra parts <<< "$target"
        for p in "${parts[@]}"; do
            case "$p" in
                ""|".") continue ;;
                "..")
                    if [[ ${#stack[@]} -gt 0 ]]; then
                        unset 'stack[-1]'
                    fi
                    ;;
                *) stack+=("$p") ;;
            esac
        done
        printf '/%s' "${stack[*]}"
    fi
}

# Ensure a directory exists; if created by tmlog, enforce 0700 permissions
ensure_dir_secure() {
    local dir="$1"
    if [[ -d "$dir" ]]; then
        return 0
    fi
    if [[ -e "$dir" ]]; then
        die "Output path exists and is not a directory: $dir"
    fi
    (umask 077 && mkdir -p -- "$dir") || die "Failed to create directory: $dir"
    chmod 0700 -- "$dir" || die "Failed to set 0700 permissions on: $dir"
}

# Create an empty file atomically with 0600 permissions (never overwrites)
create_file_secure() {
    local path="$1"
    (
        umask 077
        set -C
        : > "$path"
    ) 2>/dev/null || return 1
    chmod 0600 -- "$path" || return 1
    return 0
}

now_iso8601() {
    date '+%Y-%m-%dT%H:%M:%S%z' | sed -E 's/([+-][0-9]{2})([0-9]{2})$/\1:\2/'
}

now_filename_ts() {
    date '+%Y%m%d-%H%M%S'
}

now_monotonic_ns() {
    python3 -c 'import time; print(time.monotonic_ns())'
}

validate_recording_name() {
    local name="$1"
    if [[ -z "$name" ]]; then
        die_usage "--name cannot be empty"
    fi
    if [[ "$name" == */* ]]; then
        die_usage "--name must not contain '/': $name"
    fi
    if [[ "$name" == "." || "$name" == ".." ]]; then
        die_usage "--name cannot be '.' or '..'"
    fi
    if [[ "$name" == -* ]]; then
        die_usage "--name cannot start with '-': $name"
    fi
}

b64_encode() {
    printf '%s' "$1" | base64 -w 0 2>/dev/null || printf '%s' "$1" | base64 | tr -d '\n'
}

b64_decode() {
    printf '%s' "$1" | base64 -d 2>/dev/null
}
