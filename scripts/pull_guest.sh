#!/usr/bin/env bash
set -euo pipefail

container_runtime=docker
profile=
contract_path=
artifact_roundtrip=0

usage() {
    printf '%s\n' "usage: $0 --profile PROFILE_JSON --contract ARTIFACT_CONTRACT_JSON [--container-runtime docker|podman] [--artifact-roundtrip] CANDIDATE_JSON OUTPUT_DIR" >&2
}

hint() {
    cat <<'EOF'
agent_hint=problem=A candidate digest alone is insufficient when the guest profile, component identity, or initramfs graph can drift.
agent_hint=role=Fresh-pulls one declared candidate, validates its OCI blobs and profile/contract identity, extracts its two guest files, and reruns verify_guest.sh with the same profile.
agent_hint=identity=The profile component and contract component must match the OCI manifest component. Use the tiny profile/contract only for the tiny guest candidate.
agent_hint=proves=The exact published guest payload can be recovered and its guest file graph matches its build manifest.
agent_hint=does_not_prove=It does not launch QEMU or establish Type-2/Kimi correctness.
agent_hint=next=Promote the candidate with component_candidate.py, then compose the appropriate cxl-lab run manifest.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --hint) hint; exit 0 ;;
        --profile)
            [[ $# -ge 2 ]] || { printf 'error: --profile requires a value\n' >&2; exit 2; }
            profile=$2; shift 2 ;;
        --contract)
            [[ $# -ge 2 ]] || { printf 'error: --contract requires a value\n' >&2; exit 2; }
            contract_path=$2; shift 2 ;;
        --container-runtime)
            [[ $# -ge 2 ]] || { printf 'error: --container-runtime requires a value\n' >&2; exit 2; }
            container_runtime=$2; shift 2 ;;
        --artifact-roundtrip)
            artifact_roundtrip=1; shift ;;
        --) shift; break ;;
        -*) printf 'error: unknown argument: %s\n' "$1" >&2; exit 2 ;;
        *) break ;;
    esac
done
[[ -n $profile && -n $contract_path && $# -eq 2 ]] || { usage; exit 2; }

case "$container_runtime" in
    docker|podman) ;;
    *) printf 'error: --container-runtime must be docker or podman\n' >&2; exit 2 ;;
esac
command -v "$container_runtime" >/dev/null 2>&1 || {
    printf 'error: missing container runtime: %s\n' "$container_runtime" >&2
    exit 1
}

readonly ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly CANDIDATE=$(realpath "$1")
readonly OUTPUT=$2
readonly CONTRACT=$(realpath "$contract_path")
readonly PROFILE=$(realpath "$profile")
readonly WORK=${ROOT}/.work/guest/fresh-pull
[[ ! -e $OUTPUT ]] || { printf 'error: output exists: %s\n' "$OUTPUT" >&2; exit 1; }
for path in "$CANDIDATE" "$CONTRACT" "$PROFILE"; do
    [[ -f $path ]] || { printf 'error: missing input: %s\n' "$path" >&2; exit 1; }
done

readarray -t candidate < <(python3 - "$CANDIDATE" <<'PY'
import json,sys
c=json.load(open(sys.argv[1]))
required={"repository","digest","source_commit","profile_sha256","archive_sha256","manifest_sha256"}
if set(c)!=required or not c["digest"].startswith("sha256:"):
    raise SystemExit("invalid candidate manifest")
for key in ("repository","digest","source_commit","profile_sha256","archive_sha256","manifest_sha256"):
    print(c[key])
PY
)
readonly REPOSITORY=${candidate[0]}
readonly DIGEST=${candidate[1]}
readonly SOURCE_COMMIT=${candidate[2]}
readonly PROFILE_SHA=${candidate[3]}
readonly ARCHIVE_SHA=${candidate[4]}
readonly MANIFEST_SHA=${candidate[5]}

readarray -t contract < <(python3 - "$CONTRACT" <<'PY'
import json,sys
c=json.load(open(sys.argv[1])); print(c["artifact_repository"]); print(c["oras_image"]); print(c["source_repository"]); print(c["toolchain_image"])
PY
)
[[ $REPOSITORY == "${contract[0]}" ]]
readonly ORAS_IMAGE=${contract[1]}

rm -rf "$WORK"
mkdir -p "$WORK/pulled" "$WORK/extracted"
readonly ORAS_BIN=${WORK}/oras
oras_container=$("$container_runtime" create "$ORAS_IMAGE")
trap '"$container_runtime" rm -f "${oras_container:-}" >/dev/null 2>&1 || true' EXIT
"$container_runtime" cp "${oras_container}:/bin/oras" "$ORAS_BIN"
"$container_runtime" rm "$oras_container" >/dev/null
oras_container=
chmod +x "$ORAS_BIN"
"$ORAS_BIN" pull "${REPOSITORY}@${DIGEST}" --output "$WORK/pulled" --format json >"$WORK/pull.json"

printf '%s  %s\n' "$ARCHIVE_SHA" "$WORK/pulled/component.tar.zst" | sha256sum --check
printf '%s  %s\n' "$MANIFEST_SHA" "$WORK/pulled/manifest.json" | sha256sum --check
python3 - "$WORK/pulled/manifest.json" "$PROFILE" "$SOURCE_COMMIT" "$PROFILE_SHA" "${contract[2]}" "${contract[3]}" <<'PY'
import hashlib,json,sys
manifest=json.load(open(sys.argv[1])); profile=json.load(open(sys.argv[2]))
expected=(json.dumps(profile,sort_keys=True,separators=(",",":"))+"\n").encode()
if hashlib.sha256(expected).hexdigest()!=sys.argv[4]: raise SystemExit("candidate profile hash mismatch")
if profile.get("component") != manifest.get("component"): raise SystemExit("profile component does not match artifact manifest")
if manifest["source"]!={"repository":sys.argv[5],"commit":sys.argv[3]}: raise SystemExit("source identity mismatch")
if manifest["build"]!={"profile_sha256":sys.argv[4],"toolchain_image":sys.argv[6]}: raise SystemExit("build identity mismatch")
PY

mapfile -t archive_names < <(tar --use-compress-program=unzstd -tf "$WORK/pulled/component.tar.zst" | LC_ALL=C sort)
[[ ${#archive_names[@]} -eq 2 && ${archive_names[0]} == bzImage && ${archive_names[1]} == initrd.cpio.gz ]]
if tar --use-compress-program=unzstd -tvf "$WORK/pulled/component.tar.zst" | awk '$1 !~ /^-/ { exit 1 }'; then :; else
    printf '%s\n' 'error: guest artifact contains a non-regular entry' >&2
    exit 1
fi
tar --use-compress-program=unzstd --no-same-owner -xf "$WORK/pulled/component.tar.zst" -C "$WORK/extracted"
python3 "$ROOT/scripts/guest_artifact.py" verify-directory --manifest "$WORK/pulled/manifest.json" --directory "$WORK/extracted"
if [[ $artifact_roundtrip == 0 ]]; then
    python3 "$ROOT/scripts/guest_artifact.py" extract-build-manifest --manifest "$WORK/pulled/manifest.json" --output "$WORK/guest-build-manifest.json"
    bash "$ROOT/scripts/verify_guest.sh" --profile "$PROFILE" "$WORK/extracted" "$WORK/guest-build-manifest.json"
fi
mkdir -p "$(dirname -- "$OUTPUT")"
mv "$WORK/extracted" "$OUTPUT"
if [[ $artifact_roundtrip == 1 ]]; then
    printf 'component_artifact_roundtrip=pass\nartifact_reference=%s@%s\nrestored_payload=%s\n' "$REPOSITORY" "$DIGEST" "$OUTPUT"
else
    printf 'component_fresh_pull=pass\nartifact_reference=%s@%s\nrestored_payload=%s\n' "$REPOSITORY" "$DIGEST" "$OUTPUT"
fi
