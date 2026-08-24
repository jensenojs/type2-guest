# Type-2 Guest Scripts

本文件约束`scripts/`子树。上层组件职责、输入身份和正确性边界见`../AGENTS.md`与`../docs/specs/`。

## Entry Points

```text
verify_source_checkout.sh
  验证non-shallow、clean checkout、JSON/Bash/Python静态形状和rootfs/init身份

build_guest.sh
  消费已materialize的formal kernel、guest shim、固定userland和单一tracked workload
  → bzImage + initrd.cpio.gz + guest-build-manifest.json

model-contract-run profile
  复用build/verify/publish入口组装固定1.5B guest机制；模型、推理参数和guest_process_maps observation只由cxl-lab运行时只读挂载与run-contract提供

build_publish_guest.sh
  日常发布只组装一次，并用verify_guest.sh重新展开initrd、核对profile、输出hash和完整文件图后发布。
  同一输入连续构建两次的字节复现检查属于构建算法、排序、mtime、压缩器或toolchain变化时的按需诊断，
  不进入每次组件发布；它曾让每份大initrd重复复制、压缩和hash，不能提供额外运行正确性。
  对一个显式profile执行materialize、build、完整verify，并以调用方给出的CNB output name发布OCI candidate。
  发布后执行artifact round-trip：按digest重新拉取、校验OCI blob和压缩guest文件身份；因为同一入口已经对build输出完成完整initramfs文件图验证，round-trip不再次解压initrd。两项都通过后入口才打印`component_fresh_pull=pass`。
  调用方给出的WORK_ROOT必须不存在；该入口先创建一次execution根，再把其下不存在的materialize-work交给
  materialize_inputs.sh。已有根目录直接失败并保留现场，不递归删除或复用。

verify_guest.sh
  重算输出hash，解包并核对完整initramfs文件图、/init、workload和guest shim

materialize_inputs.sh
  在调用者指定的空work root中checkout profile声明的组件control commit，逐字段绑定official artifact manifest，调用组件自己的pull入口；默认Docker，可显式转发Podman
  `--cache-root`按component name、control repository、control commit、manifest path和完整artifact identity建立组件级materialization cache；miss在producer完整pull验证后加锁并同文件系统原子发布，hit先重算完整文件图再复制到本次空execution root
  cache损坏或identity不一致直接失败并保留现场，不联网重拉；development override只作用于本次execution root，不能写回cache
  每个组件puller同时接收所选container runtime与`WORK/pulls/<input>`空路径；组件仓拥有自己的artifact验证规则，本仓只统一execution目录合同
  development workspace可用重复的`--development-override INPUT:PATH=SOURCE`替换一个已经materialize的普通文件；脚本要求source checkout没有tracked diff，并把artifact原字节、override字节、source remote/commit/path写入materialization.json。正式发布不传该参数

guest_artifact.py / publish_guest.sh / pull_guest.sh
  生成component-v1 OCI；通用manifest只记录source、build与payload文件图，guest-build-manifest.json作为普通payload member由guest verifier直接消费
  `pull_guest.sh`默认重新执行完整initramfs验证；`--artifact-roundtrip`只供已在同一失败边界完成完整verify的`build_publish_guest.sh`使用，并打印不同的`component_artifact_roundtrip=pass`

write_newc.py
  按规范化路径分配稳定inode并写uid/gid/mtime固定的newc；不读取宿主inode作为归档身份

seed_artifact.py
  生成observed seed manifest或验证fresh-pull目录的精确文件图

publish_seed.sh
  校验本地已验证三文件，生成确定性sparse归档并通过ORAS发布

pull_seed.sh
  只接受candidate中的repository@digest，拉取、预检、解包并逐文件验证
```

本地级联由`cxl-lab workspace run-component`协调：artifact contract声明`linux-cxl-type2`、`cxlmemsim`、`llama-cpp`与`cxlagent`。workspace owner复验每个`--input-execution`的terminal状态，`run_local_component.sh`再调用`compose_component_inputs.py`复验前三个组件的manifest、source identity与payload文件图；CXLAgent按自身package manifest复验。调用者从execution JSON手抄payload路径、绕过terminal状态或混用旧pass，都会破坏级联身份，禁止这样调用。

`run_local_component.sh`在`outputs/payload/`中构建并验证guest文件图，再用`guest_artifact.py create-manifest`写唯一`outputs/manifest.json`。`control workspace run-component`原样交付该manifest与payload actual；脚本不再产生仅供本地读取的第二种terminal shape。

## Input and Output Rules

- `build_guest.sh`、`verify_guest.sh`、`guest_artifact.py`和`seed_artifact.py`不得访问网络。`materialize_inputs.sh`是组件Git与OCI输入边界，只能访问profile声明的private sibling repository并调用上游pull入口。
- `publish_guest.sh`、`pull_guest.sh`、`publish_seed.sh`和`pull_seed.sh`是registry边界；认证来自运行环境，不读取或输出token。`pull_guest.sh`和`materialize_inputs.sh`默认使用CNB的Docker service；本机已验证rootless Podman时调用者必须显式传`--container-runtime podman`，脚本不静默切换。`materialize_inputs.sh`将该参数原样传给profile声明控制commit中的组件puller。历史seed调用者必须显式设置`ORAS_RUNTIME=podman|docker`；新component lifecycle固定在CNB Docker service执行。
- `materialize_inputs.sh`、`pull_guest.sh`和组件的`pull_component.sh`把未知选项、缺失选项值和非法runtime视为用法错误并以exit 2结束；参数已通过解析后发生的认证、Git、OCI、identity、archive或恢复错误以exit 1结束。调用者据此区分“修正argv”与“检查执行现场”。
- 所有输入路径必须由调用者显式提供。`materialize_inputs.sh`要求不存在的绝对`--work-root`，只创建自己的执行目录，不删除或复用其他composition现场。禁止默认到本地build目录、上一次workspace或tag。
- `--cache-root`必须显式给出绝对路径。CNB以`copy-on-write`节点缓存挂载该目录，避免不同pipeline UID继承不可写的共享目录；entry只保存producer已经验证的payload、完整identity与file graph，并通过同文件系统rename一次发布。命中时逐文件、mode和symlink target重新验证。identity或file graph不匹配以exit 1结束，不删除、不修复、不fallback。overlay写入只服务当前pipeline，实际hit/miss以构建日志为准。
- `.work/`和归档是生成物，不进入Git。Git只保存合同、candidate、正式digest和证据摘要。
- 脚本遇到身份不一致必须非零退出，不允许自动选择其他文件、重建seed或跳过校验。

## Evidence Boundary

source probe证明源码checkout；guest build证明组装关系；component fresh pull证明guest payload及其内部文件图可按digest恢复；seed fresh pull只证明历史三文件可恢复。任何脚本都不能单独证明QEMU启动、9P、Type-2 discovery、tiny、固定1.5B、Kimi或tps。跨组件运行与输出diff由cxl-lab统一run入口负责。

## Change Discipline

修改脚本时同步更新对应spec、manifest字段和负向测试。新增脚本前先确认职责不能由现有入口直接表达。不得为本地/CNB分别复制两套实现；环境差异通过显式参数或上层run specification传入。
