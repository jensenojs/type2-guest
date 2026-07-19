#!/usr/bin/env bash
set -euo pipefail

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly INIT_SOURCE=${ROOT}/rootfs/init
readonly POWEROFF_SOURCE=${ROOT}/rootfs/guest_poweroff.c

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

usage() {
    printf '%s\n' "usage: $0 --profile PROFILE_JSON MATERIALIZED_INPUTS OUTPUT_DIR" >&2
}

hint() {
    cat <<'EOF'
agent_hint=problem=Build one declared Type-2 guest file graph without reading a host seed, previous workspace, or network input.
agent_hint=role=Consumes one explicit profile and its already-materialized component directories; emits bzImage, initrd.cpio.gz, and guest-build-manifest.json.
agent_hint=profile=The profile selects exactly one workload. kimi-same-vm-paired and tiny-1234 must use distinct profile files and distinct OCI component identities.
agent_hint=identity=The output manifest binds canonical profile SHA256, exact materialization input identities, initramfs file graph, kernel, shim, workload, and source commit.
agent_hint=proves=Deterministic guest assembly only. It does not prove guest boot, CUDA, Type-2 compute, Kimi correctness, or TPS.
agent_hint=next=Run verify_guest.sh with the same --profile, then publish_guest.sh with the matching profile and artifact contract.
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
[[ $# -eq 2 ]] || { usage; die "expected MATERIALIZED_INPUTS OUTPUT_DIR"; }
readonly PROFILE=$(realpath "$profile")
readonly INPUTS=$(realpath "$1")
readonly OUTPUT=$2
readonly KERNEL=${INPUTS}/linux-cxl-type2/boot/bzImage
readonly SHIM=${INPUTS}/cxlmemsim/guest/libcuda.so.1
readonly MATERIALIZATION=${INPUTS}/materialization.json
[[ ! -e $OUTPUT ]] || die "output already exists: $OUTPUT"
for path in "$PROFILE" "$KERNEL" "$SHIM" "$MATERIALIZATION" "$INIT_SOURCE" "$POWEROFF_SOURCE"; do
    [[ -f $path ]] || die "missing input: $path"
done
for command in python3 gzip find sort touch cmp install cp ln sha256sum git cc; do
    command -v "$command" >/dev/null || die "missing command: $command"
done

readarray -t workload < <(python3 - "$PROFILE" <<'PY'
import json,sys
p=json.load(open(sys.argv[1]))["workload"]
print(p["source"])
print(p["install_path"])
PY
)
readonly WORKLOAD_SOURCE=${ROOT}/${workload[0]}
readonly WORKLOAD_INSTALL=${workload[1]}
[[ -f $WORKLOAD_SOURCE ]] || die "missing workload: $WORKLOAD_SOURCE"

readonly TREE=${OUTPUT}/.tree
mkdir -p "$TREE" "$OUTPUT"
install -d -m 0755 "$TREE/bin" "$TREE/sbin" "$TREE/usr/bin" "$TREE/usr/sbin" \
    "$TREE/lib" "$TREE/etc" "$TREE/proc" "$TREE/sys" "$TREE/dev" "$TREE/tmp" "$TREE/run" \
    "$TREE/mnt/models/kimi-k2.6-iq1_m"
install -m 0755 "$INIT_SOURCE" "$TREE/init"
install -m 0755 "$WORKLOAD_SOURCE" "$TREE/$WORKLOAD_INSTALL"
install -m 0755 "$SHIM" "$TREE/lib/libcuda.so.1"
ln -s libcuda.so.1 "$TREE/lib/libcuda.so"
ln -s ../proc/mounts "$TREE/etc/mtab"
cc -O2 -Wall -Wextra "$POWEROFF_SOURCE" -o "$OUTPUT/guest-poweroff"
install -m 0755 "$OUTPUT/guest-poweroff" "$TREE/sbin/poweroff"

python3 - "$PROFILE" "$SHIM" "$OUTPUT/guest-poweroff" "$TREE" "$INPUTS" <<'PY'
import json, os, re, shutil, stat, subprocess, sys
from pathlib import Path

profile=Path(sys.argv[1])
shim=Path(sys.argv[2])
poweroff=Path(sys.argv[3])
tree=Path(sys.argv[4])
inputs=Path(sys.argv[5])
sources=[Path(path) for path in json.load(open(profile))["userland"]]
sources.append(shim)
seen=set()

def install_python_stdlib(python: Path) -> None:
    stdlib=Path(subprocess.check_output([
        str(python),"-c","import sysconfig; print(sysconfig.get_paths()['stdlib'])"
    ],text=True).strip()).resolve(strict=True)
    destination=tree/stdlib.relative_to("/")
    # knockout: copy the fixed toolchain standard library except development-only trees;
    # widen the allow-set only when a declared guest program imports one of those trees.
    ignored={"__pycache__","site-packages","test","tests","idlelib","tkinter","ensurepip"}
    shutil.copytree(
        stdlib,destination,dirs_exist_ok=True,symlinks=True,
        ignore=lambda _directory,names: [name for name in names if name in ignored or name.endswith((".pyc",".pyo"))],
    )

def install(source: Path, destination: Path, dependencies: bool = True) -> None:
    resolved=source.resolve(strict=True)
    key=str(resolved)
    if key in seen:
        return
    seen.add(key)
    target=tree / destination.relative_to("/")
    target.parent.mkdir(parents=True,exist_ok=True)
    shutil.copyfile(resolved,target)
    target.chmod(stat.S_IMODE(resolved.stat().st_mode))
    if destination == Path("/usr/bin/python3"):
        install_python_stdlib(resolved)
    if not dependencies or resolved.read_bytes()[:4] != b"\x7fELF":
        return
    output=subprocess.check_output(["ldd",str(resolved)],text=True,stderr=subprocess.STDOUT)
    for line in output.splitlines():
        if "not found" in line:
            raise SystemExit(f"missing dynamic dependency for {resolved}: {line.strip()}")
        match=re.search(r"=>\s+(/\S+)",line)
        if match is None:
            match=re.match(r"\s*(/\S+)\s+\(",line)
        if match is not None:
            dependency=Path(match.group(1))
            if dependency.name in {"libcuda.so", "libcuda.so.1"}:
                continue
            install(dependency,dependency)

for source in sources[:-1]:
    install(source,source)

workload=json.load(open(profile))["workload"]
workload_sources=[]
for item in workload.get("files", []):
    source=inputs/item["source"]
    destination=Path("/")/item["install_path"]
    install(source,destination, dependencies=False)
    workload_sources.append(source)

def install_dependencies(binary: Path) -> None:
    resolved=binary.resolve(strict=True)
    if resolved.read_bytes()[:4] != b"\x7fELF":
        return
    output=subprocess.check_output(["ldd",str(resolved)],text=True,stderr=subprocess.STDOUT)
    for line in output.splitlines():
        if "not found" in line:
            raise SystemExit(f"missing dynamic dependency for {resolved}: {line.strip()}")
        match=re.search(r"=>\s+(/\S+)",line)
        if match is None:
            match=re.match(r"\s*(/\S+)\s+\(",line)
        if match is not None:
            dependency=Path(match.group(1))
            if dependency.name in {"libcuda.so", "libcuda.so.1"}:
                continue
            install(dependency,dependency)

for source in workload_sources:
    install_dependencies(source)

# These binaries have stable guest paths created by the shell; their dependency
# closure still retains the toolchain absolute paths.
install_dependencies(shim)
install_dependencies(poweroff)
PY

find "$TREE" -exec touch -h -d @0 {} +
python3 "$ROOT/scripts/write_newc.py" "$TREE" "$OUTPUT/initrd.cpio"
gzip -n -9 "$OUTPUT/initrd.cpio"
install -m 0644 "$KERNEL" "$OUTPUT/bzImage"

ROOT_DIR="$ROOT" PROFILE_PATH="$PROFILE" INPUTS_PATH="$MATERIALIZATION" TREE_PATH="$TREE" OUTPUT_PATH="$OUTPUT" \
python3 - <<'PY'
import hashlib,json,os,stat,subprocess
from pathlib import Path

def sha(path):
    digest=hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda:stream.read(1024*1024),b""):
            digest.update(block)
    return digest.hexdigest()

def fact(path,relative):
    info=path.lstat()
    if stat.S_ISLNK(info.st_mode):
        return {"path":relative,"type":"symlink","mode":f"{stat.S_IMODE(info.st_mode):04o}","link_target":os.readlink(path)}
    return {"path":relative,"type":"file","mode":f"{stat.S_IMODE(info.st_mode):04o}","size":info.st_size,"sha256":sha(path)}

root=Path(os.environ["ROOT_DIR"])
profile_path=Path(os.environ["PROFILE_PATH"])
tree=Path(os.environ["TREE_PATH"])
output=Path(os.environ["OUTPUT_PATH"])
profile=json.load(open(profile_path))
canonical=(json.dumps(profile,sort_keys=True,separators=(",",":"))+"\n").encode()
files=[]
for path in sorted(tree.rglob("*"),key=lambda p:p.relative_to(tree).as_posix()):
    if path.is_dir() and not path.is_symlink():
        continue
    files.append(fact(path,path.relative_to(tree).as_posix()))
manifest={
    "schema_version":1,
    "component":profile["component"],
    "source_commit":subprocess.check_output(["git","-C",str(root),"rev-parse","HEAD"],text=True).strip(),
    "profile_sha256":hashlib.sha256(canonical).hexdigest(),
    "workload":profile["workload"],
    "materialization":json.load(open(os.environ["INPUTS_PATH"])),
    "initramfs_files":files,
    "outputs":{
        "bzImage":{"path":"bzImage","size":(output/"bzImage").stat().st_size,"sha256":sha(output/"bzImage")},
        "initrd":{"path":"initrd.cpio.gz","size":(output/"initrd.cpio.gz").stat().st_size,"sha256":sha(output/"initrd.cpio.gz")},
    },
}
(output/"guest-build-manifest.json").write_text(json.dumps(manifest,indent=2,sort_keys=True)+"\n")
PY

rm -rf "$TREE"
rm -f "$OUTPUT/guest-poweroff"
bash "$ROOT/scripts/verify_guest.sh" --profile "$PROFILE" "$OUTPUT"
printf 'guest_build=pass\noutput_dir=%s\n' "$OUTPUT"
