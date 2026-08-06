#!/usr/bin/env bash
set -euo pipefail

cache_root=
if [[ ${1:-} == --cache-root ]]; then
  if [[ $# -lt 2 ]]; then
    printf 'error: --cache-root requires a value\n' >&2
    exit 2
  fi
  cache_root=$2
  shift 2
fi

if [[ $# -ne 5 ]]; then
  printf 'usage: %s [--cache-root PATH] PROFILE CONTRACT WORK_ROOT OUTPUT_PREFIX OUTPUT_NAME\n' "$0" >&2
  exit 2
fi

readonly profile=$1
readonly contract=$2
readonly work_root=$3
readonly output_prefix=$4
readonly output_name=$5
readonly materialized="$work_root/materialized"
readonly guest="$work_root/${output_prefix}"

if [[ -e $work_root || -L $work_root ]]; then
  printf 'error: work root already exists: %s\n' "$work_root" >&2
  exit 1
fi
mkdir -p "$work_root"

materialize_args=(--profile "$profile" --work-root "$work_root/materialize-work")
if [[ -n $cache_root ]]; then
  materialize_args+=(--cache-root "$cache_root")
fi
bash scripts/materialize_inputs.sh "${materialize_args[@]}" "$materialized"
bash scripts/build_guest.sh --profile "$profile" "$materialized" "$guest"
bash scripts/verify_guest.sh --profile "$profile" "$guest"
bash scripts/publish_guest.sh --profile "$profile" --contract "$contract" \
  --output-name "$output_name" "$guest"
bash scripts/pull_guest.sh --profile "$profile" --contract "$contract" --artifact-roundtrip \
  "$PWD/.work/guest/publish/candidate.json" "$PWD/.work/guest/verified-${output_name}"
printf 'component_fresh_pull=pass\ncomponent_build=pass\n'
