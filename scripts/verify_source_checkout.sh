#!/usr/bin/env bash
set -euo pipefail

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

[[ $(git -C "$ROOT" rev-parse --is-shallow-repository) == false ]] || {
    printf '%s\n' 'error: source checkout is shallow' >&2
    exit 1
}

for path in \
    AGENTS.md README.md \
    docs/specs/reproducible-guest.md \
    manifests/artifact-contract.json manifests/guest-profile.json \
    manifests/type2-tiny-guest-artifact-contract.json manifests/tiny-1234-profile.json \
    manifests/type2-fixed-1p5b-guest-artifact-contract.json manifests/model-contract-run-profile.json \
    rootfs/init rootfs/guest_poweroff.c workloads/model-contract-run workloads/guest_wait_state.py \
    workloads/model-share-probe workloads/tiny-1234 \
    scripts/AGENTS.md scripts/build_guest.sh scripts/cnb_git_askpass.sh \
    scripts/guest_artifact.py scripts/materialize_inputs.sh scripts/publish_guest.sh \
    scripts/write_newc.py \
    scripts/pull_guest.sh scripts/verify_guest.sh; do
    [[ -f "$ROOT/$path" ]] || { printf 'error: missing source file: %s\n' "$path" >&2; exit 1; }
done

python3 -m json.tool "$ROOT/manifests/artifact-contract.json" >/dev/null
python3 -m json.tool "$ROOT/manifests/guest-profile.json" >/dev/null
python3 -m json.tool "$ROOT/manifests/type2-tiny-guest-artifact-contract.json" >/dev/null
python3 -m json.tool "$ROOT/manifests/tiny-1234-profile.json" >/dev/null
python3 -m json.tool "$ROOT/manifests/type2-fixed-1p5b-guest-artifact-contract.json" >/dev/null
python3 -m json.tool "$ROOT/manifests/model-contract-run-profile.json" >/dev/null
for script in build_guest.sh cnb_git_askpass.sh materialize_inputs.sh publish_guest.sh pull_guest.sh verify_guest.sh verify_source_checkout.sh; do
    bash -n "$ROOT/scripts/$script"
done
python3 -m compileall -q "$ROOT/scripts/guest_artifact.py" "$ROOT/scripts/write_newc.py"
python3 -m unittest discover -s "$ROOT/tests" -p 'test_*.py'

[[ -z $(git -C "$ROOT" status --porcelain=v1 --untracked-files=all) ]] || {
    printf '%s\n' 'error: source checkout is dirty' >&2
    git -C "$ROOT" status --short >&2
    exit 1
}

printf 'source_probe=pass\nhead_commit=%s\nshallow=false\nworktree_clean=true\n' \
    "$(git -C "$ROOT" rev-parse HEAD)"
