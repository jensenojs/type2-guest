#!/usr/bin/env bash
set -euo pipefail

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

usage() {
    printf '%s\n' "usage: $0 --profile PROFILE --input linux-cxl-type2=OUTPUTS --input cxlmemsim=OUTPUTS --input llama-cpp=OUTPUTS --input cxlagent=PATH --execution-root DIR --cache-root DIR" >&2
}

profile=
linux_cxl_type2=
cxlmemsim=
llama_cpp=
cxlagent=
execution_root=
cache_root=
while [[ $# -gt 0 ]]; do
    case "$1" in
        --profile) [[ $# -ge 2 ]] || die "--profile requires a path"; profile=$2; shift 2 ;;
        --input)
            [[ $# -ge 2 ]] || die "--input requires NAME=PATH"
            case "$2" in
                linux-cxl-type2=*) linux_cxl_type2=${2#linux-cxl-type2=} ;;
                cxlmemsim=*) cxlmemsim=${2#cxlmemsim=} ;;
                llama-cpp=*) llama_cpp=${2#llama-cpp=} ;;
                cxlagent=*) cxlagent=${2#cxlagent=} ;;
                *) die "unsupported input: ${2%%=*}" ;;
            esac
            shift 2 ;;
        --execution-root) [[ $# -ge 2 ]] || die "--execution-root requires a path"; execution_root=$2; shift 2 ;;
        --cache-root) [[ $# -ge 2 ]] || die "--cache-root requires a path"; cache_root=$2; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done
[[ -n $profile && -n $linux_cxl_type2 && -n $cxlmemsim && -n $llama_cpp && -n $cxlagent && -n $execution_root && -n $cache_root ]] || { usage; die "all arguments are required"; }
[[ -f $profile ]] || die "missing profile: $profile"
[[ -d $cxlagent ]] || die "missing CXLAgent payload: $cxlagent"
[[ ! -e $execution_root ]] || die "execution root already exists: $execution_root"
[[ -d $cache_root ]] || die "cache root is not a directory: $cache_root"

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly OUTPUTS=$execution_root/outputs
readonly OUTPUT=$OUTPUTS/payload
readonly COMPOSED=$execution_root/inputs
readonly EFFECTIVE_PROFILE=$execution_root/effective-profile.json
mkdir -p "$OUTPUTS"
python3 "$ROOT/scripts/compose_component_inputs.py" compose \
    --profile "$profile" \
    --component "linux-cxl-type2=$linux_cxl_type2" \
    --component "cxlmemsim=$cxlmemsim" \
    --component "llama-cpp=$llama_cpp" \
    --output "$COMPOSED" \
    --effective-profile "$EFFECTIVE_PROFILE"
python3 - "$cxlagent" "$COMPOSED" <<'PY'
import hashlib
import json
import shutil
import sys
from pathlib import Path

source = Path(sys.argv[1])
destination = Path(sys.argv[2])
expected = {
    "cxlagent/__init__.py",
    "cxlagent/capture.py",
    "cxlagent/cli.py",
    "cxlagent/evidence.py",
    "manifest/component.json",
    "manifest/files.sha256",
}
actual = {
    path.relative_to(source).as_posix()
    for path in source.rglob("*")
    if path.is_file() and not path.is_symlink()
}
if actual != expected:
    raise SystemExit(f"CXLAgent payload shape differs: {sorted(actual ^ expected)}")

declared = {}
for line in (source / "manifest/files.sha256").read_text().splitlines():
    digest, relative = line.split("  ", 1)
    declared[relative] = digest
if set(declared) != expected - {"manifest/files.sha256"}:
    raise SystemExit("CXLAgent files.sha256 shape differs")
for relative, digest in declared.items():
    if hashlib.sha256((source / relative).read_bytes()).hexdigest() != digest:
        raise SystemExit(f"CXLAgent payload SHA256 differs: {relative}")

component = json.loads((source / "manifest/component.json").read_text())
if component.get("schema") != "cxlagent.component/v1" or component.get("component") != "cxlagent":
    raise SystemExit("CXLAgent component identity differs")

tree = destination / "cxlagent"
shutil.copytree(source, tree)
files = []
for relative in sorted(expected):
    path = source / relative
    files.append({
        "path": relative,
        "type": "file",
        "mode": f"{path.stat().st_mode & 0o777:04o}",
        "size": path.stat().st_size,
        "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
    })
(destination / "cxlagent-package-manifest.json").write_text(json.dumps({
    "component": "cxlagent",
    "files": files,
}, indent=2, sort_keys=True) + "\n")
PY
CCACHE_DIR=$cache_root bash "$ROOT/scripts/build_guest.sh" --profile "$EFFECTIVE_PROFILE" "$COMPOSED" "$OUTPUT"
bash "$ROOT/scripts/verify_guest.sh" --profile "$EFFECTIVE_PROFILE" "$OUTPUT" "$OUTPUT/guest-build-manifest.json"
python3 "$ROOT/scripts/guest_artifact.py" create-manifest \
    --payload "$OUTPUT" \
    --profile "$EFFECTIVE_PROFILE" \
    --contract "$ROOT/manifests/type2-tiny-guest-artifact-contract.json" \
    --build-manifest "$OUTPUT/guest-build-manifest.json" \
    --source-commit "$(git -C "$ROOT" rev-parse HEAD)" \
    --output "$OUTPUTS/manifest.json"
printf 'local_component=pass\noutput_manifest=%s\n' "$OUTPUTS/manifest.json"
