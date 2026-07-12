#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
    printf 'usage: %s CANDIDATE_JSON OUTPUT_DIR\n' "$0" >&2
    exit 2
fi

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly CANDIDATE=$(realpath "$1")
readonly OUTPUT_DIR=$2
readonly CONTRACT=$ROOT/manifests/seed-contract.json
readonly WORK=${OUTPUT_DIR}.download
[[ ! -e $OUTPUT_DIR && ! -e $WORK ]] || {
    echo 'error: output or download directory already exists' >&2
    exit 1
}

readarray -t candidate < <(python3 - "$CANDIDATE" <<'PY'
import json, sys
c=json.load(open(sys.argv[1]))
for key in ("repository","digest","archive_sha256","manifest_sha256"):
    print(c[key])
PY
)
readonly REPOSITORY=${candidate[0]}
readonly DIGEST=${candidate[1]}
readonly ARCHIVE_SHA=${candidate[2]}
readonly MANIFEST_SHA=${candidate[3]}
[[ $DIGEST == sha256:* ]]

readarray -t contract < <(python3 - "$CONTRACT" <<'PY'
import json, sys
c=json.load(open(sys.argv[1]))
print(c["artifact_repository"])
print(c["oras_image"])
PY
)
[[ $REPOSITORY == "${contract[0]}" ]]
readonly ORAS_IMAGE=${contract[1]}

mkdir -p "$WORK/blobs" "$WORK/extracted"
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

(cd "$WORK" && "${ORAS[@]}" pull "$REPOSITORY@$DIGEST" --output blobs)
mapfile -t blobs < <(find "$WORK/blobs" -mindepth 1 -maxdepth 1 -type f -printf '%f\n' | LC_ALL=C sort)
[[ ${#blobs[@]} -eq 2 ]]
[[ ${blobs[0]} == guest-seed.tar.zst && ${blobs[1]} == manifest.json ]]
[[ $(sha256sum "$WORK/blobs/guest-seed.tar.zst" | awk '{print $1}') == "$ARCHIVE_SHA" ]]
[[ $(sha256sum "$WORK/blobs/manifest.json" | awk '{print $1}') == "$MANIFEST_SHA" ]]

tar --use-compress-program=unzstd -tf "$WORK/blobs/guest-seed.tar.zst" | LC_ALL=C sort > "$WORK/archive.names"
printf 'bzImage\ninitrd.cpio.gz\npayload.ext4\n' | LC_ALL=C sort > "$WORK/expected.names"
cmp "$WORK/archive.names" "$WORK/expected.names"
if tar --use-compress-program=unzstd -tvf "$WORK/blobs/guest-seed.tar.zst" | awk '$1 !~ /^-/ { exit 1 }'; then :; else
    echo 'error: archive contains a non-regular entry' >&2
    exit 1
fi
tar --use-compress-program=unzstd --no-same-owner -xf "$WORK/blobs/guest-seed.tar.zst" -C "$WORK/extracted"
python3 "$ROOT/scripts/seed_artifact.py" verify-directory \
    --manifest "$WORK/blobs/manifest.json" \
    --directory "$WORK/extracted"
mv "$WORK/extracted" "$OUTPUT_DIR"

printf 'seed_fresh_pull=pass\nartifact_reference=%s@%s\noutput_dir=%s\n' \
    "$REPOSITORY" "$DIGEST" "$OUTPUT_DIR"
