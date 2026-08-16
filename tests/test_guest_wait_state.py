from __future__ import annotations

import importlib.util
import os
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "guest_wait_state", ROOT / "workloads/guest_wait_state.py"
)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


def test_process_sample_matches_collector_shape() -> None:
    row = MODULE.process_sample(os.getpid())

    assert row is not None
    assert set(row) == {
        "monotonic_ns",
        "pid",
        "cmdline",
        "state",
        "wchan",
        "stack",
        "stack_status",
        "file_descriptors",
        "errors",
    }
    assert row["pid"] == os.getpid()
    assert row["cmdline"]
    assert row["state"] != "unavailable"
