#!/usr/bin/env bash
set -euo pipefail

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

[[ $# -eq 1 ]] || die "usage: $0 OUTPUT_DIR"
readonly OUTPUT_DIR=$1
readonly MANIFEST="$OUTPUT_DIR/guest-manifest.json"
[[ -f $MANIFEST ]] || die "missing guest manifest: $MANIFEST"

for command in python3 sha256sum gzip cpio debugfs mktemp; do
    command -v "$command" >/dev/null 2>&1 || die "missing command: $command"
done

python3 - "$OUTPUT_DIR" <<'PY'
import hashlib
import json
import sys
from pathlib import Path

root = Path(sys.argv[1])
manifest = json.load(open(root / "guest-manifest.json"))
for name, fact in manifest["outputs"].items():
    path = root / fact["path"]
    if not path.is_file():
        raise SystemExit(f"missing output: {name}")
    if path.stat().st_size != fact["size"]:
        raise SystemExit(f"size mismatch: {name}")
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != fact["sha256"]:
        raise SystemExit(f"sha256 mismatch: {name}")
PY

readonly WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT
(
    cd "$WORK_DIR"
    gzip -dc "$OUTPUT_DIR/initrd.cpio.gz" | cpio -idmu --quiet ./init
)
readonly EXPECTED_INIT=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["inputs"]["init"]["sha256"])' "$MANIFEST")
readonly ACTUAL_INIT=$(sha256sum "$WORK_DIR/init" | awk '{print $1}')
[[ $ACTUAL_INIT == "$EXPECTED_INIT" ]] || die "initrd /init sha256 mismatch"

debugfs -R "dump -p /lib/libcuda.so.1 $WORK_DIR/libcuda.so.1" "$OUTPUT_DIR/payload.ext4" >/dev/null 2>&1 \
    || die "payload is missing /lib/libcuda.so.1"
readonly EXPECTED_SHIM=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["inputs"]["guest_shim"]["sha256"])' "$MANIFEST")
readonly ACTUAL_SHIM=$(sha256sum "$WORK_DIR/libcuda.so.1" | awk '{print $1}')
[[ $ACTUAL_SHIM == "$EXPECTED_SHIM" ]] || die "payload guest shim sha256 mismatch"

printf 'guest_verify=pass\n'
