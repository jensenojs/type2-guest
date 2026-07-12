# Type-2 Guest Scripts

本文件约束`scripts/`子树。上层组件职责、输入身份和正确性边界见`../AGENTS.md`与`../docs/specs/`。

## Entry Points

```text
verify_source_checkout.sh
  验证non-shallow、clean checkout、JSON/Bash/Python静态形状和rootfs/init身份

build_guest.sh
  消费显式kernel、base initrd、base payload、guest shim
  → bzImage + initrd.cpio.gz + payload.ext4 + guest-manifest.json

verify_guest.sh
  重算输出hash，检查initrd内/init和payload内/lib/libcuda.so.1

seed_artifact.py
  生成observed seed manifest或验证fresh-pull目录的精确文件图

publish_seed.sh
  校验本地已验证三文件，生成确定性sparse归档并通过ORAS发布

pull_seed.sh
  只接受candidate中的repository@digest，拉取、预检、解包并逐文件验证
```

## Input and Output Rules

- `build_guest.sh`、`verify_guest.sh`和`seed_artifact.py`不得访问网络。
- `publish_seed.sh`和`pull_seed.sh`是本目录仅有的registry边界；认证来自运行环境，不读取或输出token。调用者必须显式设置`ORAS_RUNTIME=podman|docker`。Fedora使用Podman并传`REGISTRY_AUTH_FILE`；CNB Docker service使用Docker。脚本不自动猜测容器运行时。
- 所有输入路径必须由调用者显式提供。禁止默认到本地build目录、上一次workspace或tag。
- `.work/`和归档是生成物，不进入Git。Git只保存合同、candidate、正式digest和证据摘要。
- 脚本遇到身份不一致必须非零退出，不允许自动选择其他文件、重建seed或跳过校验。

## Evidence Boundary

source probe证明源码checkout；guest build证明组装关系；seed fresh pull证明文件可按digest恢复。任何脚本都不能单独证明QEMU启动、Type-2 discovery、tiny、固定1.5B、Kimi或tps。跨组件运行与输出diff由cxl-lab的统一run入口负责。

## Change Discipline

修改脚本时同步更新对应spec、manifest字段和负向测试。新增脚本前先确认职责不能由现有入口直接表达。不得为本地/CNB分别复制两套实现；环境差异通过显式参数或上层run specification传入。
