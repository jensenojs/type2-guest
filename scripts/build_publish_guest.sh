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
readonly guest_a="$work_root/${output_prefix}-a"
readonly guest_b="$work_root/${output_prefix}-b"

bash scripts/materialize_inputs.sh --profile "$profile" "$materialized"
bash scripts/build_guest.sh --profile "$profile" "$materialized" "$guest_a"
bash scripts/build_guest.sh --profile "$profile" "$materialized" "$guest_b"
for file in bzImage initrd.cpio.gz guest-build-manifest.json; do
  cmp "$guest_a/$file" "$guest_b/$file"
done
printf 'guest_reproducibility=pass\ncomponent_build=pass\n'
bash scripts/publish_guest.sh --profile "$profile" --contract "$contract" \
  --output-name "$output_name" "$guest_a"
