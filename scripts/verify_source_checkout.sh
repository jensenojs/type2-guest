#!/usr/bin/env bash
set -euo pipefail

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

[[ $(git -C "$ROOT" rev-parse --is-shallow-repository) == false ]] || {
    echo 'error: source checkout is shallow' >&2
    exit 1
}

for path in \
    AGENTS.md \
    README.md \
    docs/specs/guest-artifact.md \
    docs/evidence/local-seed-inventory.md \
    docs/evidence/cloud-source-migration.md \
    manifests/inputs.json \
    rootfs/init \
    scripts/build_guest.sh \
    scripts/verify_guest.sh; do
    [[ -f "$ROOT/$path" ]] || {
        echo "error: missing required source file: $path" >&2
        exit 1
    }
done

python3 -m json.tool "$ROOT/manifests/inputs.json" >/dev/null
for script in build_guest.sh verify_guest.sh verify_source_checkout.sh; do
    bash -n "$ROOT/scripts/$script"
done

readonly EXPECTED_INIT=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["assemblies"]["fixed_1p5b"]["inputs"]["init"]["sha256"])' "$ROOT/manifests/inputs.json")
readonly ACTUAL_INIT=$(sha256sum "$ROOT/rootfs/init" | awk '{print $1}')
[[ $ACTUAL_INIT == "$EXPECTED_INIT" ]] || {
    echo 'error: rootfs/init does not match declared identity' >&2
    exit 1
}

[[ -z $(git -C "$ROOT" status --porcelain=v1 --untracked-files=all) ]] || {
    echo 'error: source checkout is dirty' >&2
    git -C "$ROOT" status --short >&2
    exit 1
}

printf 'source_probe=pass\nhead_commit=%s\nshallow=false\nworktree_clean=true\n' \
    "$(git -C "$ROOT" rev-parse HEAD)"
