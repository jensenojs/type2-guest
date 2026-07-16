import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ReproducibleGuestContract(unittest.TestCase):
    def test_profile_has_one_workload_and_two_outputs(self):
        profile = json.loads((ROOT / "manifests/guest-profile.json").read_text())
        self.assertEqual(profile["workload"]["name"], "model-share-probe")
        self.assertEqual([item["path"] for item in profile["outputs"]], ["bzImage", "initrd.cpio.gz"])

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
        self.assertIn("model_share_write_rejected=true", workload)

    def test_build_does_not_read_opaque_seed(self):
        build = (ROOT / "scripts/build_guest.sh").read_text()
        for forbidden in ("base_initrd", "base_payload", "payload.ext4", "manifests/inputs.json"):
            self.assertNotIn(forbidden, build)


if __name__ == "__main__":
    unittest.main()
