# CXL Type-2 Guest

本仓把已声明的kernel、guest CUDA shim、rootfs用户态与一个workload组装成可恢复的Type-2 guest制品。它提供`bzImage`、`initrd.cpio.gz`和逐文件manifest，供`cxl-lab`的QEMU run使用。

## 为什么需要独立的 guest 制品

[QEMU Camp Kimi Type-2项目](https://qemu.gevico.online/tutorial/2026/ch3/qemu-cxlemu/)跨越guest应用、guest kernel、PCI BAR、QEMU设备模型、host CUDA backend和CXLMemSim。每个组件都可以独立build；QEMU真正启动时，kernel、driver、shim、CUDA userland和workload必须出现在同一个guest filesystem中，且动态链接闭包与运行入口必须一致。

`type2-guest`就是这个组合边界。它把各个组件产出的文件组成一张可审计的guest文件图：

```text
Linux component
  → bzImage

CXLMemSim component
  → guest libcuda.so.1
  → cxl-gpu-case
  → tiny/cuBLAS/debug probe与GGML public graph源码

llama-cpp component
  → llama-completion
  → libggml-cuda.so.0 / libggml-base.so.0 / libggml.so.0

CUDA userland closure
  → libcudart / libcublas / libcublasLt

workload contract
  → tiny或Kimi启动脚本

上述文件
  → initramfs rootfs
  → initrd.cpio.gz
```

每个profile只包含它声明的workload和依赖。tiny profile用几分钟级的输入依次验证cuBLAS初始化、公开GGML flash-attention图和Type-2基础计算；Kimi profile包含真实llama/GGML/CUDA userland，模型六分片由run在启动时通过只读virtiofs提供。

## guest 里同时存在的三个视角

```text
guest kernel视角
  PCI function → cxl_type2_accel → cache0 / mem0 / HDM-DPA状态

guest CUDA runtime视角
  libcudart/libcublas → libcuda.so.1 shim → BAR2 command ABI

guest workload视角
  tiny probe或llama/GGML → allocation/copy/module/kernel/sync → 数值或token
```

这三个视角在同一guest boot内按时间顺序汇合：kernel先建立设备状态，CUDA shim再建立BAR2通道，workload最后消费这些能力。guest制品的价值在于把这个顺序所需的所有字节固定为一个immutable input。

## 本仓库在系统中的位置

`type2-guest`负责生成guest操作系统制品。它从已经发布的组件中选择文件，把kernel、driver、CUDA shim、动态库和一个workload放进同一个initramfs，输出QEMU可以直接启动的`bzImage`与`initrd.cpio.gz`。

它不实现QEMU设备模型、CXLMemSim backing store或Concordia/HetGPU。它也不决定一轮正式任务消费哪些digest；这些选择由[`cxl-lab`](https://cnb.cool/gevico.online/jensen/cxl-lab)的run manifest固定。

## 构建与发布控制链

这条链回答“哪些源码被编译，哪些文件进入guest，最终运行任务消费哪个digest”。

```text
cxl-lab
  │
  │ 选择exact source commit
  │ 读取component candidate
  │ 执行stage → fresh-pull → promote
  │ 更新source lock、artifact manifest与run manifest
  │
  ├─────────────────────────────────────────────┐
  │                                             │
  v                                             v
CXLMemSim仓                                   其他组件仓
  │                                             ├── qemu-cxl-type2
  │ 编译                                        ├── Concordia
  ├── cxlmemsim_server                          ├── linux-cxl-type2
  ├── guest libcuda.so.1 shim                   └── llama-cpp
  ├── cxl-gpu-case
  ├── CUDA tiny/probe DSO
  └── 调试与静态分析工具
  │
  │ 发布为cxlmemsim OCI component
  v
type2-guest仓
  │
  │ 从已晋升的组件制品中取文件
  │
  ├── linux-cxl-type2
  │     └── bzImage
  │
  ├── CXLMemSim component
  │     ├── guest libcuda.so.1
  │     ├── cxl-gpu-case
  │     └── 当前profile声明的tiny或cuBLAS probe源码
  │
  ├── llama-cpp component
  │     ├── llama-completion，Kimi profile使用
  │     ├── libggml-cuda.so.0 / libggml-base.so.0 / libggml.so.0
  │     └── tiny profile的exact GGML公开头文件
  │
  └── 对应profile声明的CUDA userland依赖闭包
        ├── libcudart
        ├── libcublas
        └── libcublasLt
  │
  │ scripts/build_guest.sh组装并由scripts/verify_guest.sh复核
  v
type2-guest OCI
  ├── bzImage
  └── initrd.cpio.gz
  │
  v
cxl-lab current run manifest
  └── 固定QEMU、CXLMemSim、Concordia与guest digest
      同时固定VM参数、oracle和result repository
```

这里存在两种guest profile。Kimi profile打包正式llama workload；tiny profile打包模型无关的CUDA/cuBLAS probe，并从profile冻结的CXLMemSim source commit和llama source commit提取GGML trigger源码与公开头文件，在组装时链接该profile的exact GGML DSO。两者复用组装器，输入文件图和输出digest相互独立。具体输入以[`manifests/guest-profile.json`](manifests/guest-profile.json)和[`manifests/tiny-1234-profile.json`](manifests/tiny-1234-profile.json)为准。

## 本地级联组装

本地开发与CNB使用同一个组装器。上游在本地以`execution.json`交接，在CNB以OCI fresh-pull目录交接；两者到达type2-guest时都必须具有经过验证的manifest与payload，组装脚本不关心来源名称。

```text
guest profile
  + linux component execution
  + cxlmemsim component execution
  + llama component execution
                    |
                    v
       compose_component_inputs.py ----------+
                                             |
cxlagent component output -------------------+-- run_local_component.sh
                                               |
                                               v
                                  guest manifest + bzImage + initrd
                                               |
                                               | type2-guest execution.json
                                               v
qemu execution + concordia execution + cxlmemsim server execution
                                               |
                                               v
                              cxl-lab workspace compose -> InputSet
                                               |
                                               v
                                      experiment compose/run/collect
```

[`cxl-lab workspace run-component`](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/scripts/workspace/AGENTS.md)会对合同声明的`--input-execution NAME=execution.json`重新核对terminal manifest后再挂载payload。调用者不需要也不允许从execution中手抄宿主payload路径。

本仓[`type2-tiny-guest-artifact-contract.json`](manifests/type2-tiny-guest-artifact-contract.json)与[`type2-fixed-1p5b-guest-artifact-contract.json`](manifests/type2-fixed-1p5b-guest-artifact-contract.json)声明[`scripts/run_local_component.sh`](scripts/run_local_component.sh)和四个输入：`linux-cxl-type2`、`cxlmemsim`、`llama-cpp`与`cxlagent`。前三个输入由[`scripts/compose_component_inputs.py`](scripts/compose_component_inputs.py)消费各自terminal manifest与payload；上游identity变化只使依赖它的guest execution失效。调用者不能用手工payload路径绕过terminal状态与manifest复验。

`--execution-root`必须是不存在的绝对路径，`--cache-root`必须已经存在；当前合同没有持久native build tree，cache只服务组装过程中可复用的编译对象。完整参数以从`cxl-lab`执行的`uv run python scripts/harness.py workspace run-component --help`为准。

组装成功证明四个声明输入形成了可验证的guest文件图。它不证明QEMU启动、Type-2 discovery、CUDA数值、Kimi correctness或TPS。合同声明的execution缺失、失败或不完整时，workspace owner在启动组装容器前直接失败，不选择旧pass、不搜索宿主文件、不自动改用OCI。

## guest profile 的身份合同

`guest-profile.json`拥有进入guest文件图的组件身份。每个`inputs.<name>`同时声明控制仓身份和制品身份：`control_commit`固定含descriptor与artifact contract的提交，`artifact`固定repository、digest、source commit及各SHA256事实。

两道独立闸门让这个声明不能只停留在run侧：

```text
materialize_inputs.sh
  → control_commit中的in-repo descriptor与profile artifact逐字段相等

pull_guest.sh
  → OCI制品内manifest.build.toolchain_image与当前artifact contract相等
```

第一道闸门拒绝控制仓声明与profile漂移；第二道闸门拒绝由不同工具链烘焙出的guest。run manifest声明的组件身份只决定运行任务的输入，不能替换已经写入initramfs的shim、llama或其动态库。变更这些组件时，必须先repin guest profile，再重建并发布guest，最后让run引用新的guest制品。

2026-08-10的工具链GC事故曾两次暴露这条边界：只替换run侧组件制品没有改变guest内旧字节；profile repin后重新构建的guest才进入终审通过链。失败链和终审签署见[`cxl-lab/docs/evidence`](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/docs/evidence/kimi-same-vm-paired-acceptance-v4-cnb-a2o-1jvlac414.md)。

## C_init、C_ggml 与 C_tiny 怎样缩小下一轮 Kimi 的未知量

早期tiny guest已经能加载`libcublas_create_probe.so`和`libtiny_cuda.so`，因此可以覆盖cuBLAS初始化与基础BAR2计算。它没有任何程序把正式`libggml-cuda.so.0`的公开图送入guest CUDA runtime。profile中虽然已经安装`libggml-base.so.0`和`libggml-cuda.so.0`，但没有GGML trigger源码、`ggml/include`、`libggml.so.0`或编译产物；原builder只复制profile列出的文件和已有ELF的`ldd`闭包。

`tiny-1234-profile.json`现在将这组构造输入作为同一个guest文件图的一部分：

```text
CXLMemSim artifact.source_commit
  -> qemu_integration/guest_libcuda/ggml_flash_attn_ext_trigger.cpp

llama-cpp artifact.source_commit
  -> ggml/include

same profile llama-cpp component
  -> libggml-cuda.so.0
  -> libggml-base.so.0
  -> libggml.so.0

build_guest.sh
  -> compile with exact headers and libraries
  -> RPATH=/opt/llama/bin
  -> ldd dependency closure
  -> /bin/ggml-flash-attn-ext-trigger in initrd
```

`materialize_inputs.sh`从已经fresh-pull并按producer manifest验证的component payload复制`source_files`，把producer source commit以及每个复制文件的路径、大小和SHA256写进`materialization.json`。本地development assembly使用同一个`compose_component_inputs.py`选择和复制这些成员。`build_guest.sh`重新核对profile hash、source commit、路径、大小和SHA256后才编译；`verify_guest.sh`要求声明的trigger实际存在于解包后的initrd。这样guest运行时不会依赖某个未声明的主机checkout或头文件目录。

运行任务在同一case epoch中保持以下顺序：

```text
C_init
  3346个exact library registration
  -> cublasCreate_v2
  -> cublasDestroy_v2

C_ggml
  exact public ggml_flash_attn_ext graph
  -> CUDA backend support
  -> tensor allocation and graph compute
  -> synchronize
  -> zero-input numerical oracle

C_tiny
  allocation, copy, attribute, occupancy, lookup, launch and synchronize
  -> result=1234
```

这条组合guest把共享CUDA初始化、真实GGML backend图与最小BAR2计算放在一份可恢复制品中。它为下一次Kimi排除这些已知共享边界；Kimi的六分片模型解析、真实tensor shape、完整kernel集合、paired case隔离和输出比较继续由正式same-VM run回答。运行合同、日志验收和immutable result由[`cxl-lab`](https://cnb.cool/gevico.online/jensen/cxl-lab)拥有。

## QEMU启动后的运行链

构建完成后，`type2-guest`仓本身退出链路。QEMU启动的是它生成的kernel与initramfs；后续CUDA调用发生在guest进程、PCI BAR、QEMU设备模型和host GPU之间。

```text
guest workload
  ├── Kimi：llama-completion → GGML CUDA backend
  └── tiny：cuBLAS初始化 → GGML flash-attention图 → CUDA 1234 probe
          │
          v
guest CUDA userland
  libcudart / libcublas / libcublasLt
          │ CUDA Driver API
          v
guest libcuda.so.1 shim
  │ 发现vendor/device匹配的PCI Type-2设备
  │ 打开/sys/bus/pci/devices/<BDF>/resource2
  │ mmap BAR2
  │ 把API参数写入命令寄存器与data window
  │ 写CXL_GPU_REG_CMD并等待完成状态
  v
QEMU cxl-type2 BAR2 handler
  │ 解析CXL_GPU_CMD_*
  │
  ├── CUDA执行支路
  │     cxl_hetgpu
  │       → Concordia提供的libnvcuda.so
  │       → NVIDIA Driver
  │       → L40
  │
  └── CXL内存与一致性支路
        device_mem / BAR4 shadow与coherency状态
          → CXLMemSim TCP或共享内存transport
          → backing store、延迟与CXL操作统计
```

CXLMemSim与Concordia/HetGPU由同一个QEMU `cxl-type2`设备模型连接，承担不同状态。CUDA module、allocation、copy、kernel launch与synchronize主要进入HetGPU和真实NVIDIA Driver；CXL memory access、cache flush、coherency和backing-store请求进入CXLMemSim。部分copy同时更新QEMU的shadow device memory并触发coherency记录，所以两条支路会在内存状态上相交。它们不能画成“先经过CXLMemSim，再进入Concordia”的单向串联。

## driver、设备节点与BAR2

`linux-cxl-type2`提供guest kernel与Type-2 driver源码，负责guest中的PCI/CXL设备发现和内核侧映射边界。导师描述的目标guest节点包括`/dev/cxl/cache0`、`/dev/cxl/mem0`与`/dev/cxl_gpu0`。

这三个节点的源码、Git历史与正式运行调查保存在cxl-lab的[`/dev/cxl_gpu0`设备合同调查](https://cnb.cool/gevico.online/jensen/cxl-lab/-/blob/main/docs/evidence/cxl-gpu-device-node-contract.md)。该文档记录了检索过的exact commit、`cache0`与`mem0`的创建链和file operations、当前PCI `resource2`消费者、QEMU BAR2注册、tiny与Kimi原始日志，以及继续识别导师环境中`cxl_gpu0`所需的major/minor、sysfs owner和调用者证据。

当前正式guest CUDA transport的源码位于CXLMemSim component内。它扫描`/sys/bus/pci/devices`，按PCI vendor/device ID找到Type-2设备，然后直接打开该设备的`resource2`并mmap BAR2；它没有打开`/dev/cxl_gpu0`。因此当前实际计算链是：

```text
guest libcuda shim
  → PCI sysfs resource2
  → BAR2 MMIO
  → QEMU cxl-type2 command handler
```

当前运行证据说明缺少`/dev/cxl_gpu0`没有阻断现有BAR2计算链；它没有说明导师的设备合同允许永久缺少该节点。若取得的导师driver或脚本证明CUDA命令必须经`/dev/cxl_gpu0`，README、shim transport、driver接口、guest profile和cxl-lab oracle需要在同一次结构变更中更新。在取得该证据前，不能把`/dev/cxl_gpu0`写成当前CUDA请求的必经层，也不能创建只满足路径检查的空节点或别名。

## 模型供给与证据边界

Kimi模型由`cxl-models`恢复为task级普通文件视图，再以只读virtiofs提供给paired guest。模型不进入guest OCI。9P服务于paired result与历史的独立共享probe；它不定义正式Kimi模型供给路径。

[`scripts/AGENTS.md`](scripts/AGENTS.md)说明组装、验证、发布和恢复入口，`docs/evidence/`记录真实build与run。source probe只证明源码checkout，guest build只证明文件图，fresh-pull只证明OCI可以按digest恢复。QEMU启动、Type-2 discovery、tiny数值结果、Kimi paired correctness与TPS由`cxl-lab`中的独立run和result证明。

历史fixed-1.5B opaque seed保留为迁移oracle；它与可重建guest使用不同输入合同。
