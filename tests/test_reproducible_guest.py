import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ReproducibleGuestContract(unittest.TestCase):
    def test_profile_has_one_workload_and_two_outputs(self):
        profile = json.loads((ROOT / "manifests/guest-profile.json").read_text())
        self.assertEqual(profile["workload"]["name"], "type2-cuda-attribute-probe")
        self.assertEqual([item["path"] for item in profile["outputs"]], ["bzImage", "initrd.cpio.gz"])

    def test_tiny_workload_consumes_the_attribute_probe_inputs(self):
        profile = json.loads((ROOT / "manifests/guest-profile.json").read_text())
        files = {item["source"]: item["install_path"] for item in profile["workload"]["files"]}
        self.assertEqual(profile["workload"]["source"], "workloads/tiny-1234")
        self.assertEqual(files["cxlmemsim/guest/cxl-gpu-case"], "bin/cxl-gpu-case")
        self.assertEqual(files["cxlmemsim/guest/cuda-runtime-dlopen-kernel-probe"], "bin/cuda-runtime-dlopen-kernel-probe")
        self.assertEqual(files["cxlmemsim/guest/libtiny_cuda.so"], "lib/libtiny_cuda.so")
        self.assertEqual(set(profile["inputs"]), {"cxlmemsim", "linux-cxl-type2"})
        cxlmemsim = profile["inputs"]["cxlmemsim"]
        self.assertEqual(cxlmemsim["control_commit"], "2525dd94fc3786498f6ccdab2c64968fabd44ca6")
        self.assertEqual(cxlmemsim["artifact"]["source_commit"], "0eb10a038d3594d9e3d7f419043b9473a9d37df0")
        self.assertEqual(cxlmemsim["artifact"]["digest"], "sha256:c46c8d14e00f21d640e11f063b6202e2a95d35b61e71caafd10525f02243ed2c")

    def test_tiny_workload_uses_the_same_formal_case_lifecycle_as_kimi(self):
        workload = (ROOT / "workloads/tiny-1234").read_text()
        self.assertIn("cxl_tiny_binding=", workload)
        self.assertIn("cxl-gpu-case begin --case baseline", workload)
        self.assertIn("cxl-gpu-case end --epoch", workload)
        self.assertIn("application_exit=$?", workload)
        self.assertIn("CXL_CUDA_DEBUG=1", workload)

    def test_case_begin_ack_keeps_run_binding_distinct_from_host_config_binding(self):
        for workload_path, binding_name in (
            ("workloads/tiny-1234", "binding"),
            ("workloads/kimi-same-vm-paired", "BINDING"),
        ):
            workload = (ROOT / workload_path).read_text()
            binding = "${" + binding_name + "}"
            self.assertIn(
                f"binding={binding}\\ config_binding=([1-9][0-9]*)$",
                workload,
            )
            self.assertNotIn(f"config_binding={binding}$", workload)

    def test_init_is_only_a_boot_sequencer(self):
        init = (ROOT / "rootfs/init").read_text()
        self.assertIn("exec /bin/guest-workload", init)
        for forbidden in ("payload.ext4", "fixed_1p5b", "TYPE2_MODEL_RUN", "case ", "RUN_MODE"):
            self.assertNotIn(forbidden, init)

    def test_model_share_workload_uses_frozen_interface(self):
        workload = (ROOT / "workloads/model-share-probe").read_text()
        self.assertIn("trans=virtio,version=9p2000.L,cache=mmap,ro", workload)
        self.assertIn("kimi-model", workload)
        self.assertIn("/mnt/models/kimi-k2.6-iq1_m", workload)
        self.assertIn("TYPE2_MODEL_SHARE_SHARDS_BEGIN", workload)
        self.assertIn("${#shards[@]} -eq 6", workload)
        self.assertIn("model_share_shard name=%s size=%s", workload)
        self.assertIn("stat -c %s", workload)
        self.assertNotIn("< <(", workload)
        self.assertIn("model_share_write_rejected=true", workload)

    def test_build_does_not_read_opaque_seed(self):
        build = (ROOT / "scripts/build_guest.sh").read_text()
        for forbidden in ("base_initrd", "base_payload", "payload.ext4", "manifests/inputs.json"):
            self.assertNotIn(forbidden, build)

    def test_poweroff_is_tracked_by_the_guest_source(self):
        profile = json.loads((ROOT / "manifests/guest-profile.json").read_text())
        self.assertNotIn("/usr/sbin/poweroff", profile["userland"])
        helper = (ROOT / "rootfs/guest_poweroff.c").read_text()
        self.assertIn("LINUX_REBOOT_CMD_POWER_OFF", helper)

    def test_paired_workload_uses_the_frozen_case_and_share_boundaries(self):
        workload = (ROOT / "workloads/kimi-same-vm-paired").read_text()
        self.assertIn("cache=mmap,ro kimi-model", workload)
        self.assertIn("cache=none paired-run", workload)
        self.assertIn("cxl-gpu-case begin", workload)
        self.assertIn("cxl-gpu-case end", workload)
        self.assertIn('KIMI_TPS_CASES="$case_name"', workload)
        self.assertIn("KIMI_TPS_BUILD_ZLUDA=0", workload)
        self.assertIn("=== KIMI_SAME_VM_PAIRED_GUEST_DONE ===", workload)

    def test_python_runtime_is_copied_as_a_declared_guest_dependency(self):
        build = (ROOT / "scripts/build_guest.sh").read_text()
        self.assertIn("install_python_stdlib", build)
        self.assertIn('destination == Path("/usr/bin/python3")', build)

    def test_guest_cuda_driver_identity_remains_the_declared_shim(self):
        build = (ROOT / "scripts/build_guest.sh").read_text()
        verify = (ROOT / "scripts/verify_guest.sh").read_text()
        self.assertEqual(build.count('{"libcuda.so", "libcuda.so.1"}'), 2)
        self.assertIn('tree.rglob("libcuda.so*")', verify)
        self.assertIn('["lib/libcuda.so", "lib/libcuda.so.1"]', verify)

    def test_large_guest_publish_keeps_determinism_without_max_compression(self):
        publish = (ROOT / "scripts/publish_guest.sh").read_text()
        self.assertEqual(publish.count('zstd -q -T1 -3'), 1)
        self.assertIn('for run in 1 2', publish)
        self.assertIn('cmp "$WORK/guest-1.tar.zst" "$WORK/guest-2.tar.zst"', publish)

    def test_component_build_event_emits_the_shared_lifecycle_markers(self):
        pipeline = (ROOT / ".cnb.yml").read_text()
        self.assertIn("guest_reproducibility=pass", pipeline)
        self.assertIn("component_build=pass", pipeline)
        self.assertIn("component_publish=pass", (ROOT / "scripts/publish_guest.sh").read_text())


if __name__ == "__main__":
    unittest.main()
