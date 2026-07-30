from pathlib import Path
import subprocess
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

    def test_unknown_option_is_usage_error(self):
        result = self.run_script("--unexpected", "/unused-output")
        self.assertEqual(result.returncode, 2)
        self.assertIn("unknown argument: --unexpected", result.stderr)

    def test_component_puller_receives_runtime_and_owned_work_directory(self):
        source = SCRIPT.read_text(encoding="utf-8")
        self.assertIn('--container-runtime "$container_runtime"', source)
        self.assertIn('--work-dir "$pull_work"', source)
        self.assertIn('pull_work=${WORK}/pulls/${name}', source)
        self.assertIn('mkdir -p "$WORK/sources" "$WORK/pulls" "$OUTPUT"', source)


if __name__ == "__main__":
    unittest.main()
