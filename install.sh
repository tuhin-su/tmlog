#!/usr/bin/env bash
# install.sh — Install tmlog into PREFIX (default: ~/.local)

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
PREFIX="${PREFIX:-$HOME/.local}"
BIN_DIR="${PREFIX}/bin"
LIB_DIR="${PREFIX}/lib/tmlog"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --prefix)
            [[ -n "${2:-}" ]] || { printf '[error] --prefix requires a path\n' >&2; exit 2; }
            PREFIX="$2"
            BIN_DIR="${PREFIX}/bin"
            LIB_DIR="${PREFIX}/lib/tmlog"
            shift 2
            ;;
        -h|--help)
            printf 'Usage: %s [--prefix DIR]\n' "$0"
            exit 0
            ;;
        *)
            printf '[error] Unknown option: %s\n' "$1" >&2
            exit 2
            ;;
    esac
done

printf 'Installing tmlog to %s\n' "$PREFIX"
install -d -m 0755 "$BIN_DIR" "$LIB_DIR" \
    "${LIB_DIR}/core" "${LIB_DIR}/format" "${LIB_DIR}/recorder" "${LIB_DIR}/playback"

install -m 0755 "${SCRIPT_DIR}/bin/tmlog" "${BIN_DIR}/tmlog"

for sub in core format recorder playback; do
    for f in "${SCRIPT_DIR}/lib/${sub}/"*; do
        [[ -f "$f" ]] || continue
        case "$f" in
            *.py) install -m 0755 "$f" "${LIB_DIR}/${sub}/$(basename -- "$f")" ;;
            *)    install -m 0644 "$f" "${LIB_DIR}/${sub}/$(basename -- "$f")" ;;
        esac
    done
done

printf 'Installed:\n'
printf '  %s/tmlog\n' "$BIN_DIR"
printf '  %s/{core,format,recorder,playback}/\n' "$LIB_DIR"

case ":${PATH}:" in
    *":${BIN_DIR}:"*) ;;
    *)
        printf '\n[!] Note: %s is not in your PATH.\n' "$BIN_DIR"
        printf '    Add this to your shell rc: export PATH="%s:$PATH"\n' "$BIN_DIR"
        ;;
esac
