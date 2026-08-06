import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts/materialize_inputs.sh"


class MaterializeInputsCliTests(unittest.TestCase):
    def run_script(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["bash", str(SCRIPT), *args],
            text=True,
            capture_output=True,
            check=False,
        )

    def test_missing_container_runtime_value_is_usage_error(self):
        result = self.run_script("--container-runtime")
        self.assertEqual(result.returncode, 2)
        self.assertIn("--container-runtime requires a value", result.stderr)

    def test_invalid_container_runtime_is_usage_error(self):
        result = self.run_script("--container-runtime", "invalid", "/unused-output")
        self.assertEqual(result.returncode, 2)
        self.assertIn("--container-runtime must be docker or podman", result.stderr)

    def test_missing_profile_is_usage_error_after_runtime_validation(self):
        result = self.run_script("/unused-output")
        self.assertEqual(result.returncode, 2)
        self.assertIn("--profile is required", result.stderr)

    def test_missing_work_root_is_usage_error(self):
        result = self.run_script("--profile", "/unused-profile", "/unused-output")
        self.assertEqual(result.returncode, 2)
        self.assertIn("--work-root is required", result.stderr)

    def test_missing_cache_root_value_is_usage_error(self):
        result = self.run_script("--cache-root")
        self.assertEqual(result.returncode, 2)
        self.assertIn("--cache-root requires a value", result.stderr)

    def test_relative_cache_root_is_rejected(self):
        result = self.run_script(
            "--profile",
            str(ROOT / "manifests/guest-profile.json"),
            "--work-root",
            "/tmp/type2-guest-unused-work-root",
            "--cache-root",
            "relative-cache",
            "/tmp/type2-guest-unused-output",
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("cache root must be absolute", result.stderr)

    def test_unknown_option_is_usage_error(self):
        result = self.run_script("--unexpected", "/unused-output")
        self.assertEqual(result.returncode, 2)
        self.assertIn("unknown argument: --unexpected", result.stderr)

    def test_component_puller_receives_runtime_and_owned_work_directory(self):
        source = SCRIPT.read_text(encoding="utf-8")
        self.assertIn('--container-runtime "$container_runtime"', source)
        self.assertIn('--work-dir "$pull_work"', source)
        self.assertIn('pull_work=${WORK}/pulls/${name}', source)
        self.assertIn(
            'mkdir -p "$WORK/sources" "$WORK/pulls" "$WORK/cache-identities" "$OUTPUT"',
            source,
        )


class MaterializationCacheTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.repository = self.root / "component-control"
        (self.repository / "scripts").mkdir(parents=True)
        (self.repository / "manifests/artifacts").mkdir(parents=True)
        self.artifact = {
            "archive_sha256": "a" * 64,
            "digest": "sha256:" + "b" * 64,
            "manifest_sha256": "c" * 64,
            "profile_sha256": "d" * 64,
            "repository": "docker.invalid/component",
            "source_commit": "e" * 40,
        }
        (self.repository / "manifests/artifacts/component.json").write_text(
            json.dumps(self.artifact, indent=2, sort_keys=True) + "\n"
        )
        (self.repository / "override.txt").write_text("development override\n")
        puller = self.repository / "scripts/pull_component.sh"
        puller.write_text(
            """#!/usr/bin/env bash
set -euo pipefail
while [[ $# -gt 2 ]]; do
    case "$1" in
        --container-runtime|--work-dir) shift 2 ;;
        *) break ;;
    esac
done
[[ $# -eq 2 ]]
mkdir -p "$2/bin"
printf 'artifact payload\n' > "$2/bin/payload"
chmod 0755 "$2/bin/payload"
ln -s payload "$2/bin/payload-link"
printf 'pull\n' >> "$TEST_PULL_COUNTER"
sleep "${TEST_PULL_DELAY:-0}"
"""
        )
        subprocess.run(["git", "init", "-q", str(self.repository)], check=True)
        subprocess.run(
            ["git", "-C", str(self.repository), "config", "user.email", "cache-test@example.invalid"],
            check=True,
        )
        subprocess.run(
            ["git", "-C", str(self.repository), "config", "user.name", "Cache Test"],
            check=True,
        )
        subprocess.run(["git", "-C", str(self.repository), "add", "."], check=True)
        subprocess.run(
            ["git", "-C", str(self.repository), "commit", "-qm", "fixture"],
            check=True,
        )
        subprocess.run(
            ["git", "-C", str(self.repository), "remote", "add", "origin", str(self.repository)],
            check=True,
        )
        commit = subprocess.check_output(
            ["git", "-C", str(self.repository), "rev-parse", "HEAD"], text=True
        ).strip()
        self.profile = self.root / "profile.json"
        self.profile.write_text(
            json.dumps(
                {
                    "schema_version": 1,
                    "inputs": {
                        "fixture": {
                            "control_repository": str(self.repository),
                            "control_commit": commit,
                            "manifest_path": "manifests/artifacts/component.json",
                            "artifact": self.artifact,
                        }
                    },
                },
                indent=2,
                sort_keys=True,
            )
            + "\n"
        )
        self.cache = self.root / "cache"
        self.counter = self.root / "pull-counter"

    def tearDown(self):
        self.temporary.cleanup()

    def command(self, name: str, *extra: str) -> list[str]:
        return [
            "bash",
            str(SCRIPT),
            "--profile",
            str(self.profile),
            "--work-root",
            str(self.root / f"work-{name}"),
            "--cache-root",
            str(self.cache),
            *extra,
            str(self.root / f"output-{name}"),
        ]

    def environment(self, **updates: str) -> dict[str, str]:
        environment = os.environ.copy()
        environment.update(
            {
                "CNB_TOKEN": "test-token",
                "CNB_TOKEN_USER_NAME": "cnb",
                "TEST_PULL_COUNTER": str(self.counter),
            }
        )
        environment.update(updates)
        return environment

    def run_materialize(self, name: str, *extra: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            self.command(name, *extra),
            env=self.environment(),
            text=True,
            capture_output=True,
            check=False,
        )

    def cache_entry(self) -> Path:
        entries = [path for path in (self.cache / "fixture").iterdir() if path.is_dir()]
        self.assertEqual(len(entries), 1)
        return entries[0]

    def test_cold_miss_then_verified_hit_pulls_once(self):
        cold = self.run_materialize("cold")
        hot = self.run_materialize("hot")
        self.assertEqual(cold.returncode, 0, cold.stderr)
        self.assertEqual(hot.returncode, 0, hot.stderr)
        self.assertIn("materialization_cache_status=miss input=fixture", cold.stdout)
        self.assertIn("materialization_cache_status=hit input=fixture", hot.stdout)
        self.assertEqual(self.counter.read_text(), "pull\n")
        self.assertEqual(
            (self.root / "output-hot/fixture/bin/payload").read_text(),
            "artifact payload\n",
        )

    def test_cache_identity_mismatch_fails_without_redownload(self):
        cold = self.run_materialize("cold")
        self.assertEqual(cold.returncode, 0, cold.stderr)
        graph_path = self.cache_entry() / "file-graph.json"
        graph = json.loads(graph_path.read_text())
        graph["identity"]["artifact"]["digest"] = "sha256:" + "0" * 64
        graph_path.write_text(json.dumps(graph, indent=2, sort_keys=True) + "\n")

        failed = self.run_materialize("identity-mismatch")
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("component cache identity differs", failed.stderr)
        self.assertEqual(self.counter.read_text(), "pull\n")

    def test_cache_file_corruption_fails_without_redownload(self):
        cold = self.run_materialize("cold")
        self.assertEqual(cold.returncode, 0, cold.stderr)
        (self.cache_entry() / "payload/bin/payload").write_text("corrupt\n")

        failed = self.run_materialize("corrupt")
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("component cache file graph differs", failed.stderr)
        self.assertEqual(self.counter.read_text(), "pull\n")

    def test_concurrent_same_key_miss_publishes_once(self):
        environment = self.environment(TEST_PULL_DELAY="0.5")
        first = subprocess.Popen(
            self.command("concurrent-a"),
            env=environment,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        second = subprocess.Popen(
            self.command("concurrent-b"),
            env=environment,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        first_stdout, first_stderr = first.communicate(timeout=20)
        second_stdout, second_stderr = second.communicate(timeout=20)
        self.assertEqual(first.returncode, 0, first_stderr)
        self.assertEqual(second.returncode, 0, second_stderr)
        statuses = first_stdout + second_stdout
        self.assertEqual(statuses.count("materialization_cache_status=miss input=fixture"), 1)
        self.assertEqual(statuses.count("materialization_cache_status=hit input=fixture"), 1)
        self.assertEqual(self.counter.read_text(), "pull\n")

    def test_development_override_does_not_modify_cache(self):
        override = f"fixture:bin/payload={self.repository / 'override.txt'}"
        development = self.run_materialize("development", "--development-override", override)
        hot = self.run_materialize("hot")
        self.assertEqual(development.returncode, 0, development.stderr)
        self.assertEqual(hot.returncode, 0, hot.stderr)
        self.assertEqual(
            (self.root / "output-development/fixture/bin/payload").read_text(),
            "development override\n",
        )
        self.assertEqual(
            (self.root / "output-hot/fixture/bin/payload").read_text(),
            "artifact payload\n",
        )
        self.assertEqual(self.counter.read_text(), "pull\n")


if __name__ == "__main__":
    unittest.main()
