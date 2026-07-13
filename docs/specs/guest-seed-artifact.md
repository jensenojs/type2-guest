---
status: completed
---

# 固定1.5B guest迁移seed

## 目的

CNB尚不能从源码重建完整guest，但本地已经有一组通过固定1.5B Type-2输出对齐的最终kernel、initrd和payload。将这三项作为明确标注的opaque seed发布，可以先验证CNB QEMU/Concordia/CXLMemSim组合是否保持本地已知语义，再逐步替换为可重建guest。

该seed是迁移探针，不是最终guest构建模型。

## 预期结构

```text
type2-guest/
├── manifests/
│   ├── inputs.json
│   ├── seed-contract.json
│   └── artifacts/fixed-1p5b-seed.json
├── scripts/
│   ├── seed_artifact.py
│   ├── publish_seed.sh
│   └── pull_seed.sh
└── docs/evidence/fixed-1p5b-seed.md
```

Git只保存合同、candidate和最终digest，不保存三项大文件或压缩归档。

## 文件图与身份

archive只接受三个普通文件：

```text
bzImage
initrd.cpio.gz
payload.ext4
```

发布前从文件重新计算size和SHA256，并与`manifests/inputs.json#assemblies.fixed_1p5b`中的已验证输出一致。SHA256承担内容身份；size用于在读取4GiB payload前快速拒绝明显错误。

## 发布与恢复

```text
本地已验证三文件
  → identity check
  → GNU tar sparse deterministic archive
  → zstd single-thread compression
  → ORAS push temporary tag
  → registry digest
  → candidate JSON进入Git
  → 新CNB任务只按digest pull
  → archive/manifest/file hash验证
  → 正式manifest提升
```

tag只用于push。任何消费者必须使用`repository@sha256:...`。

## 最小接口约束

- 复用CXLMemSim已验证的双blob OCI envelope和固定ORAS image digest。
- archive使用GNU sparse格式，避免POSIX/PAX sparse把tar进程PID写入`GNUSparseFile.<pid>`并破坏可重复性，同时避免把ext4空洞扩展成无意义数据。消费环境固定GNU tar，因此不增加第二种归档格式。
- manifest必须写`provenance=observed-local-seed`和不可重建边界。
- publish不改变源文件；工作目录和归档不进入Git。
- ORAS容器运行时必须显式选择：Fedora使用Podman和独立auth file，CNB使用Docker service；禁止失败后自动切换。
- pull在解包前要求外层只有archive与manifest，archive内只有三个普通文件。
- fresh pull失败不得写正式artifact manifest。
- Kimi模型不进入seed；当前payload只用于固定1.5B迁移探针。

## 验收与停止

发布取得digest且独立CNB任务按digest恢复三文件、逐项验证后停止。本切片不运行QEMU，也不证明CNB discovery、tiny、固定1.5B或Kimi。下一切片由cxl-lab组合QEMU、Concordia、CXLMemSim与该seed执行TCG运行。
