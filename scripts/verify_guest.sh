#!/usr/bin/env bash
set -euo pipefail

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

[[ $# -ge 1 && $# -le 2 ]] || die "usage: $0 OUTPUT_DIR [BUILD_MANIFEST]"
readonly OUTPUT=$(realpath "$1")
readonly MANIFEST=$(realpath "${2:-${OUTPUT}/guest-build-manifest.json}")
[[ -f $MANIFEST ]] || die "missing guest build manifest: $MANIFEST"
for command in python3 gzip cpio mktemp; do
    command -v "$command" >/dev/null || die "missing command: $command"
done

readonly WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
(
    cd "$WORK"
    gzip -dc "$OUTPUT/initrd.cpio.gz" | cpio -idmu --quiet
)

python3 - "$ROOT" "$OUTPUT" "$WORK" "$MANIFEST" <<'PY'
import hashlib,json,os,stat,sys
from pathlib import Path

root=Path(sys.argv[1])
output=Path(sys.argv[2])
tree=Path(sys.argv[3])
manifest=json.load(open(sys.argv[4]))
profile=json.load(open(root/"manifests/guest-profile.json"))
canonical=(json.dumps(profile,sort_keys=True,separators=(",",":"))+"\n").encode()
if hashlib.sha256(canonical).hexdigest()!=manifest["profile_sha256"]:
    raise SystemExit("guest profile hash mismatch")

def sha(path):
    digest=hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda:stream.read(1024*1024),b""):
            digest.update(block)
    return digest.hexdigest()

for item in manifest["outputs"].values():
    path=output/item["path"]
    if not path.is_file() or path.stat().st_size!=item["size"] or sha(path)!=item["sha256"]:
        raise SystemExit(f"output identity mismatch: {item['path']}")

actual=[]
for path in sorted(tree.rglob("*"),key=lambda p:p.relative_to(tree).as_posix()):
    if path.is_dir() and not path.is_symlink():
        continue
    info=path.lstat()
    relative=path.relative_to(tree).as_posix()
    if stat.S_ISLNK(info.st_mode):
        actual.append({"path":relative,"type":"symlink","mode":f"{stat.S_IMODE(info.st_mode):04o}","link_target":os.readlink(path)})
    elif stat.S_ISREG(info.st_mode):
        actual.append({"path":relative,"type":"file","mode":f"{stat.S_IMODE(info.st_mode):04o}","size":info.st_size,"sha256":sha(path)})
    else:
        raise SystemExit(f"unsupported initramfs node: {relative}")
if actual!=manifest["initramfs_files"]:
    raise SystemExit("initramfs file graph differs from build manifest")
if (tree/"init").read_bytes()!=(root/"rootfs/init").read_bytes():
    raise SystemExit("tracked init differs from initramfs")
workload=profile["workload"]
if (tree/workload["install_path"]).read_bytes()!=(root/workload["source"]).read_bytes():
    raise SystemExit("tracked workload differs from initramfs")
for item in workload.get("files", []):
    if not (tree/item["install_path"]).is_file():
        raise SystemExit(f"declared workload file is missing from initramfs: {item['install_path']}")
if not (tree/"lib/libcuda.so.1").is_file():
    raise SystemExit("guest shim is missing from initramfs")
cuda_libraries=[path.relative_to(tree).as_posix() for path in tree.rglob("libcuda.so*")]
if sorted(cuda_libraries) != ["lib/libcuda.so", "lib/libcuda.so.1"]:
    raise SystemExit(f"unexpected CUDA driver libraries in guest: {sorted(cuda_libraries)}")
PY

printf 'guest_verify=pass\n'
