#!/usr/bin/env bash
set -euo pipefail

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

usage() {
    printf '%s\n' "usage: $0 --profile PROFILE --input NAME=OUTPUTS... --execution-root DIR --cache-root DIR" >&2
}

profile=
execution_root=
cache_root=
inputs=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --profile) [[ $# -ge 2 ]] || die "--profile requires a path"; profile=$2; shift 2 ;;
        --input)
            [[ $# -ge 2 && $2 == *=* && -n ${2%%=*} && -n ${2#*=} ]] || die "--input requires NAME=OUTPUTS"
            inputs+=("$2")
            shift 2
            ;;
        --execution-root) [[ $# -ge 2 ]] || die "--execution-root requires a path"; execution_root=$2; shift 2 ;;
        --cache-root) [[ $# -ge 2 ]] || die "--cache-root requires a path"; cache_root=$2; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done
[[ -n $profile && ${#inputs[@]} -gt 0 && -n $execution_root && -n $cache_root ]] || {
    usage
    die "profile, declared inputs, execution root and cache root are required"
}
[[ -f $profile ]] || die "missing profile: $profile"
[[ ! -e $execution_root ]] || die "execution root already exists: $execution_root"
[[ -d $cache_root ]] || die "cache root is not a directory: $cache_root"

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly OUTPUT=$execution_root/outputs/payload
readonly COMPOSED=$execution_root/inputs
readonly EFFECTIVE_PROFILE=$execution_root/effective-profile.json
mkdir -p "$execution_root/outputs"

compose=(
    python3 "$ROOT/scripts/compose_component_inputs.py"
    --profile "$profile"
    --output "$COMPOSED"
    --effective-profile "$EFFECTIVE_PROFILE"
)
for input in "${inputs[@]}"; do
    compose+=(--component "$input")
done
"${compose[@]}"

CCACHE_DIR=$cache_root bash "$ROOT/scripts/build_guest.sh" \
    --profile "$EFFECTIVE_PROFILE" "$COMPOSED" "$OUTPUT"
bash "$ROOT/scripts/verify_guest.sh" \
    --profile "$EFFECTIVE_PROFILE" "$OUTPUT" "$OUTPUT/guest-build-manifest.json"
printf 'local_component=pass\npayload=%s\n' "$OUTPUT"
