# Type-2 Guest Scripts

本文件约束`scripts/`子树。上层组件职责、输入身份和正确性边界见`../AGENTS.md`。

## Owner Chain

```text
profile artifact identities
  -> control.workspace artifact restore
  -> outputs/manifest.json + outputs/payload/
  -> compose_component_inputs.py
  -> build_guest.sh
  -> verify_guest.sh
  -> control cnb job publish-component-candidate + generic digest fresh restore
```

artifact restore、archive安全、OCI传输、candidate和fresh restore属于已安装的通用control。Guest脚本只拥有profile声明怎样组成initramfs。这里不得重新实现ORAS、artifact manifest、Git clone、askpass、component cache或producer puller。

## Entry Points

`run_local_component.sh`是Formal与Tiny共用的组件入口。调用者传入profile以及合同声明的每个`NAME=OUTPUTS`标准产品；`compose_component_inputs.py`要求输入集合与profile完全相等，并复验每个manifest、source identity和payload文件图。入口随后调用build与verify，原始payload写入`component/outputs/payload/`；generic component owner在相邻位置写唯一的`component/outputs/manifest.json`。

`run_cnb_component.sh CONTRACT PROFILE OUTPUT_NAME`是CNB业务叶子。它把profile中每个六字段artifact交给generic restore，将返回的manifest与payload排成标准product，再调用generic run-component和CNB candidate发布入口。该入口委托同一个artifact owner并只添加provider framing。脚本不解析archive、不克隆上游仓库、不选择默认profile，也不判断candidate是否晋升。

`build_guest.sh`消费已经compose的输入目录、effective profile和空输出目录，生成`bzImage`、`initrd.cpio.gz`与`guest-build-manifest.json`。`verify_guest.sh`重算输出hash，解包并核对完整initramfs文件图、`/init`、单一workload与guest shim。`write_newc.py`按规范化路径分配稳定inode并写固定uid、gid和mtime。

## Failure Boundary

profile字段、输入集合或artifact identity错误在registry或build effect之前失败。generic restore负责digest、manifest、archive和完整payload；composer负责Guest需要的component名称、source identity、source_files与文件图；builder负责initramfs构造；verifier负责最终Guest内容。任何边界都不选择旧产品、不扫描邻近目录、不改用ambient输入，也不把异常转成成功candidate。

`.work/`只保存当前CNB执行现场。唯一持久cache是合同明确交给builder的compiler cache；上游artifact恢复不建立Guest私有第二cache。Formal与Tiny可以并行，但各自拥有独立execution、payload和candidate。

## Evidence Boundary

source probe只证明Git源码和声明可解析；compose/build/verify只证明profile声明的输入形成了Guest文件图；generic publish中的fresh restore只证明该文件图可按digest恢复。QEMU启动、Type-2 discovery、Tiny数值、Kimi correctness与TPS由cxl-lab workflow和observation owner证明。

修改profile消费或输出形状时，Formal与Tiny contract必须一起检查。新增脚本前先证明现有entrypoint、composer或generic control在结构上无法承接；环境差异留在显式参数或CNB event，不复制第二套实现。
