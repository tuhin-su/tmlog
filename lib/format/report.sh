# shellcheck shell=bash
# lib/format/report.sh — Export .tmlog recording as a chronological Markdown report

cmd_report() {
    local target_arg=""
    local output_arg=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --output|-o)
                [[ -n "${2:-}" ]] || die_usage "--output requires a file path"
                output_arg="$2"
                shift 2
                ;;
            --json)    TMLOG_JSON=1; shift ;;
            --quiet)   TMLOG_QUIET=1; shift ;;
            --verbose) TMLOG_VERBOSE=1; shift ;;
            -h|--help) cmd_help; return 0 ;;
            -*) die_usage "Unknown option for 'report': $1" ;;
            *)
                if [[ -z "$target_arg" ]]; then
                    target_arg="$1"
                elif [[ -z "$output_arg" ]]; then
                    output_arg="$1"
                else
                    die_usage "Unexpected argument for 'report': $1"
                fi
                shift
                ;;
        esac
    done

    [[ -n "$target_arg" ]] || die_usage "report requires a .tmlog recording path or recording ID"

    local bundle_path=""
    if [[ "$target_arg" =~ ^rec-[0-9]+$ ]] && state_load "$target_arg"; then
        bundle_path="$REC_BUNDLE_PATH"
    else
        bundle_path="$(resolve_abs_path "$target_arg" "$INVOKING_PWD")"
    fi

    bundle_validate "$bundle_path"

    local out_path=""
    if [[ -n "$output_arg" ]]; then
        out_path="$(resolve_abs_path "$output_arg" "$INVOKING_PWD")"
        if [[ -d "$out_path" ]]; then
            local bname
            bname="$(basename -- "$bundle_path" .tmlog)"
            out_path="${out_path%/}/${bname}.md"
        fi
    else
        local bname
        bname="$(basename -- "$bundle_path" .tmlog)"
        out_path="${INVOKING_PWD%/}/${bname}.md"
        local suffix=1
        while [[ -e "$out_path" ]]; do
            out_path="${INVOKING_PWD%/}/${bname}-${suffix}.md"
            suffix=$((suffix + 1))
        done
    fi

    local report_py="${TMLOG_LIB_DIR}/format/report.py"
    python3 "$report_py" "$bundle_path" "$out_path" || die "Failed to generate report"

    if [[ "$TMLOG_JSON" -eq 1 ]]; then
        printf '{"bundle":%s,"report_path":%s}\n' "$(json_escape "$bundle_path")" "$(json_escape "$out_path")"
    elif [[ "$TMLOG_QUIET" -ne 1 ]]; then
        printf '[+] Report exported: %s\n' "$out_path"
    fi
}
