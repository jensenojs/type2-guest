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
    docs/specs/guest-seed-artifact.md \
    docs/evidence/local-seed-inventory.md \
    docs/evidence/cloud-source-migration.md \
    manifests/inputs.json \
    manifests/seed-contract.json \
    rootfs/init \
    scripts/AGENTS.md \
    scripts/build_guest.sh \
    scripts/seed_artifact.py \
    scripts/publish_seed.sh \
    scripts/pull_seed.sh \
    scripts/verify_guest.sh; do
    [[ -f "$ROOT/$path" ]] || {
        echo "error: missing required source file: $path" >&2
        exit 1
    }
done

python3 -m json.tool "$ROOT/manifests/inputs.json" >/dev/null
python3 -m json.tool "$ROOT/manifests/seed-contract.json" >/dev/null
for script in build_guest.sh verify_guest.sh publish_seed.sh pull_seed.sh verify_source_checkout.sh; do
    bash -n "$ROOT/scripts/$script"
done
python3 - "$ROOT/scripts/seed_artifact.py" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
compile(path.read_text(), str(path), "exec")
PY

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
