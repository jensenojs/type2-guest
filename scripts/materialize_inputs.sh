#!/usr/bin/env bash
set -euo pipefail

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly ASKPASS=${ROOT}/scripts/cnb_git_askpass.sh
container_runtime=docker
profile=
work_root=
cache_root=
development_overrides=()
reuse_materialized=
reuse_sha256=

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

usage() {
    printf 'error: %s\n' "$*" >&2
    exit 2
}

hint() {
    cat <<'EOF'
agent_hint=problem=Guest construction must pull only the exact component artifacts declared by its selected guest profile.
agent_hint=role=Clones each profile-declared control commit, checks its official manifest byte-for-byte against the profile, then invokes the producer puller with an explicit container runtime.
agent_hint=profile=A Kimi profile and a tiny profile are independent input graphs. This command never selects one from the event name or a default workspace path.
agent_hint=outputs=One restored directory per input plus materialization.json containing the selected profile SHA256 and every control/artifact identity. Development overrides replace only an existing materialized file and record both byte identities plus the clean source checkout commit.
agent_hint=proves=The selected guest profile can recover its declared component files. It does not build, boot, or execute the guest.
agent_hint=next=Pass the same --profile and the output directory to build_guest.sh.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --help|-h)
            printf '%s\n' "usage: $0 --profile PROFILE_JSON --work-root ABSENT_PATH [--cache-root PATH] [--container-runtime docker|podman] [--reuse-materialized PATH --reuse-sha256 SHA256] [--development-override INPUT:PATH=SOURCE]... OUTPUT_DIR"
            exit 0 ;;
        --hint) hint; exit 0 ;;
        --profile)
            [[ $# -ge 2 ]] || usage "--profile requires a value"
            profile=$2; shift 2 ;;
        --work-root)
            [[ $# -ge 2 ]] || usage "--work-root requires a value"
            work_root=$2; shift 2 ;;
        --cache-root)
            [[ $# -ge 2 ]] || usage "--cache-root requires a value"
            cache_root=$2; shift 2 ;;
        --container-runtime)
            [[ $# -ge 2 ]] || usage "--container-runtime requires a value"
            container_runtime=$2; shift 2 ;;
        --development-override)
            [[ $# -ge 2 ]] || usage "--development-override requires INPUT:PATH=SOURCE"
            development_overrides+=("$2"); shift 2 ;;
        --reuse-materialized)
            [[ $# -ge 2 ]] || usage "--reuse-materialized requires a path"
            reuse_materialized=$2; shift 2 ;;
        --reuse-sha256)
            [[ $# -ge 2 ]] || usage "--reuse-sha256 requires a digest"
            reuse_sha256=$2; shift 2 ;;
        --) shift; break ;;
        -*) usage "unknown argument: $1" ;;
        *) break ;;
    esac
done
case "$container_runtime" in
    docker|podman) ;;
    *) usage "--container-runtime must be docker or podman" ;;
esac
[[ -n $profile ]] || usage "--profile is required"
[[ -n $work_root ]] || usage "--work-root is required"
if [[ -z $reuse_materialized && -n $reuse_sha256 ]] || [[ -n $reuse_materialized && -z $reuse_sha256 ]]; then
    usage "--reuse-materialized and --reuse-sha256 must be provided together"
fi
if [[ -n $cache_root && -n $reuse_materialized ]]; then
    usage "--cache-root cannot be combined with --reuse-materialized"
fi
[[ $# -eq 1 ]] || usage "usage: $0 --profile PROFILE_JSON --work-root ABSENT_PATH [--cache-root PATH] [--container-runtime docker|podman] [--development-override INPUT:PATH=SOURCE]... OUTPUT_DIR"
readonly OUTPUT=$(realpath -m "$1")
readonly PROFILE=$(realpath "$profile")
readonly WORK=$(realpath -m "$work_root")
if [[ -n $cache_root ]]; then
    [[ $cache_root == /* ]] || die "cache root must be absolute"
    cache_root=$(realpath -m "$cache_root")
fi
[[ ! -e $OUTPUT ]] || die "output already exists: $OUTPUT"
[[ $WORK == /* ]] || die "work root must be absolute"
[[ ! -e $WORK && ! -L $WORK ]] || die "work root already exists: $WORK"
[[ -d $(dirname -- "$WORK") && ! -L $(dirname -- "$WORK") ]] || die "work root parent must be an existing real directory"
case "$ROOT/" in "$WORK/"*) die "work root cannot contain the source repository" ;; esac
[[ $WORK != "$ROOT" ]] || die "work root cannot equal the source repository"
if [[ -z $reuse_materialized ]]; then
    : "${CNB_TOKEN_USER_NAME:?CNB_TOKEN_USER_NAME is required}"
    : "${CNB_TOKEN:?CNB_TOKEN is required}"
fi

for path in "$PROFILE" "$ASKPASS"; do
    [[ -f $path ]] || die "missing input: $path"
done
for command in git python3 "$container_runtime"; do
    command -v "$command" >/dev/null || die "missing command: $command"
done
if [[ -n $cache_root ]]; then
    command -v flock >/dev/null || die "missing command: flock"
fi

mkdir -p "$WORK/sources" "$WORK/pulls" "$WORK/cache-identities" "$OUTPUT"
if [[ -n $cache_root ]]; then
    mkdir -p "$cache_root"
    [[ -d $cache_root && ! -L $cache_root ]] || die "cache root must be a real directory: $cache_root"
fi

write_cache_identity() {
    local input_name=$1
    local identity_path=$2
    python3 - "$PROFILE" "$input_name" "$identity_path" <<'PY'
import hashlib, json, re, sys
from pathlib import Path

profile_path, name, output_path = sys.argv[1:]
if not re.fullmatch(r"[A-Za-z0-9._-]+", name):
    raise SystemExit(f"component name is not cache-path safe: {name}")
item = json.load(open(profile_path))["inputs"][name]
identity = {
    "schema_version": 1,
    "component": name,
    "control_repository": item["control_repository"],
    "control_commit": item["control_commit"],
    "manifest_path": item["manifest_path"],
    "artifact": item["artifact"],
}
canonical = (json.dumps(identity, sort_keys=True, separators=(",", ":")) + "\n").encode()
Path(output_path).write_bytes(canonical)
print(hashlib.sha256(canonical).hexdigest())
PY
}

check_cache_file_graph() {
    local action=$1
    local payload=$2
    local identity_path=$3
    local graph_path=$4
    python3 - "$action" "$payload" "$identity_path" "$graph_path" <<'PY'
import hashlib, json, os, stat, sys
from pathlib import Path

action, payload_value, identity_value, graph_value = sys.argv[1:]
payload = Path(payload_value)
identity = json.load(open(identity_value))
graph_path = Path(graph_value)
root = payload.resolve(strict=True)
if not root.is_dir() or payload.is_symlink():
    raise SystemExit("component cache payload must be a real directory")

nodes = []
for path in sorted(root.rglob("*"), key=lambda candidate: candidate.relative_to(root).as_posix()):
    relative = path.relative_to(root).as_posix()
    metadata = os.lstat(path)
    mode = f"{stat.S_IMODE(metadata.st_mode):04o}"
    if stat.S_ISLNK(metadata.st_mode):
        resolved = path.resolve(strict=True)
        if not resolved.is_relative_to(root):
            raise SystemExit(f"component cache contains an escaping symlink: {relative}")
        nodes.append({"path": relative, "type": "symlink", "mode": mode, "target": os.readlink(path)})
    elif stat.S_ISDIR(metadata.st_mode):
        nodes.append({"path": relative, "type": "directory", "mode": mode})
    elif stat.S_ISREG(metadata.st_mode):
        digest = hashlib.sha256()
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
        nodes.append({
            "path": relative,
            "type": "file",
            "mode": mode,
            "size": metadata.st_size,
            "sha256": digest.hexdigest(),
        })
    else:
        raise SystemExit(f"component cache contains an unsupported node: {relative}")

actual = {"schema_version": 1, "identity": identity, "file_graph": nodes}
if action == "seal":
    graph_path.write_text(json.dumps(actual, indent=2, sort_keys=True) + "\n")
elif action == "verify":
    expected = json.load(open(graph_path))
    if expected.get("identity") != identity:
        raise SystemExit("component cache identity differs")
    if expected != actual:
        raise SystemExit("component cache file graph differs")
else:
    raise SystemExit(f"unknown component cache action: {action}")
PY
}

ensure_component_source() {
    local input_name=$1
    local repository=$2
    local commit=$3
    local manifest_path=$4
    local source_dir=$5
    if [[ ! -d $source_dir ]]; then
        env GIT_ASKPASS="$ASKPASS" GIT_TERMINAL_PROMPT=0 GIT_LFS_SKIP_SMUDGE=1 \
            git clone --no-checkout --progress "$repository" "$source_dir"
        git -C "$source_dir" checkout --detach "$commit"
    fi
    [[ $(git -C "$source_dir" rev-parse HEAD) == "$commit" ]] || die "$input_name checkout mismatch"
    [[ $(git -C "$source_dir" rev-parse --is-shallow-repository) == false ]] || die "$input_name checkout is shallow"
    python3 - "$PROFILE" "$input_name" "$source_dir/$manifest_path" <<'PY'
import json, sys
profile, name, path = sys.argv[1:]
expected = json.load(open(profile))["inputs"][name]["artifact"]
actual = json.load(open(path))
if actual != expected:
    raise SystemExit(f"{name} artifact manifest differs from guest profile")
PY
}

if [[ -n $reuse_materialized ]]; then
    reuse_materialized=$(realpath "$reuse_materialized")
    [[ -d $reuse_materialized && ! -L $reuse_materialized ]] || die "reused materialization must be a real directory: $reuse_materialized"
    [[ -f $reuse_materialized/materialization.json ]] || die "reused materialization has no materialization.json"
    python3 - "$PROFILE" "$reuse_materialized" "$reuse_sha256" <<'PY'
import hashlib, json, os, sys
from pathlib import Path

profile_path, root_value, expected = sys.argv[1:]
root = Path(root_value)
if len(expected) != 64 or any(character not in "0123456789abcdef" for character in expected):
    raise SystemExit("reused materialization SHA256 must be lowercase hexadecimal")
digest = hashlib.sha256()
for path in sorted(candidate for candidate in root.rglob("*") if candidate.is_symlink() or candidate.is_file()):
    relative = path.relative_to(root).as_posix()
    if path.is_symlink():
        target = os.readlink(path)
        resolved = path.resolve(strict=True)
        if not resolved.is_relative_to(root.resolve()) or not resolved.is_file():
            raise SystemExit(f"reused materialization contains an escaping symlink: {relative}")
        fact = {"path": relative, "type": "symlink", "target": target}
    else:
        data = path.read_bytes()
        fact = {"path": relative, "type": "file", "sha256": hashlib.sha256(data).hexdigest(), "size": len(data)}
    digest.update((json.dumps(fact, sort_keys=True, separators=(",", ":")) + "\n").encode())
if digest.hexdigest() != expected:
    raise SystemExit("reused materialization file graph SHA256 differs")
profile = json.load(open(profile_path))
canonical = (json.dumps(profile, sort_keys=True, separators=(",", ":")) + "\n").encode()
materialization = json.load(open(root / "materialization.json"))
if materialization.get("guest_profile_sha256") != hashlib.sha256(canonical).hexdigest():
    raise SystemExit("reused materialization guest profile differs")
PY
    cp -a "$reuse_materialized/." "$OUTPUT/"
fi

mapfile -t components < <(python3 - "$PROFILE" <<'PY'
import json, sys
p=json.load(open(sys.argv[1]))
for name in sorted(p["inputs"]):
    value=p["inputs"][name]
    needs_source = any(item["input"] == name for item in p.get("source_files", []))
    print("\t".join((name,value["control_repository"],value["control_commit"],value["manifest_path"],str(int(needs_source)))))
PY
)

if [[ -z $reuse_materialized ]]; then
for row in "${components[@]}"; do
    IFS=$'\t' read -r name repository commit manifest_path needs_source <<<"$row"
    source_dir=${WORK}/sources/${name}
    output_dir=${OUTPUT}/${name}
    pull_work=${WORK}/pulls/${name}
    if [[ -n $cache_root ]]; then
        identity_path=${WORK}/cache-identities/${name}.json
        cache_key=$(write_cache_identity "$name" "$identity_path")
        component_cache_dir=${cache_root}/${name}
        cache_entry=${component_cache_dir}/${cache_key}
        cache_lock=${component_cache_dir}/${cache_key}.lock
        mkdir -p "$component_cache_dir"
        [[ -d $component_cache_dir && ! -L $component_cache_dir ]] || die "component cache directory must be real: $component_cache_dir"
        [[ ! -L $cache_lock ]] || die "component cache lock must not be a symlink: $cache_lock"
        exec {cache_lock_fd}>"$cache_lock"
        flock "$cache_lock_fd"
        if [[ -e $cache_entry || -L $cache_entry ]]; then
            [[ -d $cache_entry && ! -L $cache_entry ]] || die "component cache entry must be a real directory: $cache_entry"
            [[ -f $cache_entry/file-graph.json && ! -L $cache_entry/file-graph.json ]] || die "component cache entry has no real file graph: $cache_entry"
            check_cache_file_graph verify "$cache_entry/payload" "$identity_path" "$cache_entry/file-graph.json"
            mkdir "$output_dir"
            cp -a "$cache_entry/payload/." "$output_dir/"
            printf 'materialization_cache_status=hit input=%s key=%s\n' "$name" "$cache_key"
        else
            ensure_component_source "$name" "$repository" "$commit" "$manifest_path" "$source_dir"
            (
                cd "$source_dir"
                bash scripts/pull_component.sh \
                    --container-runtime "$container_runtime" \
                    --work-dir "$pull_work" \
                    "$manifest_path" "$output_dir"
            )
            cache_temp=$(mktemp -d "${component_cache_dir}/.${cache_key}.tmp.XXXXXX")
            mkdir "$cache_temp/payload"
            cp -a "$output_dir/." "$cache_temp/payload/"
            check_cache_file_graph seal "$cache_temp/payload" "$identity_path" "$cache_temp/file-graph.json"
            mv -T "$cache_temp" "$cache_entry"
            printf 'materialization_cache_status=miss input=%s key=%s\n' "$name" "$cache_key"
        fi
        flock -u "$cache_lock_fd"
        exec {cache_lock_fd}>&-
        if [[ $needs_source == 1 ]]; then
            ensure_component_source "$name" "$repository" "$commit" "$manifest_path" "$source_dir"
        fi
    else
        ensure_component_source "$name" "$repository" "$commit" "$manifest_path" "$source_dir"
        (
            cd "$source_dir"
            bash scripts/pull_component.sh \
                --container-runtime "$container_runtime" \
                --work-dir "$pull_work" \
                "$manifest_path" "$output_dir"
        )
    fi
done

# A guest executable that links an exact component library may also need a small
# amount of source-owned build input.  The profile declares each file or tree,
# its owning component and its destination under OUTPUT/source.  Extracting it
# from artifact.source_commit keeps headers and trigger source bound to the
# same bytes that produced the consumed component, rather than borrowing a
# host checkout or a different branch.
mapfile -t source_files < <(python3 - "$PROFILE" <<'PY'
import json, pathlib, sys

profile = json.load(open(sys.argv[1]))
for item in profile.get("source_files", []):
    if set(item) != {"input", "path", "install_path"}:
        raise SystemExit("source_files entry must contain input, path and install_path")
    name, source, destination = item["input"], pathlib.PurePosixPath(item["path"]), pathlib.PurePosixPath(item["install_path"])
    if name not in profile["inputs"]:
        raise SystemExit(f"source_files input is not a profile input: {name}")
    if source.is_absolute() or destination.is_absolute() or ".." in source.parts or ".." in destination.parts:
        raise SystemExit("source_files path must be a relative path without '..'")
    if not source.parts or not destination.parts:
        raise SystemExit("source_files path must not be empty")
    print("\t".join((name, profile["inputs"][name]["artifact"]["source_commit"], str(source), str(destination))))
PY
)

source_facts=$OUTPUT/source-files.json
printf '%s\n' '[]' > "$source_facts"
for row in "${source_files[@]}"; do
    IFS=$'\t' read -r name source_commit source_path install_path <<<"$row"
    source_dir=${WORK}/sources/${name}
    git -C "$source_dir" cat-file -e "${source_commit}:${source_path}"
    extract_dir=$(mktemp -d "$WORK/source-extract.XXXXXX")
    git -C "$source_dir" archive --format=tar "$source_commit" -- "$source_path" | tar -xf - -C "$extract_dir"
    extracted=$extract_dir/$source_path
    destination=$OUTPUT/$install_path
    [[ -e $extracted ]] || die "git archive omitted declared source path: $name:$source_path"
    mkdir -p "$(dirname -- "$destination")"
    if [[ -d $extracted ]]; then
        mkdir -p "$destination"
        cp -a "$extracted"/. "$destination"/
    else
        cp -a "$extracted" "$destination"
    fi
    python3 - "$source_facts" "$name" "$source_commit" "$source_path" "$install_path" "$destination" <<'PY'
import hashlib, json, os, stat, sys
from pathlib import Path

facts_path, name, commit, source_path, install_path, destination = sys.argv[1:]
root = Path(destination)
files = []
file_root = root.parent if root.is_file() else root
for path in sorted(([root] if root.is_file() else root.rglob("*")), key=lambda p: p.relative_to(file_root).as_posix()):
    if path.is_dir():
        continue
    if not path.is_file() or path.is_symlink():
        raise SystemExit(f"declared source extraction contains unsupported node: {path}")
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    files.append({"path": path.relative_to(file_root).as_posix(), "size": path.stat().st_size, "sha256": digest})
facts = json.load(open(facts_path))
facts.append({"input": name, "source_commit": commit, "source_path": source_path, "install_path": install_path, "files": files})
Path(facts_path).write_text(json.dumps(facts, indent=2, sort_keys=True) + "\n")
PY
    rm -rf "$extract_dir"
done

python3 - "$PROFILE" "$OUTPUT/materialization.json" <<'PY'
import hashlib, json, sys
from pathlib import Path

profile_path=Path(sys.argv[1])
output=Path(sys.argv[2])
profile=json.load(open(profile_path))
canonical=(json.dumps(profile,sort_keys=True,separators=(",",":"))+"\n").encode()
value={
    "schema_version":1,
    "guest_profile_sha256":hashlib.sha256(canonical).hexdigest(),
    "inputs":{
        name:{
            "control_repository":item["control_repository"],
            "control_commit":item["control_commit"],
            "manifest_path":item["manifest_path"],
            "artifact":item["artifact"],
        }
        for name,item in sorted(profile["inputs"].items())
    },
    "source_files": [],
}
output.write_text(json.dumps(value,indent=2,sort_keys=True)+"\n")
PY

python3 - "$OUTPUT/materialization.json" "$source_facts" <<'PY'
import json, sys

materialization_path, source_facts_path = sys.argv[1:]
materialization = json.load(open(materialization_path))
materialization["source_files"] = json.load(open(source_facts_path))
open(materialization_path, "w").write(json.dumps(materialization, indent=2, sort_keys=True) + "\n")
PY
rm -f "$source_facts"
fi

override_facts=$OUTPUT/development-overrides.json
printf '%s\n' '[]' > "$override_facts"
for override in "${development_overrides[@]}"; do
    [[ $override == *=* ]] || usage "development override must use INPUT:PATH=SOURCE: $override"
    destination_spec=${override%%=*}
    source=${override#*=}
    [[ $destination_spec == *:* && -n $source ]] || usage "development override must use INPUT:PATH=SOURCE: $override"
    input=${destination_spec%%:*}
    relative_path=${destination_spec#*:}
    source=$(realpath "$source")
    [[ -f $source && ! -L $source ]] || die "development override source must be a regular file: $source"

    python3 - "$PROFILE" "$input" "$relative_path" <<'PY'
import json, pathlib, sys

profile_path, input_name, value = sys.argv[1:]
profile = json.load(open(profile_path))
path = pathlib.PurePosixPath(value)
if input_name not in profile["inputs"]:
    raise SystemExit(f"development override input is not declared by the profile: {input_name}")
if path.is_absolute() or not path.parts or ".." in path.parts:
    raise SystemExit("development override path must be relative and remain inside its input")
PY

    destination=$OUTPUT/$input/$relative_path
    [[ -f $destination && ! -L $destination ]] || die "development override destination is not an existing materialized file: $input:$relative_path"
    source_root=$(git -C "$(dirname -- "$source")" rev-parse --show-toplevel)
    git -C "$source_root" diff --quiet
    git -C "$source_root" diff --cached --quiet
    source_commit=$(git -C "$source_root" rev-parse HEAD)
    source_path=$(realpath --relative-to="$source_root" "$source")
    source_repository=$(git -C "$source_root" remote get-url origin)

    python3 - "$override_facts" "$input" "$relative_path" "$destination" "$source_repository" "$source_commit" "$source_path" "$source" <<'PY'
import hashlib, json, sys
from pathlib import Path

facts_path, input_name, relative_path, destination, repository, commit, source_path, source = sys.argv[1:]
destination_path, source_file = Path(destination), Path(source)
def fact(path):
    data = path.read_bytes()
    return {"size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
facts = json.load(open(facts_path))
facts.append({
    "input": input_name,
    "path": relative_path,
    "artifact_file": fact(destination_path),
    "source_repository": repository,
    "source_commit": commit,
    "source_path": source_path,
    "override_file": fact(source_file),
})
Path(facts_path).write_text(json.dumps(facts, indent=2, sort_keys=True) + "\n")
PY
    cp --preserve=mode "$source" "$destination"
done

python3 - "$OUTPUT/materialization.json" "$override_facts" <<'PY'
import json, sys

materialization_path, facts_path = sys.argv[1:]
materialization = json.load(open(materialization_path))
merged = {
    (item["input"], item["path"]): item
    for item in materialization.get("development_overrides", [])
}
for item in json.load(open(facts_path)):
    key = (item["input"], item["path"])
    if key in merged:
        item["artifact_file"] = merged[key]["artifact_file"]
    merged[key] = item
materialization["development_overrides"] = [merged[key] for key in sorted(merged)]
open(materialization_path, "w").write(json.dumps(materialization, indent=2, sort_keys=True) + "\n")
PY
rm -f "$override_facts"

printf 'guest_inputs_materialized=pass\noutput_dir=%s\n' "$OUTPUT"
