# CXL Type-2 Guest

本仓库保存CXL Type-2 guest的组装源码、输入身份和最终guest制品入口。它消费linux-cxl-type2提供的kernel、CXLMemSim提供的guest shim以及显式声明的rootfs输入，不复制这些上游组件的源码。

当前可重建入口从正式kernel、正式guest shim、固定toolchain userland、tracked init和一个tracked workload生成`bzImage`与`initrd.cpio.gz`。首个workload只验证Kimi只读9P共享接口；tiny与paired Kimi使用相同builder形成各自不可变guest digest。

历史fixed-1.5B opaque seed仍作为迁移oracle保留，不进入新guest的构建输入。

Kimi K2.6模型由`cxl-models`提供，不进入本仓源码或guest制品。
