#!/usr/bin/env bash
set -euo pipefail

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

usage() {
    printf '%s\n' "usage: $0 --profile PROFILE_JSON --contract ARTIFACT_CONTRACT_JSON --output-name NAME GUEST_BUILD_DIR" >&2
}

hint() {
    cat <<'EOF'
agent_hint=problem=A guest payload needs an immutable OCI identity tied to exactly the profile that produced its initrd.
agent_hint=role=Packages the two verified guest output files, records the exact source/profile/contract/build manifest, and emits one explicitly named component-candidate descriptor.
agent_hint=identity=The profile component and artifact-contract component must match. Kimi and tiny guests therefore publish as distinct component identities even though they use the same assembler.
agent_hint=proves=One deterministic OCI artifact can be fresh-pulled by pull_guest.sh. It does not prove a guest boot or runtime behavior.
agent_hint=next=Use component_candidate.py stage with this profile/contract, then the matching fresh-pull event.
EOF
}

profile=
contract_path=
output_name=
while [[ $# -gt 0 ]]; do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --hint) hint; exit 0 ;;
        --profile)
            [[ $# -ge 2 ]] || { usage; exit 2; }
            profile=$2; shift 2 ;;
        --contract)
            [[ $# -ge 2 ]] || { usage; exit 2; }
            contract_path=$2; shift 2 ;;
        --output-name)
            [[ $# -ge 2 ]] || { usage; exit 2; }
            output_name=$2; shift 2 ;;
        -*) printf 'error: unknown argument: %s\n' "$1" >&2; exit 2 ;;
        *) break ;;
    esac
done
[[ -n $profile && -n $contract_path && -n $output_name && $output_name =~ ^[a-z0-9][a-z0-9-]*$ && $# -eq 1 ]] || {
    usage
    exit 2
}

readonly BUILD=$(realpath "$1")
readonly PROFILE=$(realpath "$profile")
readonly CONTRACT=$(realpath "$contract_path")
readonly WORK=${ROOT}/.work/guest/publish
readonly STAGE=${WORK}/stage
readonly SOURCE_COMMIT=$(git -C "$ROOT" rev-parse HEAD)

[[ -z $(git -C "$ROOT" status --porcelain=v1 --untracked-files=all) ]] || {
    printf '%s\n' 'error: source checkout is dirty' >&2
    exit 1
}
for name in bzImage initrd.cpio.gz guest-build-manifest.json; do
    [[ -f $BUILD/$name ]] || { printf 'error: missing build output: %s\n' "$name" >&2; exit 1; }
done
for path in "$PROFILE" "$CONTRACT"; do
    [[ -f $path ]] || { printf 'error: missing declaration: %s\n' "$path" >&2; exit 1; }
done

readarray -t contract < <(python3 - "$CONTRACT" <<'PY'
import json,sys
c=json.load(open(sys.argv[1]))
for key in ("artifact_repository","oras_image","artifact_type","archive_media_type","manifest_media_type"):
    print(c[key])
PY
)
readonly REPOSITORY=${contract[0]}
readonly ORAS_IMAGE=${contract[1]}
readonly ARTIFACT_TYPE=${contract[2]}
readonly ARCHIVE_MEDIA_TYPE=${contract[3]}
readonly MANIFEST_MEDIA_TYPE=${contract[4]}

rm -rf "$WORK"
mkdir -p "$STAGE"
install -m 0644 "$BUILD/bzImage" "$STAGE/bzImage"
install -m 0644 "$BUILD/initrd.cpio.gz" "$STAGE/initrd.cpio.gz"
python3 "$ROOT/scripts/guest_artifact.py" create-manifest \
    --payload "$STAGE" --profile "$PROFILE" --contract "$CONTRACT" \
    --build-manifest "$BUILD/guest-build-manifest.json" \
    --source-commit "$SOURCE_COMMIT" --output "$WORK/manifest.json"

printf 'bzImage\0initrd.cpio.gz\0' >"$WORK/archive-files.list"
for run in 1 2; do
    tar --format=posix --directory="$STAGE" --no-recursion \
        --mtime=@0 --owner=0 --group=0 --numeric-owner \
        --pax-option=delete=atime,delete=ctime --null \
        --files-from="$WORK/archive-files.list" -cf "$WORK/guest-${run}.tar"
    zstd -q -T1 -3 -f "$WORK/guest-${run}.tar" -o "$WORK/guest-${run}.tar.zst"
done
cmp "$WORK/guest-1.tar.zst" "$WORK/guest-2.tar.zst"
mv "$WORK/guest-1.tar.zst" "$WORK/component.tar.zst"

readonly ORAS_BIN=${WORK}/oras
oras_container=$(docker create "$ORAS_IMAGE")
trap 'docker rm -f "${oras_container:-}" >/dev/null 2>&1 || true' EXIT
docker cp "${oras_container}:/bin/oras" "$ORAS_BIN"
docker rm "$oras_container" >/dev/null
oras_container=
chmod +x "$ORAS_BIN"

tag_id=${CNB_BUILD_ID:-local}
tag_id=${tag_id//[^a-zA-Z0-9_.-]/-}
readonly REFERENCE=${REPOSITORY}:candidate-${tag_id}-${SOURCE_COMMIT:0:12}
(cd "$WORK" && "$ORAS_BIN" push "$REFERENCE" \
    --artifact-type "$ARTIFACT_TYPE" \
    "component.tar.zst:${ARCHIVE_MEDIA_TYPE}" \
    "manifest.json:${MANIFEST_MEDIA_TYPE}" --format json >push.json)

readonly DIGEST=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["digest"])' "$WORK/push.json")
readonly ARCHIVE_SHA=$(sha256sum "$WORK/component.tar.zst" | awk '{print $1}')
readonly MANIFEST_SHA=$(sha256sum "$WORK/manifest.json" | awk '{print $1}')
readonly PROFILE_SHA=$(python3 - "$PROFILE" <<'PY'
import hashlib,json,sys
v=json.load(open(sys.argv[1]))
print(hashlib.sha256((json.dumps(v,sort_keys=True,separators=(",",":"))+"\n").encode()).hexdigest())
PY
)
python3 - "$REPOSITORY" "$DIGEST" "$SOURCE_COMMIT" "$PROFILE_SHA" "$ARCHIVE_SHA" "$MANIFEST_SHA" >"$WORK/candidate.json" <<'PY'
import json,sys
keys=("repository","digest","source_commit","profile_sha256","archive_sha256","manifest_sha256")
json.dump(dict(zip(keys,sys.argv[1:])),sys.stdout,indent=2,sort_keys=True)
print()
PY

printf 'component_publish=pass\nartifact_reference=%s@%s\narchive_sha256=%s\nmanifest_sha256=%s\n' \
    "$REPOSITORY" "$DIGEST" "$ARCHIVE_SHA" "$MANIFEST_SHA"
printf '=== CNB_OUTPUT_BEGIN %s ===\n' "$output_name"
python3 - "$WORK/candidate.json" "$output_name" <<'PY'
import json,sys
candidate=json.load(open(sys.argv[1]))
json.dump({"schema_version":1,"name":sys.argv[2],"kind":"component-candidate","transport":"inline-json","payload":candidate},sys.stdout,indent=2,sort_keys=True)
print()
PY
printf '=== CNB_OUTPUT_END %s ===\n' "$output_name"
