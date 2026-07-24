#!/usr/bin/python3

import argparse
import fcntl
import json
import os
import time
from pathlib import Path


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Append one durable guest lifecycle fact to the declared run logs."
    )
    parser.add_argument("--run-log", required=True, type=Path)
    parser.add_argument("--case-log", type=Path)
    parser.add_argument("--scope", required=True, choices=("run", "case"))
    parser.add_argument("--case", default="")
    parser.add_argument("--event", required=True)
    parser.add_argument("--status", required=True)
    parser.add_argument("--producer", default="workload")
    parser.add_argument("--binding", required=True, type=int)
    parser.add_argument("--epoch", default=0, type=int)
    parser.add_argument("--reason", default="")
    return parser.parse_args()


def append_record(path: Path, payload: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        written = os.write(fd, payload)
        if written != len(payload):
            raise OSError(f"short lifecycle write: {written} of {len(payload)} bytes")
        os.fsync(fd)
    finally:
        os.close(fd)


def main() -> None:
    args = parse_args()
    if args.binding <= 0:
        raise SystemExit("--binding must be positive")
    if args.epoch < 0:
        raise SystemExit("--epoch must be non-negative")
    if args.scope == "case" and (not args.case or args.case_log is None):
        raise SystemExit("case scope requires --case and --case-log")
    if args.scope == "run" and (args.case or args.case_log is not None):
        raise SystemExit("run scope cannot carry case fields")

    record = {
        "schema_version": 1,
        "scope": args.scope,
        "case": args.case or None,
        "event": args.event,
        "status": args.status,
        "observed_monotonic_ns": time.monotonic_ns(),
        "producer": args.producer,
        "run_binding": args.binding,
        "epoch": args.epoch,
    }
    if args.reason:
        record["reason"] = args.reason
    payload = (json.dumps(record, sort_keys=True, separators=(",", ":")) + "\n").encode()

    append_record(args.run_log, payload)
    if args.case_log is not None:
        append_record(args.case_log, payload)


if __name__ == "__main__":
    main()
