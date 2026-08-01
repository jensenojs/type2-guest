#!/usr/bin/env bash
set -euo pipefail

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

usage() {
    printf '%s\n' "usage: $0 --profile PROFILE_JSON OUTPUT_DIR [BUILD_MANIFEST]" >&2
}

hint() {
    cat <<'EOF'
agent_hint=problem=An OCI guest may contain correct outer files but the wrong workload, shim, profile, or initramfs graph.
agent_hint=role=Recomputes one explicit profile's output and initramfs facts against a guest-build-manifest produced by build_guest.sh.
agent_hint=profile=Use the same explicit profile passed to build_guest.sh or pull_guest.sh. A Kimi profile cannot verify a tiny guest and vice versa.
agent_hint=fixed_1p5b=The fixed-1p5b-matched profile verifies only the guest mechanism. Runtime model, prompt, inference fields, binding, and oracle remain owned by the cxl-lab run contract.
agent_hint=loader=When the guest contains glibc and /lib64/ld-linux-x86-64.so.2, verification requires the audit-namespace alias /lib/x86_64-linux-gnu/ld-linux-x86-64.so.2 to resolve to that exact loader.
agent_hint=proves=The restored guest file graph, tracked init, workload path, CUDA shim link set, and declared output hashes match the supplied build manifest.
agent_hint=does_not_prove=It does not boot the guest or execute CUDA/Type-2/Kimi.
agent_hint=next=Use pull_guest.sh for an OCI fresh pull, then the cxl-lab run manifest for runtime validation.
EOF
}

profile=
while [[ $# -gt 0 ]]; do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --hint) hint; exit 0 ;;
        --profile)
            [[ $# -ge 2 ]] || die "--profile requires a path"
            profile=$2; shift 2 ;;
        -*) die "unknown argument: $1" ;;
        *) break ;;
    esac
done
[[ -n $profile ]] || { usage; die "--profile is required"; }
[[ $# -ge 1 && $# -le 2 ]] || { usage; die "expected OUTPUT_DIR [BUILD_MANIFEST]"; }
readonly PROFILE=$(realpath "$profile")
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

python3 - "$ROOT" "$PROFILE" "$OUTPUT" "$WORK" "$MANIFEST" <<'PY'
import hashlib,json,os,stat,sys
from pathlib import Path

root=Path(sys.argv[1])
profile_path=Path(sys.argv[2])
output=Path(sys.argv[3])
tree=Path(sys.argv[4])
manifest=json.load(open(sys.argv[5]))
profile=json.load(open(profile_path))
canonical=(json.dumps(profile,sort_keys=True,separators=(",",":"))+"\n").encode()
if hashlib.sha256(canonical).hexdigest()!=manifest["profile_sha256"]:
    raise SystemExit("guest profile hash mismatch")
if manifest.get("component") != profile.get("component"):
    raise SystemExit("guest build manifest component mismatch")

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
for item in workload.get("local_files", []):
    if set(item) != {"source", "install_path"}:
        raise SystemExit("local workload file declaration is malformed")
    installed=tree/item["install_path"]
    source=root/item["source"]
    if source.is_symlink() or not source.is_file() or not installed.is_file() or installed.read_bytes()!=source.read_bytes():
        raise SystemExit(f"declared local workload file differs: {item['install_path']}")
for item in workload.get("files", []):
    if not (tree/item["install_path"]).is_file():
        raise SystemExit(f"declared workload file is missing from initramfs: {item['install_path']}")
for item in workload.get("component_trees", []):
    installed=tree/item["install_path"]
    if not installed.is_dir():
        raise SystemExit(f"declared component tree is missing from initramfs: {item['install_path']}")
    recorded=[entry for entry in manifest.get("component_trees",[]) if entry.get("component")==item["component"]]
    if len(recorded)!=1 or recorded[0].get("install_path")!=item["install_path"] or recorded[0].get("package_manifest")!=item["package_manifest"]:
        raise SystemExit(f"component tree identity is missing from build manifest: {item['component']}")
trigger=workload.get("ggml_flash_attn_ext_trigger")
if trigger is not None and not (tree/trigger["install_path"]).is_file():
    raise SystemExit("declared GGML flash-attention trigger is missing from initramfs")
if not (tree/"lib/libcuda.so.1").is_file():
    raise SystemExit("guest shim is missing from initramfs")
cuda_libraries=[path.relative_to(tree).as_posix() for path in tree.rglob("libcuda.so*")]
if sorted(cuda_libraries) != ["lib/libcuda.so", "lib/libcuda.so.1"]:
    raise SystemExit(f"unexpected CUDA driver libraries in guest: {sorted(cuda_libraries)}")

glibc = tree / "lib/x86_64-linux-gnu/libc.so.6"
loader = tree / "lib64/ld-linux-x86-64.so.2"
loader_alias = tree / "lib/x86_64-linux-gnu/ld-linux-x86-64.so.2"
if glibc.is_file() and loader.is_file():
    if not loader_alias.is_symlink():
        raise SystemExit("guest dynamic-loader alias is missing for the glibc audit namespace")
    if loader_alias.resolve(strict=True) != loader.resolve(strict=True):
        raise SystemExit("guest dynamic-loader alias does not resolve to /lib64/ld-linux-x86-64.so.2")
PY

printf 'guest_verify=pass\n'
