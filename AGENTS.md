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
- [source、component execution与artifact transport](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/control/workspace/AGENTS.md)
- [CNB provider lifecycle](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/control/cnb/AGENTS.md)
- [本lab workflow、result与trigger](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/workflow/AGENTS.md)
- [观测、归约与报告](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/observation/AGENTS.md)

## Source Authority

CNB `gevico.online/jensen/type2-guest`是项目primary，GitHub `jensenojs/type2-guest`保存同SHA公开镜像。两个远端不能独立产生历史；跨组件运行只消费cxl-lab source lock声明的exact source。

## Input Model

可重建guest的当前输入由Formal与Tiny各自的profile拥有。每个`inputs.<name>`只包含一个六字段`artifact`，固定repository、digest、source commit、profile、manifest与archive身份。控制仓提交、manifest路径、producer puller和缓存落点都不属于Guest业务身份；generic artifact owner按digest恢复并验证标准`outputs/manifest.json + outputs/payload/`产品。

Guest source commit封存profile原字节，component execution再封存profile hash。run manifest只能选择已经构建出的Guest artifact，不能替换已写入initramfs的shim、llama或动态库；这些组件变化必须先更新profile并重建Guest。相关失败链与终审签署见[`cxl-lab/docs/evidence`](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/docs/evidence/kimi-same-vm-paired-acceptance-v4-cnb-a2o-1jvlac414.md)。

profile可额外声明`source_files`。每项把已声明input的`artifact.source_commit`中的一个相对文件或目录，按显式`install_path`提取到materialized输入的`source/`下，并把逐文件SHA256写入`materialization.json`。tiny profile用它取得GGML trigger源码和冻结llama的公开头文件，再由`build_guest.sh`链接同一profile已经materialize的GGML DSO。这样编译来源、头文件和运行库都能回指到同一组component identity；builder不读取本机checkout。

## Development Assembly Boundary

两个artifact contract都通过`development_execution`调用唯一的`run_local_component.sh`。Formal接收profile声明的Concordia、kernel、CXLMemSim与llama标准产品；Tiny只接收kernel、CXLMemSim与llama。`compose_component_inputs.py`复验每个`outputs/manifest.json`、source identity和完整payload文件图后生成effective profile与materialization。没有profile consumer的目录不能作为ambient输入进入Guest。

```text
profile-declared standard component products
  -> compose_component_inputs.py
  -> build_guest.sh -> verify_guest.sh
  -> outputs/manifest.json + outputs/payload/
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

`workloads/model-contract-run`是cxl-lab Bootstrap使用的正式Sweep Guest workload。它的profile和artifact contract分别由本仓的`manifests/model-contract-run-profile.json`与`manifests/type2-model-guest-artifact-contract.json`拥有；cxl-lab Task只选择`type2-model-guest`组件，不维护这些组件内部文件。该workload不包含模型文件，模型仍由cxl-lab按本轮sealed input只读挂载。

## Correctness Boundary

- source probe只证明仓库checkout与声明文件一致。
- build/verify只证明guest文件由声明输入组装。
- generic artifact publish中的digest fresh restore只证明文件可恢复。
- discovery、tiny `1234`、固定1.5B输出一致、Kimi correctness和tps必须由cxl-lab的独立运行任务证明。

Kimi六分片始终由`cxl-models`恢复并以只读路径提供给guest；禁止复制进本仓、rootfs seed或guest OCI。
