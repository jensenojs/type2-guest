#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
    printf 'usage: %s GUEST_BUILD_DIR\n' "$0" >&2
    exit 2
fi

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly BUILD=$(realpath "$1")
readonly PROFILE=${ROOT}/manifests/guest-profile.json
readonly CONTRACT=${ROOT}/manifests/artifact-contract.json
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
    zstd -q -T1 -19 -f "$WORK/guest-${run}.tar" -o "$WORK/guest-${run}.tar.zst"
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
printf '%s\n' '=== CNB_OUTPUT_BEGIN component-candidate ==='
python3 - "$WORK/candidate.json" <<'PY'
import json,sys
candidate=json.load(open(sys.argv[1]))
json.dump({"schema_version":1,"name":"component-candidate","kind":"component-candidate","transport":"inline-json","payload":candidate},sys.stdout,indent=2,sort_keys=True)
print()
PY
printf '%s\n' '=== CNB_OUTPUT_END component-candidate ==='
