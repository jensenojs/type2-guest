#!/usr/bin/env bash
set -euo pipefail

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

usage() {
    printf '%s\n' "usage: $0 --profile PROFILE --input materialized=PATH --execution-root DIR --cache-root DIR" >&2
}

profile=
materialized=
execution_root=
cache_root=
while [[ $# -gt 0 ]]; do
    case "$1" in
        --profile) [[ $# -ge 2 ]] || die "--profile requires a path"; profile=$2; shift 2 ;;
        --input)
            [[ $# -ge 2 ]] || die "--input requires materialized=PATH"
            [[ $2 == materialized=* ]] || die "only the materialized input is supported"
            materialized=${2#materialized=}; shift 2 ;;
        --execution-root) [[ $# -ge 2 ]] || die "--execution-root requires a path"; execution_root=$2; shift 2 ;;
        --cache-root) [[ $# -ge 2 ]] || die "--cache-root requires a path"; cache_root=$2; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done
[[ -n $profile && -n $materialized && -n $execution_root && -n $cache_root ]] || { usage; die "all arguments are required"; }
[[ -f $profile ]] || die "missing profile: $profile"
[[ -f $materialized/materialization.json ]] || die "missing materialization: $materialized/materialization.json"
[[ ! -e $execution_root ]] || die "execution root already exists: $execution_root"
[[ -d $cache_root ]] || die "cache root is not a directory: $cache_root"

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly OUTPUT=$execution_root/outputs/guest
mkdir -p "$execution_root/outputs"
CCACHE_DIR=$cache_root bash "$ROOT/scripts/build_guest.sh" --profile "$profile" "$materialized" "$OUTPUT"
bash "$ROOT/scripts/verify_guest.sh" --profile "$profile" "$OUTPUT" "$OUTPUT/guest-build-manifest.json"
printf 'local_component=pass\noutput_manifest=%s\n' "$OUTPUT/guest-build-manifest.json"
