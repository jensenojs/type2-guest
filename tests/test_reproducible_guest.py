import hashlib
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
COMPOSE_SPEC = importlib.util.spec_from_file_location(
    "compose_component_inputs", ROOT / "scripts/compose_component_inputs.py"
)
assert COMPOSE_SPEC and COMPOSE_SPEC.loader
COMPOSE = importlib.util.module_from_spec(COMPOSE_SPEC)
COMPOSE_SPEC.loader.exec_module(COMPOSE)


class ReproducibleGuestContract(unittest.TestCase):
    def component_output(self, root, name, source, files):
        output = root / f"{name}-output"
        payload = output / "payload"
        payload.mkdir(parents=True)
        for path, content in files.items():
            target = payload / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(content)
        manifest = {"component": name, "source": source, "files": COMPOSE.file_facts(payload)}
        (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        return output

    def compose_profile(self, root, component, source_files=None):
        profile = root / "profile.json"
        profile.write_text(json.dumps({"inputs": {component: {}}, "source_files": source_files or []}))
        return profile

    def test_component_compose_projects_local_and_official_source_commits(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            local = self.component_output(
                root, "local", {"repository": "repo/local", "commit": "a" * 40}, {"bin/x": b"x"}
            )
            official = self.component_output(
                root, "official", {"official_artifact": {"source_commit": "b" * 40}}, {"bin/y": b"y"}
            )
            for name, component, commit in (("local", local, "a" * 40), ("official", official, "b" * 40)):
                output = root / f"materialized-{name}"
                effective = root / f"effective-{name}.json"
                COMPOSE.compose(self.compose_profile(root, name), [f"{name}={component}"], output, effective)
                value = json.loads(effective.read_text())
                self.assertEqual(value["inputs"][name]["component_output"]["source_commit"], commit)
                materialization = json.loads((output / "materialization.json").read_text())
                self.assertEqual(materialization["input_source_commits"], {name: commit})

    def test_component_compose_rejects_missing_or_ambiguous_source_variant(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            invalid = (
                {},
                {"repository": "repo", "commit": "a" * 40,
                 "official_artifact": {"source_commit": "a" * 40}},
            )
            for index, source in enumerate(invalid):
                component = self.component_output(root, f"c{index}", source, {"bin/x": b"x"})
                with self.assertRaisesRegex(SystemExit, "source"):
                    COMPOSE.compose(
                        self.compose_profile(root, f"c{index}"),
                        [f"c{index}={component}"], root / f"out-{index}", root / f"effective-{index}.json",
                    )

    def test_component_compose_materializes_declared_source_file_and_directory(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            component = self.component_output(
                root, "component", {"repository": "repo", "commit": "c" * 40},
                {"src/one.c": b"one", "include/a.h": b"a", "include/sub/b.h": b"b"},
            )
            declarations = [
                {"input": "component", "path": "src/one.c", "install_path": "source/one.c"},
                {"input": "component", "path": "include", "install_path": "source/include"},
            ]
            output = root / "out"
            COMPOSE.compose(
                self.compose_profile(root, "component", declarations),
                [f"component={component}"], output, root / "effective.json",
            )
            self.assertEqual((output / "source/one.c").read_bytes(), b"one")
            self.assertEqual((output / "source/include/a.h").read_bytes(), b"a")
            self.assertEqual((output / "source/include/sub/b.h").read_bytes(), b"b")
            facts = json.loads((output / "materialization.json").read_text())["source_files"]
            self.assertEqual(facts[0]["files"][0]["path"], "one.c")
            self.assertEqual([item["path"] for item in facts[1]["files"]], ["a.h", "sub/b.h"])

    def test_component_compose_rejects_missing_source_member_and_payload_drift(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            component = self.component_output(
                root, "component", {"repository": "repo", "commit": "d" * 40}, {"src/one.c": b"one"}
            )
            missing = [{"input": "component", "path": "src/missing.c", "install_path": "source/missing.c"}]
            with self.assertRaisesRegex(SystemExit, "absent from component manifest"):
                COMPOSE.compose(
                    self.compose_profile(root, "component", missing), [f"component={component}"],
                    root / "missing-out", root / "missing-effective.json",
                )
            (component / "payload/src/one.c").write_bytes(b"changed")
            with self.assertRaisesRegex(SystemExit, "file graph differs"):
                COMPOSE.compose(
                    self.compose_profile(root, "component"), [f"component={component}"],
                    root / "drift-out", root / "drift-effective.json",
                )

    def test_profile_has_one_workload_and_two_outputs(self):
        profile = json.loads((ROOT / "manifests/guest-profile.json").read_text())
        self.assertEqual(profile["workload"]["name"], "kimi-same-vm-paired")
        self.assertEqual([item["path"] for item in profile["outputs"]], ["bzImage", "initrd.cpio.gz"])

    def test_paired_workload_consumes_source_owned_components(self):
        profile = json.loads((ROOT / "manifests/guest-profile.json").read_text())
        files = {item["source"]: item["install_path"] for item in profile["workload"]["files"]}
        self.assertEqual(files["cxlmemsim/guest/cxl-gpu-case"], "bin/cxl-gpu-case")
        self.assertEqual(
            files["concordia/bench/kimi_k26_tps/run_kimi_k26_tps.sh"],
            "opt/concordia/bench/kimi_k26_tps/run_kimi_k26_tps.sh",
        )
        self.assertEqual(files["llama-cpp/bin/llama-completion"], "opt/llama/bin/llama-completion")
        self.assertEqual(
            set(profile["inputs"]), {"concordia", "cxlmemsim", "linux-cxl-type2", "llama-cpp"}
        )

    def test_tiny_profile_has_its_own_component_and_bounded_cuda_inputs(self):
        profile = json.loads((ROOT / "manifests/tiny-1234-profile.json").read_text())
        contract = json.loads((ROOT / "manifests/type2-tiny-guest-artifact-contract.json").read_text())
        self.assertEqual(profile["component"], "type2-tiny-guest")
        self.assertEqual(contract["component"], profile["component"])
        self.assertEqual(
            contract["artifact_repository"],
            "docker.cnb.cool/gevico.online/jensen/type2-guest/type2-tiny-guest",
        )
        self.assertEqual(
            contract["development_execution"],
            {
                "build_root": "none",
                "entrypoint": "scripts/run_local_component.sh",
                "profile": "manifests/tiny-1234-profile.json",
                "inputs": ["linux-cxl-type2", "cxlmemsim", "llama-cpp"],
                "output_manifest": "component/outputs/manifest.json",
            },
        )
        self.assertEqual(profile["workload"]["name"], "tiny-1234")
        self.assertEqual(set(profile["inputs"]), {"cxlmemsim", "linux-cxl-type2", "llama-cpp"})
        files = {item["source"]: item["install_path"] for item in profile["workload"]["files"]}
        self.assertEqual(
            files["cxlmemsim/guest/cuda-runtime-dlopen-kernel-probe"],
            "bin/cuda-runtime-dlopen-kernel-probe",
        )
        self.assertEqual(files["cxlmemsim/guest/libtiny_cuda.so"], "lib/libtiny_cuda.so")
        self.assertEqual(
            files["cxlmemsim/guest/libcublas_create_probe.so"],
            "lib/libcublas_create_probe.so",
        )
        self.assertEqual(files["llama-cpp/bin/libggml-base.so.0"], "opt/llama/bin/libggml-base.so.0")
        self.assertEqual(files["llama-cpp/bin/libggml-cuda.so.0"], "opt/llama/bin/libggml-cuda.so.0")
        self.assertEqual(files["llama-cpp/bin/libggml.so.0"], "opt/llama/bin/libggml.so.0")
        self.assertEqual(
            profile["source_files"],
            [
                {
                    "input": "cxlmemsim",
                    "path": "source/cxlmemsim/ggml_flash_attn_ext_trigger.cpp",
                    "install_path": "source/cxlmemsim/ggml_flash_attn_ext_trigger.cpp",
                },
                {
                    "input": "llama-cpp",
                    "path": "ggml/include",
                    "install_path": "source/llama-cpp/ggml/include",
                },
            ],
        )
        self.assertEqual(
            profile["workload"]["ggml_flash_attn_ext_trigger"],
            {
                "source": "source/cxlmemsim/ggml_flash_attn_ext_trigger.cpp",
                "include_dir": "source/llama-cpp/ggml/include",
                "library_dir": "llama-cpp/bin",
                "install_path": "bin/ggml-flash-attn-ext-trigger",
            },
        )
        self.assertNotIn("cxl-models", profile["inputs"])
        self.assertFalse(any("llama-completion" in source or ".gguf" in source for source in files))
        self.assertFalse(any(".gguf" in item["path"] for item in profile["source_files"]))

    def test_kimi_and_tiny_profiles_keep_workload_payloads_separate(self):
        kimi = json.loads((ROOT / "manifests/guest-profile.json").read_text())
        tiny = json.loads((ROOT / "manifests/tiny-1234-profile.json").read_text())
        kimi_sources = {item["source"] for item in kimi["workload"]["files"]}
        tiny_sources = {item["source"] for item in tiny["workload"]["files"]}
        self.assertNotIn("cxlmemsim/guest/cuda-runtime-dlopen-kernel-probe", kimi_sources)
        self.assertNotIn("cxlmemsim/guest/libtiny_cuda.so", kimi_sources)
        self.assertNotIn("llama-cpp/bin/llama-completion", tiny_sources)
        self.assertNotIn("concordia/bench/kimi_k26_tps/run_kimi_k26_tps.sh", tiny_sources)

    def test_tiny_cublas_mode_runs_initialization_before_tiny_compute(self):
        workload = (ROOT / "workloads/tiny-1234").read_text()
        self.assertIn("cxl_cublas_registration_expected=", workload)
        self.assertIn("probe_name=cuda_init_suite", workload)
        cublas = workload.index("/lib/libcublas_create_probe.so")
        cublas_pass = workload.index("'cublas_probe=pass'")
        ggml = workload.index("/bin/ggml-flash-attn-ext-trigger", cublas)
        ggml_pass = workload.index("'ggml_probe=pass'")
        tiny = workload.index("/lib/libtiny_cuda.so", ggml)
        tiny_pass = workload.index("'tiny_probe=pass'")
        self.assertLess(cublas, cublas_pass)
        self.assertLess(cublas_pass, ggml)
        self.assertLess(ggml, ggml_pass)
        self.assertLess(ggml_pass, tiny)
        self.assertLess(tiny, tiny_pass)

    def test_guest_composer_and_builder_bind_ggml_trigger_to_exact_sources(self):
        compose = (ROOT / "scripts/compose_component_inputs.py").read_text()
        build = (ROOT / "scripts/build_guest.sh").read_text()
        self.assertIn("source_file_plan", compose)
        self.assertIn("materialize_source_files", compose)
        self.assertNotIn("control_repository", compose)
        self.assertIn("ggml_flash_attn_ext_trigger", build)
        self.assertIn("materialization profile SHA256 does not match build profile", build)
        self.assertIn("materialized source SHA256 differs", build)
        self.assertIn('materialization.get("input_source_commits")', build)
        self.assertNotIn('["component_output"]', build)
        self.assertNotIn('["artifact"]', build)
        self.assertIn("-l:libggml-cuda.so.0", build)
        self.assertIn("-l:libggml-base.so.0", build)
        self.assertIn("-l:libggml.so.0", build)
        self.assertIn("-Wl,-rpath,/opt/llama/bin", build)
        verify = (ROOT / "scripts/verify_guest.sh").read_text()
        self.assertIn("declared GGML flash-attention trigger is missing from initramfs", verify)

    def test_builder_rejects_untrusted_source_file_facts(self):
        build = (ROOT / "scripts/build_guest.sh").read_text()
        validators = [
            block
            for block in re.findall(r"<<'PY'\n(.*?)\nPY", build, re.DOTALL)
            if "profile_path, materialization_path, inputs" in block
        ]
        self.assertEqual(len(validators), 1)
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            inputs = root / "inputs"
            source = inputs / "source/file.c"
            source.parent.mkdir(parents=True)
            source.write_bytes(b"source")
            profile = {
                "inputs": {"component": {"artifact": {"source_commit": "a" * 40}}},
                "source_files": [
                    {"input": "component", "path": "src/file.c", "install_path": "source/file.c"}
                ],
            }
            profile_path = root / "profile.json"
            profile_path.write_text(json.dumps(profile))
            canonical = json.dumps(profile, sort_keys=True, separators=(",", ":")) + "\n"
            base_fact = {
                "path": "file.c",
                "size": len(b"source"),
                "sha256": hashlib.sha256(b"source").hexdigest(),
            }

            def validate(facts, source_commits=None):
                materialization = {
                    "guest_profile_sha256": hashlib.sha256(canonical.encode()).hexdigest(),
                    "input_source_commits": (
                        {"component": "a" * 40} if source_commits is None else source_commits
                    ),
                    "source_files": [{
                        "input": "component", "source_path": "src/file.c",
                        "install_path": "source/file.c", "source_commit": "a" * 40,
                        "files": facts,
                    }],
                }
                path = root / "materialization.json"
                path.write_text(json.dumps(materialization))
                return subprocess.run(
                    [sys.executable, "-c", validators[0], str(profile_path), str(path), str(inputs)],
                    capture_output=True, text=True,
                )

            self.assertEqual(validate([base_fact]).returncode, 0)
            self.assertNotEqual(validate([base_fact], {}).returncode, 0)
            self.assertNotEqual(
                validate([base_fact], {"component": "b" * 40}).returncode, 0
            )
            invalid = [
                [{**base_fact, "unknown": 1}],
                [{**base_fact, "path": "/file.c"}],
                [{**base_fact, "path": "../file.c"}],
                [base_fact, base_fact],
            ]
            for facts in invalid:
                self.assertNotEqual(validate(facts).returncode, 0)
            outside = root / "outside.c"
            outside.write_bytes(b"source")
            source.unlink()
            source.symlink_to(outside)
            self.assertNotEqual(validate([base_fact]).returncode, 0)

    def test_init_is_only_a_boot_sequencer(self):
        init = (ROOT / "rootfs/init").read_text()
        self.assertIn("/bin/guest-workload", init)
        self.assertIn("TYPE2_GUEST_WORKLOAD_EXIT", init)
        self.assertIn("poweroff -f", init)
        for forbidden in ("payload.ext4", "TYPE2_MODEL_RUN", "case ", "RUN_MODE"):
            self.assertNotIn(forbidden, init)

    def test_fixed_workload_reports_process_output_before_case_end(self):
        workload = (ROOT / "workloads/model-contract-run").read_text()
        self.assertLess(
            workload.index("=== TYPE2_MODEL_STDERR_BEGIN ==="),
            workload.index("end_ack=$($CASE_CONTROL end"),
        )

    def test_fixed_workload_maps_observation_is_independent_and_before_wait(self):
        workload = (ROOT / "workloads/model-contract-run").read_text()
        self.assertIn('observation["guest_process_maps"]', workload)
        self.assertIn("/proc/$runner_pid/maps", workload)
        self.assertIn("/proc/$runner_pid/exe", workload)
        self.assertIn("guest-process-maps", workload)
        self.assertLess(workload.index('cat "/proc/$runner_pid/maps"'), workload.index('wait "$runner_pid"'))
        self.assertNotIn("QEMU_PROFILE", workload)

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
        self.assertIn('strcmp(argv[1], "--umount")', helper)
        self.assertIn("umount2(argv[2], 0)", helper)
        self.assertIn("LINUX_REBOOT_CMD_POWER_OFF", helper)

    def test_paired_workload_uses_the_frozen_case_and_share_boundaries(self):
        workload = (ROOT / "workloads/kimi-same-vm-paired").read_text()
        required_device_paths = "/dev/cxl/cache0 /dev/cxl/mem0 /bin/cxl-gpu-case"
        self.assertIn(required_device_paths, workload)
        self.assertNotIn("/dev/cxl_gpu0", workload)
        self.assertIn('mount -t virtiofs -o ro,dax=always kimi-model "$MODEL_MOUNT"', workload)
        self.assertIn('"1" if c["logs"]["guest_cuda_calls"] else "0"', workload)
        self.assertIn('"1" if profile and profile["router_topk"] else "0"', workload)
        self.assertIn('if [[ $DETAILED_LOGS == 1 ]]; then', workload)
        self.assertIn('cuda_observation_env=(CXL_CUDA_OBSERVATION_LOG="$case_dir/logs/$case_name.cuda-observation.log")', workload)
        self.assertIn('"1" if logs["cuda_api_provenance"] else "0"', workload)
        self.assertIn('"1" if logs["loader_audit"] else "0"', workload)
        self.assertIn('if [[ $CUDA_API_PROVENANCE == 1 ]]; then', workload)
        self.assertIn('cuda_provenance_env=(CXL_CUDA_API_PROVENANCE=1)', workload)
        self.assertIn('if [[ $LOADER_AUDIT_ENABLED == 1 ]]; then', workload)
        self.assertIn('loader_audit_env=(LD_AUDIT="$LOADER_AUDIT" CXL_LOADER_AUDIT_DIR="$audit_local_dir")', workload)
        self.assertIn('"${cuda_observation_env[@]}"', workload)
        self.assertIn('"${cuda_provenance_env[@]}"', workload)
        self.assertNotIn('CXL_CUDA_API_PROVENANCE=1 \\\n', workload)
        self.assertIn('audit_status=inactive', workload)
        self.assertNotIn("CXL_CUDA_DEBUG=1", workload)
        self.assertIn("cache=none paired-run", workload)
        self.assertIn("cxl-gpu-case begin", workload)
        self.assertIn("cxl-gpu-case end", workload)
        self.assertIn("config_binding=([1-9][0-9]*)", workload)
        self.assertNotIn("config_binding=${BINDING}", workload)
        self.assertNotIn('BASH_REMATCH[2]} == "$BINDING"', workload)
        self.assertIn('KIMI_TPS_CASES="$case_name"', workload)
        self.assertIn("KIMI_TPS_BUILD_ZLUDA=0", workload)
        self.assertIn('GGML_NUMERIC_OBSERVATION="$FIRST_TOKEN_NUMERIC"', workload)
        self.assertNotIn("GGML_CUDA_SELECTED_MOE_CACHE_SLOTS", workload)
        self.assertIn('GGML_CUDA_BATCH_COPY="$CUDA_BATCH_COPY"', workload)
        self.assertIn('CXL_CUDA_DIRECT_SOURCE="$CUDA_DIRECT_SOURCE"', workload)
        self.assertIn(
            'CXL_CUDA_DIRECT_SOURCE_CACHE_BYTES="$DIRECT_SOURCE_CACHE_BYTES"',
            workload,
        )
        self.assertIn('case_policy_env+=(CXL_CUDA_OBSERVATION_CASE_EPOCH="$epoch")', workload)
        self.assertNotIn('str(b["moe_resident_slots"])', workload)
        self.assertIn('"1" if b["cuda_batch_copy"] else "0"', workload)
        self.assertIn('"1" if b["cuda_direct_source"] else "0"', workload)
        self.assertIn('str(b["direct_source_cache_bytes"])', workload)
        self.assertIn('"1" if b["cuda_graphs"] else "0"', workload)
        self.assertNotIn('b.get("cuda_batch_copy"', workload)
        self.assertIn('raise SystemExit("missing benchmark field: "', workload)
        self.assertIn('raise SystemExit(f"benchmark field {field} must be boolean")', workload)
        self.assertIn('[[ $CUDA_GRAPHS == 1 ]]', workload)
        self.assertIn('[[ $CUDA_DIRECT_SOURCE == 0 || $CUDA_BATCH_COPY == 1 ]]', workload)
        self.assertIn('"${case_policy_env[@]}"', workload)
        self.assertIn('GGML_EXPERT_ROUTER_OBSERVATION="$ROUTER_TOPK"', workload)
        self.assertNotIn('if [[ $case_name == concordia ]]; then', workload)
        self.assertIn('"1" if o["first_token_numeric"] else "0"', workload)
        self.assertIn("=== KIMI_SAME_VM_PAIRED_GUEST_DONE ===", workload)

    def test_fixed_workload_maps_wait_for_the_type2_cuda_producer(self):
        workload = (ROOT / "workloads/model-contract-run").read_text()
        self.assertIn('and "/lib/libcuda.so.1" in maps_text', workload)
        self.assertIn('runner_args+=(--no-display-prompt)', workload)
        self.assertIn('GGML_CUDA_BATCH_COPY="$batch_copy"', workload)
        self.assertIn('CXL_CUDA_DIRECT_SOURCE="$direct_source"', workload)

    def test_paired_workload_emits_runner_failure_logs_before_case_end(self):
        workload = (ROOT / "workloads/kimi-same-vm-paired").read_text()
        failure_logs = workload.index("emit_failed_case_logs()")
        application_exit = workload.index("application_exit=$?")
        emit = workload.index('emit_failed_case_logs "$case_name"')
        case_end = workload.index('cxl-gpu-case end')
        self.assertLess(failure_logs, application_exit)
        self.assertLess(application_exit, emit)
        self.assertLess(emit, case_end)
        self.assertIn("KIMI_CASE_FAILURE_LOG_BEGIN", workload)
        self.assertIn('"$RUN_MOUNT/cases/$case_name/logs/$case_name.stderr"', workload)

    def test_paired_workload_searches_the_declared_cuda_runtime_directory(self):
        workload = (ROOT / "workloads/kimi-same-vm-paired").read_text()
        self.assertIn(
            "LD_LIBRARY_PATH=/opt/llama/bin:/usr/local/cuda/lib64:/lib:/usr/lib:/usr/lib64",
            workload,
        )

    def test_tiny_workload_runs_batch_copy_through_the_runtime_launcher(self):
        workload = (ROOT / "workloads/tiny-1234").read_text()
        self.assertIn("if [[ $cxl_model_supply_probe == 0 ]]; then", workload)
        self.assertIn("/bin/cuda-runtime-dlopen-kernel-probe /lib/libbatch_copy_probe.so", workload)
        self.assertIn("batch_copy_probe=pass", workload)

    def test_paired_contract_projection_does_not_require_dev_fd(self):
        workload = (ROOT / "workloads/kimi-same-vm-paired").read_text()
        self.assertNotIn("< <(", workload)
        self.assertNotIn("/dev/fd", workload)
        self.assertIn('mapfile -d \'\' -t fields <"$CONTRACT_FIELDS"', workload)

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

    def test_declared_workload_files_keep_their_profile_paths(self):
        build = (ROOT / "scripts/build_guest.sh").read_text()
        verify = (ROOT / "scripts/verify_guest.sh").read_text()
        self.assertIn('install(source,destination, dependencies=False)', build)
        self.assertIn('for source in workload_sources:', build)
        self.assertIn('if resolved.read_bytes()[:4] != b"\\x7fELF":\n        return', build)
        self.assertIn('output=subprocess.check_output(["ldd",str(resolved)]', build)
        self.assertIn('if "not found" in line:', build)
        self.assertIn('declared workload file is missing from initramfs', verify)

    def test_formal_initrd_uses_measured_fast_deterministic_gzip(self):
        build = (ROOT / "scripts/build_guest.sh").read_text()
        self.assertIn('gzip -n -1 "$OUTPUT/initrd.cpio"', build)
        self.assertNotIn('gzip -n -9 "$OUTPUT/initrd.cpio"', build)

    def test_guest_entrypoints_require_explicit_profile_and_contract(self):
        build = (ROOT / "scripts/build_guest.sh").read_text()
        verify = (ROOT / "scripts/verify_guest.sh").read_text()
        cnb = (ROOT / "scripts/run_cnb_component.sh").read_text()
        for script in (build, verify):
            self.assertIn("--profile", script)
            self.assertIn("--hint", script)
        self.assertIn("CONTRACT PROFILE OUTPUT_NAME", cnb)
        self.assertIn("workspace artifact restore", cnb)
        self.assertIn("workspace run-component", cnb)
        self.assertIn("workspace artifact publish", cnb)


if __name__ == "__main__":
    unittest.main()
