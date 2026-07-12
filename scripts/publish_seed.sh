#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 3 ]]; then
    printf 'usage: %s KERNEL INITRD PAYLOAD\n' "$0" >&2
    exit 2
fi

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly KERNEL=$(realpath "$1")
readonly INITRD=$(realpath "$2")
readonly PAYLOAD=$(realpath "$3")
readonly INPUTS=$ROOT/manifests/inputs.json
readonly CONTRACT=$ROOT/manifests/seed-contract.json
readonly WORK=$ROOT/.work/seed/publish
readonly STAGE=$WORK/stage
readonly SOURCE_COMMIT=$(git -C "$ROOT" rev-parse HEAD)

[[ -z $(git -C "$ROOT" status --porcelain=v1 --untracked-files=all) ]] || {
    echo 'error: source checkout is dirty' >&2
    exit 1
}
for command in python3 tar zstd sha256sum cmp git find sort ln; do
    command -v "$command" >/dev/null 2>&1 || {
        echo "error: missing command: $command" >&2
        exit 1
    }
done

readarray -t contract < <(python3 - "$CONTRACT" <<'PY'
import json, sys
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

[[ $WORK == "$ROOT/.work/seed/publish" ]]
rm -rf "$WORK"
mkdir -p "$STAGE"
ln "$KERNEL" "$STAGE/bzImage"
ln "$INITRD" "$STAGE/initrd.cpio.gz"
ln "$PAYLOAD" "$STAGE/payload.ext4"

python3 "$ROOT/scripts/seed_artifact.py" create-manifest \
    --inputs "$INPUTS" \
    --kernel "$STAGE/bzImage" \
    --initrd "$STAGE/initrd.cpio.gz" \
    --payload "$STAGE/payload.ext4" \
    --source-commit "$SOURCE_COMMIT" \
    --output "$WORK/manifest.json"

find "$STAGE" -mindepth 1 -maxdepth 1 -type f -printf '%P\0' | LC_ALL=C sort -z > "$WORK/archive-files.list"
for run in 1 2; do
    tar --format=posix --sparse --hard-dereference --directory="$STAGE" --no-recursion \
        --mtime=@0 --owner=0 --group=0 --numeric-owner \
        --pax-option=delete=atime,delete=ctime --null \
        --files-from="$WORK/archive-files.list" \
        -cf "$WORK/seed-${run}.tar"
    zstd -q -T1 -10 -f "$WORK/seed-${run}.tar" -o "$WORK/seed-${run}.tar.zst"
done
cmp "$WORK/seed-1.tar.zst" "$WORK/seed-2.tar.zst"
mv "$WORK/seed-1.tar.zst" "$WORK/guest-seed.tar.zst"

tar --use-compress-program=unzstd -tf "$WORK/guest-seed.tar.zst" | LC_ALL=C sort > "$WORK/archive.names"
printf 'bzImage\ninitrd.cpio.gz\npayload.ext4\n' | LC_ALL=C sort > "$WORK/expected.names"
cmp "$WORK/archive.names" "$WORK/expected.names"

readonly ORAS_RUNTIME=${ORAS_RUNTIME:?set ORAS_RUNTIME to podman or docker}
declare -a ORAS
oras_container=
case "$ORAS_RUNTIME" in
    docker)
        command -v docker >/dev/null || { echo 'error: docker is required' >&2; exit 1; }
        readonly ORAS_BIN=$WORK/oras
        oras_container=$(docker create "$ORAS_IMAGE")
        trap 'if [[ -n ${oras_container:-} ]]; then docker rm -f "$oras_container" >/dev/null 2>&1 || true; fi' EXIT
        docker cp "${oras_container}:/bin/oras" "$ORAS_BIN"
        docker rm "$oras_container" >/dev/null
        oras_container=
        chmod +x "$ORAS_BIN"
        ORAS=("$ORAS_BIN")
        ;;
    podman)
        command -v podman >/dev/null || { echo 'error: podman is required' >&2; exit 1; }
        readonly REGISTRY_AUTH_FILE=${REGISTRY_AUTH_FILE:?REGISTRY_AUTH_FILE is required for podman}
        [[ -f $REGISTRY_AUTH_FILE ]] || { echo 'error: registry auth file does not exist' >&2; exit 1; }
        ORAS=(podman run --rm --user 0 --http-proxy=false --security-opt label=disable
            -v "$WORK:/workspace" -v "$REGISTRY_AUTH_FILE:/root/.docker/config.json:ro"
            -w /workspace "$ORAS_IMAGE")
        ;;
    *)
        echo "error: unsupported ORAS_RUNTIME: $ORAS_RUNTIME" >&2
        exit 1
        ;;
esac
"${ORAS[@]}" version

tag_id=${CNB_BUILD_ID:-local}
tag_id=${tag_id//[^a-zA-Z0-9_.-]/-}
readonly TAG="candidate-${tag_id}-${SOURCE_COMMIT:0:12}"
readonly REFERENCE=${REPOSITORY}:${TAG}
(cd "$WORK" && "${ORAS[@]}" push "$REFERENCE" \
    --artifact-type "$ARTIFACT_TYPE" \
    "guest-seed.tar.zst:${ARCHIVE_MEDIA_TYPE}" \
    "manifest.json:${MANIFEST_MEDIA_TYPE}" \
    --format json > push.json)

readonly DIGEST=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["digest"])' "$WORK/push.json")
[[ $DIGEST == sha256:* ]]
readonly ARCHIVE_SHA=$(sha256sum "$WORK/guest-seed.tar.zst" | awk '{print $1}')
readonly MANIFEST_SHA=$(sha256sum "$WORK/manifest.json" | awk '{print $1}')
python3 - "$REPOSITORY" "$DIGEST" "$SOURCE_COMMIT" "$ARCHIVE_SHA" "$MANIFEST_SHA" > "$WORK/candidate.json" <<'PY'
import json, sys
keys=("repository","digest","source_commit","archive_sha256","manifest_sha256")
json.dump(dict(zip(keys,sys.argv[1:])),sys.stdout,indent=2,sort_keys=True)
print()
PY

printf 'seed_publish=pass\nartifact_reference=%s@%s\narchive_sha256=%s\nmanifest_sha256=%s\n' \
    "$REPOSITORY" "$DIGEST" "$ARCHIVE_SHA" "$MANIFEST_SHA"
printf '%s\n' '=== SEED_CANDIDATE_JSON_BEGIN ==='
cat "$WORK/candidate.json"
printf '%s\n' '=== SEED_CANDIDATE_JSON_END ==='
