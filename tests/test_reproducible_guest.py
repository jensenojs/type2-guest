import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ReproducibleGuestContract(unittest.TestCase):
    def test_profile_has_one_workload_and_two_outputs(self):
        profile = json.loads((ROOT / "manifests/guest-profile.json").read_text())
        self.assertEqual(profile["workload"]["name"], "tiny-1234")
        self.assertEqual([item["path"] for item in profile["outputs"]], ["bzImage", "initrd.cpio.gz"])

    def test_tiny_workload_consumes_source_owned_probe(self):
        profile = json.loads((ROOT / "manifests/guest-profile.json").read_text())
        self.assertEqual(
            profile["workload"]["files"],
            [
                {
                    "source": "cxlmemsim/guest/cuda-runtime-dlopen-kernel-probe",
                    "install_path": "bin/cuda-runtime-dlopen-kernel-probe",
                },
                {"source": "cxlmemsim/guest/libtiny_cuda.so", "install_path": "lib/libtiny_cuda.so"},
            ],
        )
        workload = (ROOT / "workloads/tiny-1234").read_text()
        self.assertIn("/dev/cxl/cache0 /dev/cxl/mem0", workload)
        self.assertNotIn("/dev/cxl_gpu0", workload)
        self.assertIn("/bin/cuda-runtime-dlopen-kernel-probe /lib/libtiny_cuda.so", workload)
        self.assertIn("tiny_probe=pass", workload)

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


if __name__ == "__main__":
    unittest.main()
