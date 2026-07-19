# CXL Type-2 Guest

本仓把已声明的kernel、guest CUDA shim、rootfs用户态与一个workload组装成可恢复的Type-2 guest制品。它提供`bzImage`、`initrd.cpio.gz`和逐文件manifest，供`cxl-lab`的QEMU run使用。

## 全链路位置

```text
linux-cxl-type2 kernel + CXLMemSim guest shim + rootfs inputs
                         |
                         v
                 type2-guest builder
                         |
                         v
             bzImage + initrd + manifest
                         |
                         v
        QEMU cxl-type2 -> Concordia / NVIDIA L40
                         ^
             cxl-models provides a task-scoped readonly virtiofs model view
```

Kimi模型由`cxl-models`恢复为task级普通文件视图，再以只读virtiofs提供给paired guest。9P服务于paired result与历史的独立共享probe；它不定义正式Kimi模型供给路径。

`manifests/guest-profile.json`定义可重建guest的输入，`scripts/AGENTS.md`说明组装、验证和恢复入口，`docs/evidence/`记录真实build与run。历史fixed-1.5B opaque seed保留为迁移oracle；它与可重建guest使用不同输入合同。
