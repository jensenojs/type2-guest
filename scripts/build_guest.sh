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
agent_hint=profile=The profile selects exactly one workload. kimi-same-vm-paired, tiny-1234, and fixed-1p5b-matched use distinct profiles and OCI component identities while sharing this assembler.
agent_hint=runtime=The fixed-1p5b-matched guest contains no model or inference defaults; cxl-lab must mount a readonly model and a run-contract.json containing the exact workload and oracle identity.
agent_hint=identity=The output manifest binds canonical profile SHA256, exact materialization input identities, initramfs file graph, kernel, shim, workload, and source commit.
agent_hint=loader=Declared userland owns stable guest paths. Recursive ldd dependencies may only fill undeclared system-library paths; Debian usrmerge aliases are normalized to /lib/x86_64-linux-gnu and build-workspace paths are rejected.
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
for path in "$PROFILE" "$KERNEL" "$SHIM" "$MATERIALIZATION" \
    "$INIT_SOURCE" "$POWEROFF_SOURCE"; do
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

python3 - "$PROFILE" "$MATERIALIZATION" "$INPUTS" <<'PY'
import hashlib, json, sys
from pathlib import Path

profile_path, materialization_path, inputs = map(Path, sys.argv[1:])
profile = json.load(open(profile_path))
materialization = json.load(open(materialization_path))
canonical = (json.dumps(profile, sort_keys=True, separators=(",", ":")) + "\n").encode()
if materialization.get("guest_profile_sha256") != hashlib.sha256(canonical).hexdigest():
    raise SystemExit("materialization profile SHA256 does not match build profile")

source_commits = materialization.get("input_source_commits")
if (not isinstance(source_commits, dict) or set(source_commits) != set(profile["inputs"]) or
        any(not isinstance(commit, str) or len(commit) != 40 or
            any(character not in "0123456789abcdef" for character in commit)
            for commit in source_commits.values())):
    raise SystemExit("materialization input source commits do not match the build profile")
expected = {
    (item["input"], item["path"], item["install_path"]): source_commits[item["input"]]
    for item in profile.get("source_files", [])
}
actual = materialization.get("source_files", [])
seen = set()
for item in actual:
    key = (item.get("input"), item.get("source_path"), item.get("install_path"))
    if key not in expected or item.get("source_commit") != expected[key] or key in seen:
        raise SystemExit("materialization source_files do not match the build profile")
    seen.add(key)
    files = item.get("files")
    if not isinstance(files, list) or not files:
        raise SystemExit("materialized source_files entry has no file facts")
    extracted = inputs / item["install_path"]
    file_root = extracted.parent if extracted.is_file() else extracted
    seen_paths = set()
    for fact in files:
        if not isinstance(fact, dict) or set(fact) != {"path", "size", "sha256"}:
            raise SystemExit("materialized source file fact has invalid fields")
        relative = fact["path"]
        if not isinstance(relative, str):
            raise SystemExit("materialized source file path must be relative")
        relative_path = Path(relative)
        if (relative_path.is_absolute() or not relative_path.parts or
                ".." in relative_path.parts or str(relative_path) != relative):
            raise SystemExit("materialized source file path must be normalized and relative")
        if relative in seen_paths:
            raise SystemExit("materialized source file path is duplicated")
        seen_paths.add(relative)
        if not isinstance(fact["size"], int) or isinstance(fact["size"], bool) or fact["size"] < 0:
            raise SystemExit("materialized source file size is invalid")
        if (not isinstance(fact["sha256"], str) or len(fact["sha256"]) != 64 or
                any(character not in "0123456789abcdef" for character in fact["sha256"])):
            raise SystemExit("materialized source file SHA256 is invalid")
        path = file_root / relative_path
        if not path.is_file() or path.is_symlink() or path.stat().st_size != fact["size"]:
            raise SystemExit(f"materialized source file differs: {path}")
        if not path.resolve(strict=True).is_relative_to(file_root.resolve(strict=True)):
            raise SystemExit(f"materialized source file escapes its declared root: {path}")
        if hashlib.sha256(path.read_bytes()).hexdigest() != fact["sha256"]:
            raise SystemExit(f"materialized source SHA256 differs: {path}")
if seen != set(expected):
    raise SystemExit("materialization is missing a profile-declared source_files entry")
PY

mapfile -t ggml_trigger < <(python3 - "$PROFILE" <<'PY'
import json, pathlib, sys

workload = json.load(open(sys.argv[1]))["workload"]
trigger = workload.get("ggml_flash_attn_ext_trigger")
if trigger is None:
    raise SystemExit(0)
if set(trigger) != {"source", "include_dir", "library_dir", "install_path"}:
    raise SystemExit("ggml_flash_attn_ext_trigger must contain source, include_dir, library_dir and install_path")
for key in ("source", "include_dir", "library_dir", "install_path"):
    value = pathlib.PurePosixPath(trigger[key])
    if value.is_absolute() or not value.parts or ".." in value.parts:
        raise SystemExit(f"ggml_flash_attn_ext_trigger {key} must be a relative path without '..'")
    print(value)
PY
)

ggml_trigger_binary=
ggml_trigger_library_dir=
if [[ ${#ggml_trigger[@]} -gt 0 ]]; then
    [[ ${#ggml_trigger[@]} -eq 4 ]] || die "malformed ggml_flash_attn_ext_trigger profile entry"
    command -v c++ >/dev/null || die "missing command: c++"
    command -v ccache >/dev/null || die "missing command: ccache"
    : "${CCACHE_DIR:?CCACHE_DIR is required when building the GGML trigger}"
    ggml_trigger_source=$INPUTS/${ggml_trigger[0]}
    ggml_trigger_include_dir=$INPUTS/${ggml_trigger[1]}
    ggml_trigger_library_dir=$INPUTS/${ggml_trigger[2]}
    ggml_trigger_install=${ggml_trigger[3]}
    for path in "$ggml_trigger_source" "$ggml_trigger_include_dir" "$ggml_trigger_library_dir/libggml-cuda.so.0" \
        "$ggml_trigger_library_dir/libggml-base.so.0" "$ggml_trigger_library_dir/libggml.so.0"; do
        [[ -e $path ]] || die "missing declared GGML trigger build input: $path"
    done
    ggml_trigger_binary=$OUTPUT/ggml-flash-attn-ext-trigger
    ggml_trigger_object=$OUTPUT/ggml-flash-attn-ext-trigger.o
    CCACHE_COMPILERCHECK=content ccache c++ -O2 -std=c++17 -I "$ggml_trigger_include_dir" \
        -c "$ggml_trigger_source" -o "$ggml_trigger_object"
    c++ -o "$ggml_trigger_binary" "$ggml_trigger_object" \
        -L "$ggml_trigger_library_dir" -Wl,-rpath,/opt/llama/bin -Wl,-rpath-link,"$ggml_trigger_library_dir" \
        -l:libggml-cuda.so.0 -l:libggml-base.so.0 -l:libggml.so.0
fi

python3 - "$PROFILE" "$SHIM" "$OUTPUT/guest-poweroff" "$TREE" "$INPUTS" "$ggml_trigger_binary" "$ggml_trigger_library_dir" "$ROOT" <<'PY'
import hashlib, json, os, re, shutil, stat, subprocess, sys
from pathlib import Path

profile=Path(sys.argv[1])
shim=Path(sys.argv[2])
poweroff=Path(sys.argv[3])
tree=Path(sys.argv[4])
inputs=Path(sys.argv[5])
trigger_binary=Path(sys.argv[6]) if sys.argv[6] else None
trigger_library_dir=Path(sys.argv[7]) if sys.argv[7] else None
root=Path(sys.argv[8])
sources=[Path(path) for path in json.load(open(profile))["userland"]]
sources.append(shim)
seen=set()

def dependency_destination(source: Path) -> Path:
    parts=source.parts
    if len(parts) >= 2 and parts[1] == "workspace":
        raise SystemExit(f"dynamic dependency escaped the declared guest file graph: {source}")
    multiarch_prefix=Path("/usr/lib/x86_64-linux-gnu")
    try:
        relative=source.relative_to(multiarch_prefix)
    except ValueError:
        return source
    return Path("/lib/x86_64-linux-gnu")/relative

def install_dependency(source: Path) -> None:
    if str(source.resolve(strict=True)) in seen:
        return
    install(source,dependency_destination(source))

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
            install_dependency(dependency)

for source in sources[:-1]:
    install(source,source,dependencies=False)

workload=json.load(open(profile))["workload"]
workload_sources=[]
for item in workload.get("local_files", []):
    if set(item) != {"source", "install_path"}:
        raise SystemExit("local workload file must contain source and install_path")
    source_relative=Path(item["source"])
    destination_relative=Path(item["install_path"])
    if source_relative.is_absolute() or destination_relative.is_absolute():
        raise SystemExit("local workload file paths must be relative")
    if any(part in {"", ".", ".."} for part in source_relative.parts + destination_relative.parts):
        raise SystemExit("local workload file paths must be normalized")
    source=root/source_relative
    if source.is_symlink() or not source.is_file():
        raise SystemExit(f"local workload source must be a regular tracked file: {source_relative}")
    try:
        source.resolve(strict=True).relative_to(root.resolve(strict=True))
    except ValueError as error:
        raise SystemExit(f"local workload source escapes repository: {source_relative}") from error
    destination=Path("/")/destination_relative
    install(source,destination,dependencies=False)
    workload_sources.append(source)
for item in workload.get("files", []):
    source=inputs/item["source"]
    destination=Path("/")/item["install_path"]
    install(source,destination, dependencies=False)
    workload_sources.append(source)

trigger=workload.get("ggml_flash_attn_ext_trigger")
if trigger is not None:
    if trigger_binary is None or not trigger_binary.is_file():
        raise SystemExit("GGML trigger profile is declared but its executable was not built")
    trigger_destination=Path("/")/trigger["install_path"]
    install(trigger_binary,trigger_destination,dependencies=False)
    workload_sources.append(trigger_binary)

def install_dependencies(binary: Path) -> None:
    resolved=binary.resolve(strict=True)
    if resolved.read_bytes()[:4] != b"\x7fELF":
        return
    env=os.environ.copy()
    if trigger_library_dir is not None:
        env["LD_LIBRARY_PATH"]=str(trigger_library_dir)+(":"+env["LD_LIBRARY_PATH"] if env.get("LD_LIBRARY_PATH") else "")
    output=subprocess.check_output(["ldd",str(resolved)],text=True,stderr=subprocess.STDOUT,env=env)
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
            install_dependency(dependency)

for source in sources[:-1]:
    install_dependencies(source)

for source in workload_sources:
    install_dependencies(source)

component_trees=[]
for item in workload.get("component_trees", []):
    if set(item) != {"source", "install_path", "package_manifest", "component"}:
        raise SystemExit("component tree must contain source, install_path, package_manifest and component")
    source=inputs/item["source"]
    destination=tree/item["install_path"]
    package_manifest_path=inputs/item["package_manifest"]
    if source.is_symlink() or not source.is_dir() or not package_manifest_path.is_file():
        raise SystemExit(f"missing materialized component tree: {item['source']}")
    package=json.load(open(package_manifest_path))
    if package.get("schema_version") != 1 or package.get("component") != item["component"]:
        raise SystemExit(f"component package identity mismatch: {item['component']}")
    files=package.get("files")
    if not isinstance(files,list) or not files:
        raise SystemExit(f"component package has no files: {item['component']}")
    expected=set()
    for fact in files:
        if fact.get("type") != "file" or set(fact) != {"path","type","mode","size","sha256"}:
            raise SystemExit(f"unsupported component package file fact: {item['component']}")
        relative=Path(fact["path"])
        if relative.is_absolute() or any(part in {"", ".", ".."} for part in relative.parts):
            raise SystemExit(f"invalid component package path: {fact['path']}")
        if relative.as_posix() in expected:
            raise SystemExit(f"duplicate component package path: {fact['path']}")
        expected.add(relative.as_posix())
        path=source/relative
        if path.is_symlink() or not path.is_file() or path.stat().st_size != fact["size"]:
            raise SystemExit(f"component package file differs: {path}")
        if hashlib.sha256(path.read_bytes()).hexdigest() != fact["sha256"]:
            raise SystemExit(f"component package SHA256 differs: {path}")
        target=destination/relative
        target.parent.mkdir(parents=True,exist_ok=True)
        shutil.copyfile(path,target)
        target.chmod(int(fact["mode"],8))
    actual={path.relative_to(source).as_posix() for path in source.rglob("*") if path.is_file() and not path.is_symlink()}
    if actual != expected:
        raise SystemExit(f"component package file set differs: {item['component']}")

# These binaries have stable guest paths created by the shell; their dependency
# closure still retains the toolchain absolute paths.
install_dependencies(shim)
install_dependencies(poweroff)

# glibc's LD_AUDIT namespace resolves the interpreter through its standard
# multiarch directory. The normalized dependency closure installs libc there
# and the actual loader at /lib64, so preserve the corresponding guest alias.
glibc = tree / "lib/x86_64-linux-gnu/libc.so.6"
loader = tree / "lib64/ld-linux-x86-64.so.2"
loader_alias = tree / "lib/x86_64-linux-gnu/ld-linux-x86-64.so.2"
if glibc.is_file() and loader.is_file():
    expected_target = "../../lib64/ld-linux-x86-64.so.2"
    if loader_alias.exists() or loader_alias.is_symlink():
        if not loader_alias.is_symlink() or os.readlink(loader_alias) != expected_target:
            raise SystemExit(f"guest dynamic-loader alias has unexpected shape: {loader_alias}")
    else:
        loader_alias.parent.mkdir(parents=True, exist_ok=True)
        os.symlink(expected_target, loader_alias)
PY

find "$TREE" -exec touch -h -d @0 {} +
python3 "$ROOT/scripts/write_newc.py" "$TREE" "$OUTPUT/initrd.cpio"
gzip -n -1 "$OUTPUT/initrd.cpio"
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
    "component_trees":[
        {
            "component":item["component"],
            "install_path":item["install_path"],
            "package_manifest":item["package_manifest"],
            "package_manifest_sha256":sha(Path(os.environ["INPUTS_PATH"]).parent/item["package_manifest"]),
        }
        for item in profile["workload"].get("component_trees",[])
    ],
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
