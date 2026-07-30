#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 5 ]]; then
  printf 'usage: %s PROFILE CONTRACT WORK_ROOT OUTPUT_PREFIX OUTPUT_NAME\n' "$0" >&2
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

bash scripts/materialize_inputs.sh --profile "$profile" \
  --work-root "$work_root/materialize-work" "$materialized"
bash scripts/build_guest.sh --profile "$profile" "$materialized" "$guest"
bash scripts/verify_guest.sh --profile "$profile" "$guest"
bash scripts/publish_guest.sh --profile "$profile" --contract "$contract" \
  --output-name "$output_name" "$guest"
bash scripts/pull_guest.sh --profile "$profile" --contract "$contract" \
  "$PWD/.work/guest/publish/candidate.json" "$PWD/.work/guest/verified-${output_name}"
printf 'component_build=pass\n'
