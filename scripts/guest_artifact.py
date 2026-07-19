#!/usr/bin/env python3
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import stat
from typing import Any


FILES = ("bzImage", "initrd.cpio.gz")


def load(path: Path) -> dict[str, Any]:
    value = json.loads(path.read_text())
    if not isinstance(value, dict):
        raise SystemExit(f"{path}: expected an object")
    return value


def canonical(value: Any) -> bytes:
    return (json.dumps(value, sort_keys=True, separators=(",", ":")) + "\n").encode()


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def file_fact(path: Path, name: str) -> dict[str, Any]:
    info = path.stat()
    if not stat.S_ISREG(info.st_mode):
        raise SystemExit(f"not a regular file: {path}")
    return {
        "path": name,
        "type": "file",
        "mode": f"{stat.S_IMODE(info.st_mode):04o}",
        "size": info.st_size,
        "sha256": sha256(path),
    }


def expected_shape(profile: dict[str, Any]) -> list[dict[str, Any]]:
    outputs = profile.get("outputs")
    if not isinstance(outputs, list):
        raise SystemExit("guest profile outputs must be an array")
    if [item.get("path") for item in outputs] != list(FILES):
        raise SystemExit("guest profile output set mismatch")
    expected = []
    for item in outputs:
        if set(item) != {"path", "type", "mode"} or item["type"] != "file":
            raise SystemExit(f"invalid guest profile output: {item!r}")
        expected.append(item)
    return expected


def create(args: argparse.Namespace) -> None:
    payload = Path(args.payload)
    profile_path = Path(args.profile)
    contract_path = Path(args.contract)
    build_manifest = load(Path(args.build_manifest))
    profile = load(profile_path)
    contract = load(contract_path)
    profile_component = profile.get("component")
    contract_component = contract.get("component")
    if not isinstance(profile_component, str) or not profile_component:
        raise SystemExit("guest profile component is missing")
    if profile_component != contract_component:
        raise SystemExit("guest profile and artifact contract components differ")
    shape = expected_shape(profile)
    files = [file_fact(payload / name, name) for name in FILES]
    actual_shape = [{key: item[key] for key in ("path", "type", "mode")} for item in files]
    if actual_shape != shape:
        raise SystemExit("guest payload shape differs from profile")
    profile_sha = hashlib.sha256(canonical(profile)).hexdigest()
    if build_manifest.get("profile_sha256") != profile_sha:
        raise SystemExit("guest build manifest profile mismatch")
    if build_manifest.get("component") != profile_component:
        raise SystemExit("guest build manifest component mismatch")
    if build_manifest.get("source_commit") != args.source_commit:
        raise SystemExit("guest build manifest source mismatch")
    manifest = {
        "schema_version": 1,
        "component": profile_component,
        "source": {
            "repository": contract["source_repository"],
            "commit": args.source_commit,
        },
        "build": {
            "profile_sha256": profile_sha,
            "toolchain_image": contract["toolchain_image"],
        },
        "guest": build_manifest,
        "files": files,
    }
    Path(args.output).write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")


def verify_directory(args: argparse.Namespace) -> None:
    directory = Path(args.directory)
    manifest = load(Path(args.manifest))
    names = sorted(path.name for path in directory.iterdir())
    if names != sorted(FILES):
        raise SystemExit(f"unexpected restored guest file set: {names}")
    declared = {item["path"]: item for item in manifest.get("files", [])}
    if sorted(declared) != sorted(FILES):
        raise SystemExit("guest artifact manifest file set mismatch")
    for name in FILES:
        actual = file_fact(directory / name, name)
        if actual != declared[name]:
            raise SystemExit(f"restored guest identity mismatch: {name}")
    print("guest_artifact_files=pass")


def extract_build_manifest(args: argparse.Namespace) -> None:
    manifest = load(Path(args.manifest))
    guest = manifest.get("guest")
    if not isinstance(guest, dict):
        raise SystemExit("artifact manifest lacks guest build facts")
    Path(args.output).write_text(json.dumps(guest, indent=2, sort_keys=True) + "\n")


def parser() -> argparse.ArgumentParser:
    root = argparse.ArgumentParser()
    commands = root.add_subparsers(dest="command", required=True)
    create_command = commands.add_parser("create-manifest")
    create_command.add_argument("--payload", required=True)
    create_command.add_argument("--profile", required=True)
    create_command.add_argument("--contract", required=True)
    create_command.add_argument("--build-manifest", required=True)
    create_command.add_argument("--source-commit", required=True)
    create_command.add_argument("--output", required=True)
    create_command.set_defaults(func=create)
    verify_command = commands.add_parser("verify-directory")
    verify_command.add_argument("--manifest", required=True)
    verify_command.add_argument("--directory", required=True)
    verify_command.set_defaults(func=verify_directory)
    extract_command = commands.add_parser("extract-build-manifest")
    extract_command.add_argument("--manifest", required=True)
    extract_command.add_argument("--output", required=True)
    extract_command.set_defaults(func=extract_build_manifest)
    return root


if __name__ == "__main__":
    arguments = parser().parse_args()
    arguments.func(arguments)
