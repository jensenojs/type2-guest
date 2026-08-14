#!/usr/bin/env python3
"""Compose one guest input tree from exact component outputs."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import stat
from pathlib import Path, PurePosixPath


HEX = frozenset("0123456789abcdef")


def fail(message: str) -> None:
    raise SystemExit(message)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def canonical_sha256(value: object) -> str:
    encoded = (json.dumps(value, sort_keys=True, separators=(",", ":")) + "\n").encode()
    return hashlib.sha256(encoded).hexdigest()


def file_facts(root: Path) -> list[dict[str, object]]:
    facts: list[dict[str, object]] = []
    for path in sorted(root.rglob("*"), key=lambda item: item.relative_to(root).as_posix()):
        relative = path.relative_to(root).as_posix()
        metadata = os.lstat(path)
        mode = f"{stat.S_IMODE(metadata.st_mode):04o}"
        if stat.S_ISDIR(metadata.st_mode):
            continue
        if stat.S_ISLNK(metadata.st_mode):
            resolved = path.resolve(strict=True)
            if not resolved.is_relative_to(root.resolve()) or not resolved.is_file():
                fail(f"component payload contains an escaping symlink: {relative}")
            facts.append(
                {"path": relative, "type": "symlink", "mode": mode, "link_target": os.readlink(path)}
            )
            continue
        if not stat.S_ISREG(metadata.st_mode):
            fail(f"component payload contains an unsupported node: {relative}")
        facts.append(
            {
                "path": relative,
                "type": "file",
                "mode": mode,
                "size": metadata.st_size,
                "sha256": sha256(path),
            }
        )
    return facts


def source_commit(name: str, manifest: dict[str, object]) -> str:
    source = manifest.get("source")
    if not isinstance(source, dict):
        fail(f"component manifest has no source identity: {name}")
    if set(source) == {"repository", "commit"}:
        if not isinstance(source["repository"], str) or not source["repository"]:
            fail(f"component manifest has invalid source repository: {name}")
        commit = source["commit"]
    elif set(source) == {"official_artifact"}:
        official = source["official_artifact"]
        if not isinstance(official, dict):
            fail(f"component manifest has invalid official source identity: {name}")
        commit = official.get("source_commit")
    else:
        fail(f"component manifest must declare exactly one source variant: {name}")
    if not isinstance(commit, str) or len(commit) != 40 or any(c not in HEX for c in commit):
        fail(f"component manifest has invalid source commit: {name}")
    return commit


def load_component_output(name: str, outputs: Path) -> tuple[Path, dict[str, object]]:
    if not outputs.is_dir() or outputs.is_symlink():
        fail(f"component outputs must be a real directory: {name}={outputs}")
    manifest_path = outputs / "manifest.json"
    payload = outputs / "payload"
    if not manifest_path.is_file() or manifest_path.is_symlink():
        fail(f"component output has no real manifest.json: {name}")
    if not payload.is_dir() or payload.is_symlink():
        fail(f"component output has no real payload directory: {name}")
    manifest = json.loads(manifest_path.read_text())
    if not isinstance(manifest, dict) or manifest.get("component") != name:
        fail(f"component manifest identity differs: expected {name}")
    declared = manifest.get("files")
    if not isinstance(declared, list) or declared != file_facts(payload):
        fail(f"component payload file graph differs from manifest: {name}")
    return payload, {
        "manifest_sha256": sha256(manifest_path),
        "source_commit": source_commit(name, manifest),
        "manifest": manifest,
    }


def declared_path(value: object, label: str) -> PurePosixPath:
    if not isinstance(value, str):
        fail(f"{label} must be a normalized relative path")
    path = PurePosixPath(value)
    if path.is_absolute() or not path.parts or ".." in path.parts or str(path) != value:
        fail(f"{label} must be a normalized relative path")
    return path


def source_file_plan(
    profile: dict[str, object], identities: dict[str, object]
) -> list[dict[str, object]]:
    plans: list[dict[str, object]] = []
    destinations: set[PurePosixPath] = set()
    payload_files = {
        PurePosixPath(name) / fact["path"]
        for name, identity in identities.items()
        for fact in identity["manifest"]["files"]
    }
    for item in profile.get("source_files", []):
        if not isinstance(item, dict) or set(item) != {"input", "path", "install_path"}:
            fail("source_files entry must contain input, path and install_path")
        name = item["input"]
        if not isinstance(name, str) or name not in identities:
            fail(f"source_files input is not a component output: {name}")
        source = declared_path(item["path"], "source_files path")
        destination = declared_path(item["install_path"], "source_files install_path")
        manifest = identities[name]["manifest"]
        declared = manifest["files"]
        exact = [fact for fact in declared if fact.get("path") == str(source)]
        prefix = f"{source}/"
        descendants = [fact for fact in declared if fact.get("path", "").startswith(prefix)]
        if exact and descendants:
            fail(f"source_files path is both a file and directory: {name}:{source}")
        selected = exact or descendants
        if not selected:
            fail(f"source_files path is absent from component manifest: {name}:{source}")
        if any(fact.get("type") != "file" for fact in selected):
            fail(f"source_files path contains a non-file member: {name}:{source}")
        copied: list[dict[str, object]] = []
        for fact in selected:
            relative = (
                PurePosixPath(fact["path"]).name
                if exact
                else str(PurePosixPath(fact["path"]).relative_to(source))
            )
            target = destination if exact else destination / relative
            conflicts = destinations | payload_files
            if any(target == path or target in path.parents or path in target.parents
                   for path in conflicts):
                fail(f"source_files install path conflicts with another file: {target}")
            destinations.add(target)
            copied.append({"source": fact["path"], "target": str(target), "fact_path": relative,
                           "size": fact["size"], "sha256": fact["sha256"]})
        plans.append({"input": name, "source_path": str(source),
                      "install_path": str(destination), "files": copied})
    return plans


def materialize_source_files(
    plans: list[dict[str, object]], payloads: dict[str, Path], output: Path,
    identities: dict[str, object],
) -> list[dict[str, object]]:
    result: list[dict[str, object]] = []
    for plan in plans:
        facts: list[dict[str, object]] = []
        for member in plan["files"]:
            source = payloads[plan["input"]] / member["source"]
            target = output / member["target"]
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, target)
            facts.append({"path": member["fact_path"], "size": member["size"],
                          "sha256": member["sha256"]})
        result.append({"input": plan["input"],
                       "source_commit": identities[plan["input"]]["source_commit"],
                       "source_path": plan["source_path"],
                       "install_path": plan["install_path"], "files": facts})
    return result


def materialize_official_source_files(
    profile_path: Path, inputs: Path, output: Path
) -> list[dict[str, object]]:
    profile = json.loads(profile_path.read_text())
    identities: dict[str, object] = {}
    payloads: dict[str, Path] = {}
    for name, consumer in sorted(profile["inputs"].items()):
        payload = inputs / name
        if not payload.is_dir() or payload.is_symlink():
            fail(f"materialized component payload must be a real directory: {name}")
        artifact = consumer.get("artifact")
        if not isinstance(artifact, dict):
            fail(f"profile input has no artifact identity: {name}")
        commit = artifact.get("source_commit")
        if not isinstance(commit, str) or len(commit) != 40 or any(c not in HEX for c in commit):
            fail(f"profile input has invalid artifact source commit: {name}")
        payloads[name] = payload
        identities[name] = {
            "source_commit": commit,
            "manifest": {"files": file_facts(payload)},
        }
    return materialize_source_files(source_file_plan(profile, identities), payloads, output, identities)


def parse_binding(value: str) -> tuple[str, Path]:
    name, separator, raw_path = value.partition("=")
    if not separator or not name or not raw_path or "/" in name or name in {".", ".."}:
        fail(f"component must use NAME=OUTPUTS: {value}")
    return name, Path(raw_path).resolve(strict=True)


def compose(profile_path: Path, bindings: list[str], output: Path, effective_profile: Path) -> None:
    if output.exists() or output.is_symlink():
        fail(f"output already exists: {output}")
    profile = json.loads(profile_path.read_text())
    expected = set(profile["inputs"])
    components = dict(parse_binding(value) for value in bindings)
    if set(components) != expected:
        fail(
            "component inputs differ: "
            f"missing={sorted(expected - set(components))} "
            f"unknown={sorted(set(components) - expected)}"
        )
    identities: dict[str, object] = {}
    payloads: dict[str, Path] = {}
    for name in sorted(components):
        payload, identity = load_component_output(name, components[name])
        payloads[name] = payload
        identities[name] = identity
    source_plans = source_file_plan(profile, identities)
    output.mkdir(parents=True)
    for name in sorted(payloads):
        shutil.copytree(payloads[name], output / name, symlinks=True)
    source_files = materialize_source_files(source_plans, payloads, output, identities)
    effective = dict(profile)
    effective["inputs"] = {
        name: {"component_output": identities[name]} for name in sorted(identities)
    }
    effective_profile.write_text(json.dumps(effective, indent=2, sort_keys=True) + "\n")
    (output / "materialization.json").write_text(
        json.dumps(
            {
                "guest_profile_sha256": canonical_sha256(effective),
                "component_outputs": identities,
                "input_source_commits": {
                    name: identities[name]["source_commit"] for name in sorted(identities)
                },
                "source_files": source_files,
            },
            indent=2,
            sort_keys=True,
        )
        + "\n"
    )


def adopt(name: str, payload: Path, guest_manifest_path: Path, output: Path) -> None:
    if output.exists() or output.is_symlink():
        fail(f"output already exists: {output}")
    if not payload.is_dir() or payload.is_symlink():
        fail(f"payload must be a real directory: {payload}")
    guest_manifest = json.loads(guest_manifest_path.read_text())
    materialization = guest_manifest.get("materialization")
    if not isinstance(materialization, dict):
        fail("guest manifest has no materialization identity")
    component = materialization.get("inputs", {}).get(name)
    if not isinstance(component, dict) or not isinstance(component.get("artifact"), dict):
        fail(f"guest manifest has no exact component identity: {name}")
    identity = component["artifact"]
    output.mkdir(parents=True)
    shutil.copytree(payload, output / "payload", symlinks=True)
    manifest = {
        "component": name,
        "files": file_facts(output / "payload"),
        "source": {"official_artifact": identity},
    }
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")


def main() -> None:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)
    compose_parser = subparsers.add_parser("compose")
    compose_parser.add_argument("--profile", type=Path, required=True)
    compose_parser.add_argument("--component", action="append", default=[])
    compose_parser.add_argument("--output", type=Path, required=True)
    compose_parser.add_argument("--effective-profile", type=Path, required=True)
    adopt_parser = subparsers.add_parser("adopt")
    adopt_parser.add_argument("--component", required=True)
    adopt_parser.add_argument("--payload", type=Path, required=True)
    adopt_parser.add_argument("--guest-manifest", type=Path, required=True)
    adopt_parser.add_argument("--output", type=Path, required=True)
    sources_parser = subparsers.add_parser("materialize-sources")
    sources_parser.add_argument("--profile", type=Path, required=True)
    sources_parser.add_argument("--inputs", type=Path, required=True)
    sources_parser.add_argument("--facts-out", type=Path, required=True)
    args = parser.parse_args()
    if args.command == "compose":
        compose(
            args.profile.resolve(strict=True),
            args.component,
            args.output.resolve(),
            args.effective_profile.resolve(),
        )
    elif args.command == "adopt":
        adopt(
            args.component,
            args.payload.resolve(strict=True),
            args.guest_manifest.resolve(strict=True),
            args.output.resolve(),
        )
    else:
        facts_out = args.facts_out.resolve()
        if facts_out.exists() or facts_out.is_symlink():
            fail(f"source facts output already exists: {facts_out}")
        facts = materialize_official_source_files(
            args.profile.resolve(strict=True),
            args.inputs.resolve(strict=True),
            args.inputs.resolve(strict=True),
        )
        facts_out.write_text(json.dumps(facts, indent=2, sort_keys=True) + "\n")


if __name__ == "__main__":
    main()
