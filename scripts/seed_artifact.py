#!/usr/bin/env python3
import argparse
import hashlib
import json
import os
import stat
from pathlib import Path


FILES = ("bzImage", "initrd.cpio.gz", "payload.ext4")


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def fact(path: Path, name: str) -> dict:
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


def expected(inputs: dict) -> dict:
    assembly = inputs["assemblies"]["fixed_1p5b"]
    return {
        "bzImage": assembly["inputs"]["kernel"],
        "initrd.cpio.gz": assembly["validated_outputs"]["initrd"],
        "payload.ext4": assembly["validated_outputs"]["payload"],
    }


def verify_expected(files: dict[str, Path], inputs: dict) -> list[dict]:
    expectations = expected(inputs)
    facts = []
    for name in FILES:
        value = fact(files[name], name)
        wanted = expectations[name]
        if value["size"] != wanted["size"]:
            raise SystemExit(f"size mismatch: {name}")
        if value["sha256"] != wanted["sha256"]:
            raise SystemExit(f"sha256 mismatch: {name}")
        facts.append(value)
    return facts


def create_manifest(args: argparse.Namespace) -> None:
    inputs_path = Path(args.inputs)
    inputs = json.loads(inputs_path.read_text())
    files = {
        "bzImage": Path(args.kernel),
        "initrd.cpio.gz": Path(args.initrd),
        "payload.ext4": Path(args.payload),
    }
    manifest = {
        "schema_version": 1,
        "component": "type2-guest",
        "seed": "fixed-1p5b",
        "provenance": "observed-local-seed",
        "source_commit": args.source_commit,
        "inputs_manifest_sha256": sha256(inputs_path),
        "files": verify_expected(files, inputs),
        "proves": "identity of the locally validated fixed 1.5B guest files",
        "does_not_prove": "source rebuildability or CNB Type-2 correctness",
    }
    Path(args.output).write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")


def verify_directory(args: argparse.Namespace) -> None:
    directory = Path(args.directory)
    manifest = json.loads(Path(args.manifest).read_text())
    actual_names = sorted(path.name for path in directory.iterdir())
    if actual_names != sorted(FILES):
        raise SystemExit(f"unexpected restored file set: {actual_names}")
    declared = {entry["path"]: entry for entry in manifest["files"]}
    if sorted(declared) != sorted(FILES):
        raise SystemExit("manifest file set mismatch")
    for name in FILES:
        actual = fact(directory / name, name)
        expected_fact = declared[name]
        for field in ("type", "mode", "size", "sha256"):
            if actual[field] != expected_fact[field]:
                raise SystemExit(f"{field} mismatch: {name}")
    print("seed_files_verify=pass")


def parser() -> argparse.ArgumentParser:
    root = argparse.ArgumentParser()
    sub = root.add_subparsers(dest="command", required=True)
    create = sub.add_parser("create-manifest")
    create.add_argument("--inputs", required=True)
    create.add_argument("--kernel", required=True)
    create.add_argument("--initrd", required=True)
    create.add_argument("--payload", required=True)
    create.add_argument("--source-commit", required=True)
    create.add_argument("--output", required=True)
    create.set_defaults(func=create_manifest)
    verify = sub.add_parser("verify-directory")
    verify.add_argument("--manifest", required=True)
    verify.add_argument("--directory", required=True)
    verify.set_defaults(func=verify_directory)
    return root


if __name__ == "__main__":
    arguments = parser().parse_args()
    arguments.func(arguments)
