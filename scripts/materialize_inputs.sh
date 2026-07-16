#!/usr/bin/env bash
set -euo pipefail

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly PROFILE=${ROOT}/manifests/guest-profile.json
readonly ASKPASS=${ROOT}/scripts/cnb_git_askpass.sh
readonly WORK=${ROOT}/.work/inputs

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

[[ $# -eq 1 ]] || die "usage: $0 OUTPUT_DIR"
readonly OUTPUT=$(realpath -m "$1")
[[ ! -e $OUTPUT ]] || die "output already exists: $OUTPUT"
: "${CNB_TOKEN_USER_NAME:?CNB_TOKEN_USER_NAME is required}"
: "${CNB_TOKEN:?CNB_TOKEN is required}"

for command in git python3 docker; do
    command -v "$command" >/dev/null || die "missing command: $command"
done

rm -rf "$WORK"
mkdir -p "$WORK/sources" "$OUTPUT"

mapfile -t components < <(python3 - "$PROFILE" <<'PY'
import json, sys
p=json.load(open(sys.argv[1]))
for name in sorted(p["inputs"]):
    value=p["inputs"][name]
    print("\t".join((name,value["control_repository"],value["control_commit"],value["manifest_path"])))
PY
)

for row in "${components[@]}"; do
    IFS=$'\t' read -r name repository commit manifest_path <<<"$row"
    source_dir=${WORK}/sources/${name}
    output_dir=${OUTPUT}/${name}
    env GIT_ASKPASS="$ASKPASS" GIT_TERMINAL_PROMPT=0 GIT_LFS_SKIP_SMUDGE=1 \
        git clone --no-checkout --progress "$repository" "$source_dir"
    git -C "$source_dir" checkout --detach "$commit"
    [[ $(git -C "$source_dir" rev-parse HEAD) == "$commit" ]] || die "$name checkout mismatch"
    [[ $(git -C "$source_dir" rev-parse --is-shallow-repository) == false ]] || die "$name checkout is shallow"

    python3 - "$PROFILE" "$name" "$source_dir/$manifest_path" <<'PY'
import json, sys
profile,name,path=sys.argv[1:]
expected=json.load(open(profile))["inputs"][name]["artifact"]
actual=json.load(open(path))
if actual != expected:
    raise SystemExit(f"{name} artifact manifest differs from guest profile")
PY

    (
        cd "$source_dir"
        ORAS_RUNTIME=docker bash scripts/pull_component.sh "$manifest_path" "$output_dir"
    )
done

python3 - "$PROFILE" "$OUTPUT/materialization.json" <<'PY'
import hashlib, json, sys
from pathlib import Path

profile_path=Path(sys.argv[1])
output=Path(sys.argv[2])
profile=json.load(open(profile_path))
canonical=(json.dumps(profile,sort_keys=True,separators=(",",":"))+"\n").encode()
value={
    "schema_version":1,
    "guest_profile_sha256":hashlib.sha256(canonical).hexdigest(),
    "inputs":{
        name:{
            "control_repository":item["control_repository"],
            "control_commit":item["control_commit"],
            "manifest_path":item["manifest_path"],
            "artifact":item["artifact"],
        }
        for name,item in sorted(profile["inputs"].items())
    },
}
output.write_text(json.dumps(value,indent=2,sort_keys=True)+"\n")
PY

printf 'guest_inputs_materialized=pass\noutput_dir=%s\n' "$OUTPUT"
