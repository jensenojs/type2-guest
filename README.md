# CXL Type-2 Guest

本仓库保存CXL Type-2 guest的组装源码、输入身份和最终guest制品入口。它消费linux-cxl-type2提供的kernel、CXLMemSim提供的guest shim以及显式声明的rootfs输入，不复制这些上游组件的源码。

当前首个历史只保存本地已验证tiny与固定1.5B现场的文件身份和可追溯组装逻辑。opaque rootfs seed尚未发布为不可变远端制品，因此当前状态不证明CNB能够重建或启动guest。

Kimi K2.6模型由`cxl-models`提供，不进入本仓源码或guest制品。
