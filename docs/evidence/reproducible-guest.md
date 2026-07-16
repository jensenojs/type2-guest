# 可重建 Type-2 guest 制品证据

## 目标与输入边界

本轮只证明一个绑定 `model-share-probe` workload 的 Type-2 guest 可以从正式 kernel、正式 CXLMemSim guest shim、固定 toolchain userland 和 tracked rootfs 源码确定性组装、发布并按 OCI digest 恢复。输出只有 `bzImage` 与 `initrd.cpio.gz`。Kimi 模型不进入 guest 制品。

最终 producer source 是 `27a2100289f828fe4110f63d2aab12941863f15c`。它的 workload 挂载只读 9P share，打印 mount 原文和 nonce，要求恰好六个 GGUF 分片并逐片打印名称与字节数，然后验证 guest 创建文件失败。分片枚举只读取目录元数据。

## 失败链与修订

首次真实 CNB build `cnb-j9g-1jtlteqfb` 在正式 kernel 与 shim 都恢复成功后，因固定 toolchain 中不存在 `/usr/sbin/poweroff` 失败。缺少 candidate 和 publish marker 是该失败的下游结果。guest source 随后增加 `rootfs/guest_poweroff.c`，直接调用 Linux power-off reboot command；builder 编译它并把 binary、loader 与 libc 一起纳入完整 initramfs 文件图。相同合成输入连续构建两次后，`bzImage`、`initrd.cpio.gz` 与 build manifest 均逐字节一致。

修订后的 CNB build `cnb-80o-1jtltsi29` 已通过，但第一次 fresh pull `cnb-01d-1jtlu0bcc` 在 OCI blob hash、artifact 文件图和 `guest_verify=pass` 之后失败：恢复入口试图把已验证目录移动到一个父目录尚不存在的显式输出路径。`pull_guest.sh` 已在确认目标不存在后创建输出父目录。后续 fresh pull `cnb-abg-1jtlu3ot0` 通过，证明修订发生在恢复入口，没有绕过任何身份或文件图校验。

关闭本任务前又发现下一任务要求 guest 观察六个 Kimi 分片的名称与 size，而已生成 probe 只证明 mount、nonce 与写拒绝。将这个缺口留给运行层会要求替换 initramfs 内固定 workload，破坏一个 digest 只绑定一个 workload 的合同。因此 producer 增加只读分片元数据枚举，并重新发布制品；旧 digest只保留在 Git 历史。

首次使用该制品进入真实 TCG guest 的任务`cnb-qfg-1jtlvf4a4`已经完成 Type-2 discovery、9P mount和nonce回显，随后在文件 size 枚举处失败：Bash process substitution要求`/dev/fd/63`，而该最小 initramfs没有提供这个路径。这个依赖没有出现在builder的rootfs文件图中，因此旧build的本地合同无法发现它。workload随后改用manifest已声明的`/usr/bin/stat`，并把该binary加入guest profile。相同合成输入仍连续构建两次逐字节一致；新制品完成CNB exact build、independent fresh pull和promotion。

## 最终任务与身份

被真实 TCG 否决的旧 build/publish：

```text
CNB task: cnb-uro-1jtlu9csg
source commit: 2228b90be6020e72bce4b95ef621c6e3ce438332
runner log SHA256: 165c2308525c2f55d4d35d80b9729b19e8bfe2a8cc75d5995eeda8db8428ab6b
component-candidate output SHA256: 57f5a69c661b92547e2e7644df8eeda1b5b761b50802173b31cb6a7f661900e4
```

被真实 TCG 否决的旧 independent fresh pull：

```text
CNB task: cnb-qd8-1jtlubrqk
candidate control commit: 7dd35054439f87b81beade4f3c78a49c0257540b
runner log SHA256: 1865402344eb5f2b7c43db2e9b34507b5e8adbd371844321c43f261906d32fcd
```

被真实 TCG 否决的旧 artifact：

```text
repository: docker.cnb.cool/gevico.online/jensen/type2-guest
digest: sha256:01eec873d240e362534d66f47fc1a2926f43ab4894b6f62f4485a5b993d011ac
archive SHA256: afa9703781bc729724a5f449cb7d9a27c136f80744fff9a74d8f0bcfac704f64
manifest SHA256: fbc292397894d3105427f8059910dcaec21736f1337860528e3d6321adbf376b
profile SHA256: f83d13e6548afc9467f104efd1266097937d972caffef7c584546de45885ff78
source commit: 2228b90be6020e72bce4b95ef621c6e3ce438332
promotion commit: 68aa62f7f41ff59e83b746b56fa27b715c4a4091
```

最终 build/publish：

```text
CNB task: cnb-ks8-1jtlvimk7
source commit: 27a2100289f828fe4110f63d2aab12941863f15c
runner log SHA256: 60dc4ac050d9efe53f4d5f05e49b34ba6a941abc5faa5a91b2a3cdf5989d71f6
component-candidate output SHA256: 46f507dda9219e6508ace5a8e0e1767eda9858fc90fd6f006f8f2b2aae8cac57
```

最终 independent fresh pull：

```text
CNB task: cnb-uqo-1jtlvlaj2
candidate control commit: 6e15957e64857e1e2a519d9133508f6e718839c0
runner log SHA256: 0da6a309f2fd85e01f99c9d0bc8c3762dee61818aabd3e80a7d2646185d7eea4
```

正式 artifact：

```text
repository: docker.cnb.cool/gevico.online/jensen/type2-guest
digest: sha256:60cf50a08039284640b6b7dd0b81b1d968ddbee9a459078fb92b16c965c7ff13
archive SHA256: 15f1207f519f921b68fdc91dab0976ed0907ea30a04b5bf369669d003311ae70
manifest SHA256: 9325f2040314824a631dc5d4ee13c10b08b446db94b0b7834e190abb5891d09c
profile SHA256: 2cce6384a33d95815bd28db39ff7b969eda15fd93cae1d60485a1f334242c7dd
source commit: 27a2100289f828fe4110f63d2aab12941863f15c
promotion commit: 6a4cfd959edcf70b107da62402ff5ee40f154472
```

## 结论边界

这组证据证明：正式上游组件可按 exact identity 恢复；相同输入的两次 guest build 逐字节一致；OCI candidate 可以按 digest 独立恢复；恢复后的两文件、initramfs 完整文件图、tracked init、tracked workload、shim 和关机 helper 一致。

后续 cxl-lab 任务`cnb-ifg-1jtlvtmg9`已经证明QEMU启动该guest、9P只读挂载、六个分片的host/guest名称和size逐项一致、写拒绝、post-seal和cleanup。该结果保存在cxl-lab的`docs/evidence/kimi-model-share-cnb-tcg.md`。

这组制品证据仍不证明：Type-2 tiny返回`1234`；llama能加载Kimi；Kimi baseline/concordia correctness或TPS。下一边界由任务图决定，制品本身不要求每轮Kimi运行重复发布或重复model-share probe。
