#!/usr/bin/env bash
set -euo pipefail

readonly SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
readonly ROOT=$(cd -- "$SCRIPT_DIR/.." && pwd)
readonly INPUTS_MANIFEST="$ROOT/manifests/inputs.json"
readonly INIT_SOURCE="$ROOT/rootfs/init"

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

usage() {
    die "usage: $0 fixed_1p5b KERNEL BASE_INITRD BASE_PAYLOAD GUEST_SHIM OUTPUT_DIR"
}

[[ $# -eq 6 ]] || usage
readonly ASSEMBLY=$1
readonly KERNEL=$2
readonly BASE_INITRD=$3
readonly BASE_PAYLOAD=$4
readonly GUEST_SHIM=$5
readonly OUTPUT_DIR=$6

[[ $ASSEMBLY == fixed_1p5b ]] || die "unsupported assembly: $ASSEMBLY"
[[ ! -e $OUTPUT_DIR ]] || die "output already exists: $OUTPUT_DIR"
for command in python3 sha256sum stat gzip cpio find sort install cp debugfs git; do
    command -v "$command" >/dev/null 2>&1 || die "missing command: $command"
done

fact() {
    local key=$1
    local field=$2
    python3 - "$INPUTS_MANIFEST" "$ASSEMBLY" "$key" "$field" <<'PY'
import json
import sys
manifest, assembly, key, field = sys.argv[1:]
data = json.load(open(manifest))
print(data["assemblies"][assembly]["inputs"][key][field])
PY
}

check_input() {
    local key=$1
    local path=$2
    [[ -f $path ]] || die "missing $key input: $path"
    local expected_size expected_sha actual_size actual_sha
    expected_size=$(fact "$key" size)
    expected_sha=$(fact "$key" sha256)
    actual_size=$(stat -c '%s' "$path")
    actual_sha=$(sha256sum "$path" | awk '{print $1}')
    [[ $actual_size == "$expected_size" ]] || die "$key size mismatch"
    [[ $actual_sha == "$expected_sha" ]] || die "$key sha256 mismatch"
}

check_input kernel "$KERNEL"
check_input base_initrd "$BASE_INITRD"
check_input base_payload "$BASE_PAYLOAD"
check_input guest_shim "$GUEST_SHIM"
check_input init "$INIT_SOURCE"

mkdir -p "$OUTPUT_DIR/.work/initrd"
cp -- "$KERNEL" "$OUTPUT_DIR/bzImage"

(
    cd "$OUTPUT_DIR/.work/initrd"
    gzip -dc "$BASE_INITRD" | cpio -idmu --quiet
)
install -m 0755 "$INIT_SOURCE" "$OUTPUT_DIR/.work/initrd/init"
(
    cd "$OUTPUT_DIR/.work/initrd"
    find . -print0 | sort -z | cpio --null -o -H newc --quiet | gzip -n -9 > "$OUTPUT_DIR/initrd.cpio.gz"
)

cp --sparse=always -- "$BASE_PAYLOAD" "$OUTPUT_DIR/payload.ext4"
debugfs -R 'stat /lib/libcuda.so.1' "$OUTPUT_DIR/payload.ext4" >/dev/null
debugfs -w -R 'rm /lib/libcuda.so.1' "$OUTPUT_DIR/payload.ext4" >/dev/null
debugfs -w -R "write $GUEST_SHIM /lib/libcuda.so.1" "$OUTPUT_DIR/payload.ext4" >/dev/null

rm -rf "$OUTPUT_DIR/.work"

ROOT="$ROOT" ASSEMBLY="$ASSEMBLY" KERNEL="$KERNEL" BASE_INITRD="$BASE_INITRD" \
BASE_PAYLOAD="$BASE_PAYLOAD" GUEST_SHIM="$GUEST_SHIM" OUTPUT_DIR="$OUTPUT_DIR" \
python3 - <<'PY'
import hashlib
import json
import os
from pathlib import Path
import subprocess

def fact(path):
    value = Path(path)
    digest = hashlib.sha256()
    with value.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return {"size": value.stat().st_size, "sha256": digest.hexdigest()}

root = Path(os.environ["ROOT"])
output = Path(os.environ["OUTPUT_DIR"])
source_commit = subprocess.check_output(
    ["git", "-C", str(root), "rev-parse", "HEAD"], text=True
).strip()
manifest = {
    "schema_version": 1,
    "assembly": os.environ["ASSEMBLY"],
    "source_commit": source_commit,
    "inputs_manifest": fact(root / "manifests/inputs.json"),
    "inputs": {
        "kernel": fact(os.environ["KERNEL"]),
        "base_initrd": fact(os.environ["BASE_INITRD"]),
        "base_payload": fact(os.environ["BASE_PAYLOAD"]),
        "guest_shim": fact(os.environ["GUEST_SHIM"]),
        "init": fact(root / "rootfs/init"),
    },
    "outputs": {
        "kernel": {"path": "bzImage", **fact(output / "bzImage")},
        "initrd": {"path": "initrd.cpio.gz", **fact(output / "initrd.cpio.gz")},
        "payload": {"path": "payload.ext4", **fact(output / "payload.ext4")},
    },
}
(output / "guest-manifest.json").write_text(
    json.dumps(manifest, indent=2, sort_keys=True) + "\n"
)
PY

"$SCRIPT_DIR/verify_guest.sh" "$OUTPUT_DIR"
printf 'guest_build=pass\noutput_dir=%s\n' "$OUTPUT_DIR"
