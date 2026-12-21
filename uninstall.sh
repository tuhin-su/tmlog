#!/usr/bin/env bash
# uninstall.sh — Remove installed tmlog binary and libraries from PREFIX (default: ~/.local)

set -euo pipefail

PREFIX="${PREFIX:-$HOME/.local}"
PURGE_STATE=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --prefix)
            [[ -n "${2:-}" ]] || { printf '[error] --prefix requires a path\n' >&2; exit 2; }
            PREFIX="$2"
            shift 2
            ;;
        --purge-state)
            PURGE_STATE=1
            shift
            ;;
        -h|--help)
            printf 'Usage: %s [--prefix DIR] [--purge-state]\n' "$0"
            exit 0
            ;;
        *)
            printf '[error] Unknown option: %s\n' "$1" >&2
            exit 2
            ;;
    esac
done

BIN_PATH="${PREFIX}/bin/tmlog"
LIB_DIR="${PREFIX}/lib/tmlog"

if [[ -e "$BIN_PATH" || -L "$BIN_PATH" ]]; then
    rm -f -- "$BIN_PATH"
    printf 'Removed %s\n' "$BIN_PATH"
fi

if [[ -d "$LIB_DIR" ]]; then
    rm -rf -- "$LIB_DIR"
    printf 'Removed %s\n' "$LIB_DIR"
fi

if [[ "$PURGE_STATE" -eq 1 ]]; then
    STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/tmlog"
    if [[ -d "$STATE_DIR" ]]; then
        rm -rf -- "$STATE_DIR"
        printf 'Removed state directory %s\n' "$STATE_DIR"
    fi
fi

printf 'Uninstallation complete.\n'
