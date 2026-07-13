# Type-2 Guest Repository

## Role

本仓库负责把声明的kernel、guest shim和rootfs输入组装成最终Type-2 guest输入。linux-cxl-type2负责kernel/driver源码，CXLMemSim负责guest shim源码，cxl-lab负责选择组件digest并运行QEMU；本仓不接管这些职责。

项目目标、正确性阶梯和CNB/Kimi边界由`/home/jensen/Projects/cxl-memsim/AGENTS.md`定义。云端认证、registry和任务操作遵循`/home/jensen/Projects/cxl-cloud/AGENTS.md`。

## Source Authority

CNB `gevico.online/jensen/type2-guest`是项目primary，GitHub `jensenojs/type2-guest`保存同SHA公开镜像。两个远端不能独立产生历史；跨组件运行只消费cxl-lab source lock声明的exact source。

## Input Model

`manifests/inputs.json`区分两类事实：

- `tiny_replay`保存cxl-lab历史LFS指针对应的四个已观察文件身份，只证明本地tiny现场。
- `fixed_1p5b`保存最终本地1.5B run使用的kernel、opaque base initrd、opaque base payload、guest shim和组装输出身份。

opaque seed是否可恢复、对应digest和fresh-pull结果由`manifests/`与`docs/evidence/`记录。不得从本地build目录猜测其构造输入，也不得把本地文件存在传播成CNB可恢复。

## Build Boundary

`scripts/build_guest.sh`只接受`manifests/inputs.json`中声明的`fixed_1p5b`输入，并逐项验证size和SHA256。它执行：

```text
声明kernel
  + opaque base initrd + 本仓rootfs/init
  + opaque base payload + 声明guest shim
  → kernel + initrd.cpio.gz + payload.ext4 + guest-manifest.json
```

脚本不下载输入、不选择默认路径、不替换未声明文件、不上传制品。`scripts/verify_guest.sh`重新校验输出hash、initrd中的`/init`和payload中的`/lib/libcuda.so.1`。

## Correctness Boundary

- source probe只证明仓库checkout与声明文件一致。
- build/verify只证明guest文件由声明输入组装。
- guest artifact fresh pull只证明文件可恢复。
- discovery、tiny `1234`、固定1.5B输出一致、Kimi correctness和tps必须由cxl-lab的独立运行任务证明。

Kimi六分片始终由`cxl-models`恢复并以只读路径提供给guest；禁止复制进本仓、rootfs seed或guest OCI。

## Opaque Seed Migration

`docs/specs/guest-seed-artifact.md`定义固定1.5B已验证三文件的临时迁移合同。`publish_seed.sh`只在发布机上接收显式文件路径，重新计算身份并发布双blob OCI；`pull_seed.sh`只按digest恢复。该seed用于CNB TCG迁移探针，不能替代后续可重建guest。
