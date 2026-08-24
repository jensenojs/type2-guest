#!/usr/bin/env bash
set -euo pipefail

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

if [[ $# -ne 3 ]]; then
    printf 'usage: %s CONTRACT PROFILE OUTPUT_NAME\n' "$0" >&2
    exit 2
fi

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly CONTRACT=$(realpath "$1")
readonly PROFILE=$(realpath "$2")
readonly OUTPUT_NAME=$3
readonly WORK=$ROOT/.work/cnb-components/$OUTPUT_NAME
readonly PRODUCTS=$WORK/products
readonly IDENTITIES=$WORK/identities
readonly RESTORES=$WORK/restores
readonly EXECUTION=$WORK/execution
readonly CACHE=/cache/type2-guest/ccache

[[ $OUTPUT_NAME =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "output name must be lowercase kebab-case"
[[ -f $CONTRACT && -f $PROFILE ]] || die "contract and profile must be regular files"
[[ ! -e $WORK ]] || die "CNB component work root already exists: $WORK"
mkdir -p "$IDENTITIES" "$RESTORES" "$PRODUCTS" "$CACHE"

readonly DECLARATION=$WORK/declaration.txt
python3 - "$CONTRACT" "$PROFILE" "$IDENTITIES" >"$DECLARATION" <<'PY'
import json
import re
import sys
from pathlib import Path

contract_path, profile_path, identities_path = map(Path, sys.argv[1:])
contract = json.loads(contract_path.read_text())
profile = json.loads(profile_path.read_text())
component = contract.get("component")
if not isinstance(component, str) or re.fullmatch(r"[a-z][a-z0-9-]*", component) is None:
    raise SystemExit("contract has an invalid component identity")
if profile.get("component") != component:
    raise SystemExit("contract and profile component identities differ")
execution = contract.get("development_execution")
relative_profile = profile_path.relative_to(contract_path.parent.parent).as_posix()
if not isinstance(execution, dict) or execution.get("profile") != relative_profile:
    raise SystemExit("contract does not select the supplied profile")
inputs = profile.get("inputs")
if not isinstance(inputs, dict) or set(inputs) != set(execution.get("inputs", [])):
    raise SystemExit("contract inputs differ from profile inputs")
for name in sorted(inputs):
    if re.fullmatch(r"[a-z][a-z0-9-]*", name) is None:
        raise SystemExit(f"invalid component input name: {name}")
    consumer = inputs[name]
    if not isinstance(consumer, dict) or set(consumer) != {"artifact"}:
        raise SystemExit(f"profile input must contain only artifact: {name}")
    (identities_path / f"{name}.json").write_text(
        json.dumps(consumer["artifact"], indent=2, sort_keys=True) + "\n"
    )
print(component)
for name in sorted(inputs):
    print(name)
PY
mapfile -t declaration <"$DECLARATION"
readonly COMPONENT=${declaration[0]}

run=(
    python -m control workspace run-component
    --workspace "$ROOT"
    --component "$COMPONENT"
    --checkout .
    --container-runtime docker
    --execution-root "$EXECUTION"
    --cache-root "$CACHE"
    --artifact-contract "${CONTRACT#$ROOT/}"
)
for name in "${declaration[@]:1}"; do
    outputs=$PRODUCTS/$name/outputs
    payload=$outputs/payload
    python -m control workspace artifact restore \
        --identity "$IDENTITIES/$name.json" \
        --container-runtime docker \
        --output-root "$payload" \
        --work-root "$RESTORES/$name"
    mv "$outputs/payload-manifest.json" "$outputs/manifest.json"
    run+=(--input "$name=$outputs")
done

"${run[@]}"
python -m control cnb job publish-component-candidate \
    --execution "$EXECUTION/execution.json" \
    --container-runtime docker \
    --output-name "$OUTPUT_NAME"
