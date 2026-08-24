---
status: completed
---

# Type-2 guest组装与制品边界

> 本文记录最初从opaque seed迁出的历史切片，不是当前执行合同。文中提到的`manifests/inputs.json`、seed contract和fixed-name产品已经退出当前代码；当前Formal/Tiny输入与输出边界见仓库`AGENTS.md`、`README.md`和`docs/specs/reproducible-guest.md`。

## 问题与范围

当前本地Type-2 tiny和固定1.5B已经通过，但kernel、initrd与payload来自历史build现场。固定1.5B runner还会复制opaque payload并在运行前替换shim。若继续沿用该路径，同一guest身份可以对应不同实际payload，CNB也无法从可销毁workspace恢复输入。

本切片为BR3。它先建立独立源码仓和单一组装入口，完整记录现有seed的已知事实与不可重建部分。真实OCI发布、CNB discovery与模型运行属于后续切片。

## 目标结构

```text
type2-guest/
├── AGENTS.md                         # 组件职责、权威条件和证据边界
├── README.md                         # 公共入口
├── docs/
│   ├── specs/guest-artifact.md       # 本切片目标和接口
│   └── evidence/local-seed-inventory.md
├── manifests/inputs.json             # 已观察seed和组装输入的唯一声明
├── rootfs/init                       # 固定1.5B guest入口
├── scripts/
│   ├── AGENTS.md                     # 脚本入口、输入输出和证据边界
│   ├── build_guest.sh                # 只组装声明输入
│   ├── verify_guest.sh               # 验证最终文件事实
│   └── verify_source_checkout.sh     # CNB source probe
└── .cnb.yml                          # 当前只提供source probe
```

本仓负责最终guest文件，不负责kernel、shim、QEMU、backend、runner或模型源码。Kimi模型保持外部只读输入。

## 调用链

```text
linux kernel artifact ─┐
CXLMemSim shim artifact ├─> type2-guest build_guest.sh
rootfs seed/recipe ─────┘            |
                                     v
                         guest-manifest + guest files
                                     |
                         future OCI publish/fresh pull
                                     |
                              cxl-lab run spec
```

## 当前输入事实

`tiny_replay`四文件来自cxl-lab commit `23f4123`的Git LFS指针和`manifests/artifacts/type2-tiny-guest.json`。它们只保护本地tiny现场，LFS对象尚未形成新的远端guest权威。

固定1.5B base initrd与base payload只存在于本地已验证build现场。最终run使用的组装源码后来进入CXLMemSim commit `4910c7cf2c813698952857f20988ac66dae7fe9d`；QEMU和Concordia对应修改分别进入`49b1a4e0edd7e1605975292fd62b85d2942db80b`与`e680a2ecc9cf10a06e664c5b599e23b72582d24b`。这能追踪代码变化，不能推出opaque seed的构造过程。

## 最小接口约束

- build必须显式接收assembly名、kernel、base initrd、base payload、guest shim和空输出目录。
- 每个输入必须与`manifests/inputs.json`中的size和SHA256一致。
- `/init`只来自本仓`rootfs/init`；payload中的shim只来自声明输入。
- build不下载、不fetch、不初始化submodule、不使用默认值或上一次workspace。
- 最终manifest记录type2-guest源码commit、输入与输出文件事实。
- 未发布的opaque seed不能作为CNB任务输入；后续必须先取得不可变digest。
- Kimi六分片不得进入源码仓或guest artifact。

## 删除与保留

保留旧本地runner和build目录作为已验证现场。新的云端run不得把运行时shim替换当成正式组装接口；最终guest artifact必须在启动前完成组装并拥有自己的digest。当前不删除CXLMemSim中的历史本地runner，组件AGENTS将其视为本地证据入口，不视为云端guest权威。

## 停止与拒绝条件

首个source切片在CNB/GitHub同SHA、source probe通过、seed身份和不可重建边界完整记录后停止。出现以下情况即拒绝：从build目录反推未记录输入；上传Kimi到guest仓；运行时修改payload却沿用旧digest；用本地文件存在关闭CNB恢复；把组装成功传播成Type-2 correctness。

## 验收

- JSON、Bash和YAML静态检查通过。
- source probe拒绝shallow与dirty checkout。
- build/verify入口没有网络操作和隐式输入。
- `rootfs/init`与固定本地1.5B现场记录的SHA256一致。
- CNB与GitHub保存同一source commit，CNB exact SHA source probe通过。
- 本切片不宣称已经发布guest OCI或运行CNB Type-2。
