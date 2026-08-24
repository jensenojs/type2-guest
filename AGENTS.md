# Type-2 Guest Repository

## Role

本仓库负责把声明的kernel、guest shim和rootfs输入组装成最终Type-2 guest输入。linux-cxl-type2负责kernel/driver源码，CXLMemSim负责guest shim源码，cxl-lab负责选择组件digest并运行QEMU；本仓不接管这些职责。

## 全链路位置

```text
linux-cxl-type2 kernel + CXLMemSim guest shim + rootfs/init/workload
                              |
                              v
                     type2-guest [this repository]
                              |
                              v
                bzImage + initrd + file manifest
                              |
                              v
                   QEMU cxl-type2 -> Concordia / NVIDIA

cxl-models contributes a task-scoped readonly virtiofs model view at run time;
cxl-lab selects every input and executes the formal paired contract.
```

本仓的输出是可以独立恢复的guest文件图。模型文件由运行任务挂载，组件CUDA执行由guest shim、QEMU和Concordia共同承担。

项目目标、正确性阶梯、CNB/Kimi边界、云端认证、registry和任务操作由`/home/jensen/Projects/cxl-cloud/AGENTS.md`定义。`/home/jensen/Projects/cxl-memsim/`只保存历史实验checkout与学习档案，不再作为活跃部署和运行合同的项目权威。

## 控制仓回链

guest artifact 只提供可恢复的文件图；哪一组组件和模型进入一轮 QEMU run 由控制仓固定。继续追踪时使用：

- [控制仓职责与组合边界](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/AGENTS.md)
- [source、artifact、run与result字段](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/manifests/AGENTS.md)
- [candidate、promotion与fresh-pull](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/scripts/artifacts/AGENTS.md)
- [正式运行、observer与result发布](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/scripts/run/AGENTS.md)
- [immutable result、core归档与materialize](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/manifests/results/AGENTS.md)

## Source Authority

CNB `gevico.online/jensen/type2-guest`是项目primary，GitHub `jensenojs/type2-guest`保存同SHA公开镜像。两个远端不能独立产生历史；跨组件运行只消费cxl-lab source lock声明的exact source。

## Input Model

可重建guest的当前输入由`manifests/guest-profile.json`拥有。它绑定正式kernel与CXLMemSim artifact的控制commit和完整OCI身份、固定toolchain userland、tracked init、单一workload和两文件输出shape。`scripts/materialize_inputs.sh`调用每个输入组件自己的fresh-pull入口；本仓不重新解释上游payload。

每个`inputs.<name>`的`control_commit`拥有descriptor与artifact contract，`artifact`固定digest、source commit及SHA256事实。`materialize_inputs.sh`要求该提交中的in-repo descriptor与profile artifact逐字段相等；`pull_guest.sh`再要求OCI manifest的`build.toolchain_image`等于当前artifact contract。前者阻止控制声明漂移，后者阻止不同工具链烘焙的guest进入恢复链。run manifest只选择运行输入，不能替换已写入guest的shim、llama或动态库；这些组件变更必须repin profile并重建guest。相关失败链与终审签署见[`cxl-lab/docs/evidence`](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/docs/evidence/kimi-same-vm-paired-acceptance-v4-cnb-a2o-1jvlac414.md)。

profile可额外声明`source_files`。每项把已声明input的`artifact.source_commit`中的一个相对文件或目录，按显式`install_path`提取到materialized输入的`source/`下，并把逐文件SHA256写入`materialization.json`。tiny profile用它取得GGML trigger源码和冻结llama的公开头文件，再由`build_guest.sh`链接同一profile已经materialize的GGML DSO。这样编译来源、头文件和运行库都能回指到同一组component identity；builder不读取本机checkout。

`manifests/inputs.json`只保留两类历史事实：

- `tiny_replay`保存cxl-lab历史LFS指针对应的四个已观察文件身份，只证明本地tiny现场。
- `fixed_1p5b`保存最终本地1.5B run使用的kernel、opaque base initrd、opaque base payload、guest shim和组装输出身份。

opaque seed是否可恢复、对应digest和fresh-pull结果由`manifests/`与`docs/evidence/`记录。不得从本地build目录猜测其构造输入，也不得把本地文件存在传播成CNB可恢复。

## Development Assembly Boundary

artifact contract中的`development_execution`让cxl-lab调用本仓唯一的`run_local_component.sh`。合同分别接收`linux-cxl-type2`、`cxlmemsim`、`llama-cpp`和`cxlagent`。前三个输入必须是terminal component output；`compose_component_inputs.py`复验manifest、source identity和完整payload文件图后生成effective profile与materialization。CXLAgent继续按自己的package manifest复验并合入同一个输入树。本仓不得让调用者手抄payload路径来伪造这条级联。

```text
linux execution + cxlmemsim execution + llama execution
                         |
                         v
              compose_component_inputs.py
                         |
cxlagent component-output ---------------------+
                                                v
              build_guest.sh -> verify_guest.sh
  -> component manifest + payload
  -> cxl-lab InputSet
```

上游source、manifest、profile或payload identity改变时，本次assembly identity必须改变；未变化的上游输出保持可复用。合同声明的失败或不完整execution直接拒绝，禁止选择旧pass、宿主文件、默认路径或另一个container runtime。当前guest contract没有`incremental_build`，每个execution重新生成guest输出；`--cache-root`只复用显式编译缓存。

## Build Boundary

`scripts/build_guest.sh`只接受已经按profile materialize的输入目录和空输出目录。开发入口在完整验证后把这份guest文件图包装为标准component `manifest.json + payload/`；下游只通过该边界进入InputSet。它执行：

```text
正式kernel + 正式guest shim
  + 固定toolchain userland及动态依赖
  + 本仓rootfs/init + 一个tracked workload
  + profile声明的exact source_files（若workload需要构建一个已声明的guest helper）
  → normalized initramfs tree
  → bzImage + initrd.cpio.gz + guest-build-manifest.json
```

脚本不下载输入、不选择默认路径、不替换未声明文件、不上传制品。`scripts/verify_guest.sh`重新校验输出hash、initrd完整文件图、`/init`、单一workload与guest shim。一个guest artifact只含一个workload；tiny、paired Kimi等后续workload复用builder但产生新的digest。

`manifests/tiny-1234-profile.json`组装同一个tracked workload的显式运行形状。没有probe选择参数时，workload执行原有tiny `1234`计算；`cxl_mem_active_gate=1`先执行active-CXL机制门禁，再进入共用batch-copy与tiny计算，使声明的机制产生第一条业务判定；`cxl_model_supply_probe=1`改为执行model-supply门禁。cmdline再提供`cxl_cublas_registration_expected=<N>`时，workload先加载正式llama artifact中的`libggml-cuda.so.0`、`libcublas.so.12`和`libcublasLt.so.12`，要求`cublasCreate_v2`之前的library registration窗口精确覆盖`1..N`并成功destroy handle。随后它执行以同一exact GGML库构建的公开`ggml_flash_attn_ext`图，检查backend support、compute、synchronize和全零输入对应的数值输出，最后执行原tiny allocation、attribute、occupancy、copy、kernel launch、sync与数值检查。第二段可能产生新的registration，因此计数只属于`CUBLAS_CREATE_PROBE_BEGIN/PASS`之间的第一段窗口。profile还安装`libcxl-loader-audit.so`；workload把每个阶段的loader JSONL写到本轮可写control share，并为shim启用caller provenance。控制仓用该原始集合把实际DSO和CUDA caller回绑到guest manifest中的文件身份。Tiny payload不建立paired case epoch，也不安装case-control工具；paired生命周期只属于正式paired workload。

这个组合形状用于在完整Kimi之前重放共享CUDA初始化和基础计算边界。它不读取Kimi模型，也不证明模型解析、真实Kimi tensor placement、Kimi kernel集合、paired隔离或输出一致。输入计数必须来自exact ELF collector；workload不自行猜测或计算该值。对应run spec、verifier、result发布和正式任务入口由cxl-lab拥有。

`manifests/model-contract-run-profile.json`把固定1.5B的guest执行机制放入同一个可重建builder。artifact包含tracked workload、case control、llama和动态库，不包含模型、prompt、采样参数或stdout oracle。运行时由cxl-lab只读挂载`fixed-1p5b-model`，并在`paired-run/run-contract.json`中一次性提供模型文件名、prompt、`n_predict`、`ctx`、threads、GPU layers、temperature、seed和oracle identity。kernel cmdline只提供`cxl_fixed_binding`；cxl-lab从同一个run binding派生cmdline和QEMU case binding，workload从run contract读取并用该值建立case epoch。profile、artifact contract、builder、verifier和publisher继续使用现有component lifecycle。

容量决定产生的tensor buffer override也属于同一run contract。guest只校验并把它投影为llama的单个`--override-tensor`参数；fit算法、buffer选择和默认值仍由exact llama fit与cxl-lab capacity producer拥有，guest不推导或补偿这些状态。

该run contract分别声明guest CUDA call log、CUDA caller provenance和loader audit。workload只按`logs.guest_cuda_calls`、`logs.cuda_api_provenance`与`logs.loader_audit`三个必需布尔值启用对应producer，不在guest artifact中保存实验默认值。控制面改变这些policy时复用同一个guest artifact。各字段互不推导；它们不控制QEMU或Concordia日志，也不能由configured identity替代实际producer。

## Correctness Boundary

- source probe只证明仓库checkout与声明文件一致。
- build/verify只证明guest文件由声明输入组装。
- guest artifact fresh pull只证明文件可恢复。
- discovery、tiny `1234`、固定1.5B输出一致、Kimi correctness和tps必须由cxl-lab的独立运行任务证明。

Kimi六分片始终由`cxl-models`恢复并以只读路径提供给guest；禁止复制进本仓、rootfs seed或guest OCI。

## Opaque Seed Migration

`docs/specs/guest-seed-artifact.md`定义固定1.5B已验证三文件的临时迁移合同。`publish_seed.sh`只在发布机上接收显式文件路径，重新计算身份并发布双blob OCI；`pull_seed.sh`只按digest恢复。该seed用于CNB TCG迁移探针，不能替代后续可重建guest。

历史seed脚本与新component lifecycle并存但不互相消费。新build不得读取`manifests/inputs.json`、seed digest、base initrd或base payload。
