#!/usr/bin/python3
from __future__ import annotations

import argparse
import json
import os
import time
from pathlib import Path


def read_text(path: Path) -> tuple[str, str | None]:
    try:
        return path.read_text(encoding="utf-8", errors="replace").strip(), None
    except OSError as error:
        return "", f"{type(error).__name__}: {error}"


def process_sample(pid: int) -> dict[str, object] | None:
    root = Path("/proc") / str(pid)
    if not root.exists():
        return None

    status_text, status_error = read_text(root / "status")
    state = next(
        (
            line.partition(":")[2].strip()
            for line in status_text.splitlines()
            if line.startswith("State:")
        ),
        "unavailable",
    )
    wchan, wchan_error = read_text(root / "wchan")
    stack_text, stack_error = read_text(root / "stack")

    cmdline: list[str] = []
    cmdline_error: str | None = None
    try:
        cmdline = [
            part.decode(encoding="utf-8", errors="replace")
            for part in (root / "cmdline").read_bytes().split(b"\0")
            if part
        ]
    except OSError as error:
        cmdline_error = f"{type(error).__name__}: {error}"

    descriptors: dict[str, str] = {}
    descriptor_error: str | None = None
    try:
        for descriptor in sorted(
            (root / "fd").iterdir(), key=lambda item: int(item.name)
        )[:64]:
            try:
                descriptors[descriptor.name] = os.readlink(descriptor)
            except OSError as error:
                descriptors[descriptor.name] = (
                    f"unavailable:{type(error).__name__}:{error}"
                )
    except OSError as error:
        descriptor_error = f"{type(error).__name__}: {error}"

    errors = {
        name: error
        for name, error in {
            "status": status_error,
            "wchan": wchan_error,
            "stack": stack_error,
            "cmdline": cmdline_error,
            "file_descriptors": descriptor_error,
        }.items()
        if error is not None
    }
    return {
        "monotonic_ns": time.monotonic_ns(),
        "pid": pid,
        "cmdline": cmdline,
        "state": state,
        "wchan": wchan or "unavailable",
        "stack": stack_text.splitlines()[:32],
        "stack_status": "available" if stack_error is None else "unavailable",
        "file_descriptors": descriptors,
        "errors": errors,
    }


def sample(pid: int, output: Path, interval_seconds: float, sample_limit: int) -> int:
    output.parent.mkdir(parents=True, exist_ok=True)
    sample_count = 0
    with output.open("x", encoding="utf-8") as stream:
        for _ in range(sample_limit):
            row = process_sample(pid)
            if row is None:
                break
            stream.write(json.dumps(row, sort_keys=True, separators=(",", ":")) + "\n")
            stream.flush()
            sample_count += 1
            time.sleep(interval_seconds)
    print(
        "=== TYPE2_GUEST_WAIT_STATE status=published "
        f"samples={sample_count} path=observations/guest-wait-state.ndjson ===",
        flush=True,
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Collect bounded guest model wait evidence.")
    parser.add_argument("--pid", type=int, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--interval-seconds", type=float, default=1.0)
    parser.add_argument("--sample-limit", type=int, default=60)
    arguments = parser.parse_args()
    if arguments.interval_seconds <= 0 or arguments.sample_limit <= 0:
        parser.error("sample interval and limit must be positive")
    return sample(
        arguments.pid,
        arguments.output,
        arguments.interval_seconds,
        arguments.sample_limit,
    )


if __name__ == "__main__":
    raise SystemExit(main())
