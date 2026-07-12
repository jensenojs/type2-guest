# Type-2 guest源码迁移

## 初始源码证据

- CNB仓：`https://cnb.cool/gevico.online/jensen/type2-guest`
- GitHub公开镜像：`https://github.com/jensenojs/type2-guest`
- 初始source commit：`6ea8e877533a1c09da265a9f5719337bf83c7d5b`
- 初始ref map SHA256：`a8e0ade78136eea454fc72fe3e6737b901bf70c473135c8b68dd1d4129fb6300`
- CNB exact source probe：[`cnb-288-1jtb1avlt`](https://cnb.cool/gevico.online/jensen/type2-guest/-/build/logs/cnb-288-1jtb1avlt)

CNB和GitHub的`main`均指向初始source commit。双端fresh mirrors非shallow，ref map逐字节一致，`git fsck --full`通过。CNB任务关闭了submodule与LFS恢复，只验证仓库源码、manifest、Bash入口和clean checkout。

## 输入来源

本仓没有从本地build目录生成新的历史事实。`manifests/inputs.json`只收录：cxl-lab commit `23f4123`中的tiny LFS指针身份、最终本地固定1.5B run保存的assembly manifest，以及后来承载对应代码变化的组件commits。opaque initrd和payload明确标记为不可从当前源码重建。

## 切换条件

包含本文件的source commit同时进入CNB和GitHub后，cxl-lab必须在`refs/heads/fixed-1p5b-control`的单个commit中加入本仓CNB URL与exact commit。该控制commit生效前，本仓是candidate；生效后CNB是primary，GitHub是同SHA公开镜像。

## 证明范围

源码迁移不证明opaque seed已经上传、guest OCI已经发布、CNB能够启动QEMU、tiny返回`1234`、固定1.5B输出对齐、Kimi correctness或tps。
