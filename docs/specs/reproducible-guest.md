---
status: active
---

# 可重建Type-2 guest实现合同

## 目标结构

本仓把已经通过独立fresh pull的Linux kernel与CXLMemSim guest shim、固定toolchain中的明确userland、tracked `/init`和一个tracked workload组装为两文件guest：

```text
exact kernel artifact ───────────────┐
exact cxlmemsim artifact guest shim ├─> normalized initramfs tree
fixed toolchain userland ────────────┤       -> sorted newc + gzip -n
tracked init + one workload ─────────┘       -> bzImage + initrd.cpio.gz
```

`/init`只挂载proc、sysfs和devtmpfs，打印boot与Type-2设备事实，再`exec /bin/guest-workload`。一个source commit的`guest-profile.json`只声明一个workload。更换workload需要新的source commit、profile hash、guest bytes和OCI digest；运行时没有mode选择，也不能替换initramfs文件。profile可以给这个workload声明来自已materialize上游组件的附带文件；builder只按`source/install_path`复制并收集动态依赖，不根据workload名称选择文件。

首个workload是`model-share-probe`。它按冻结接口把`kimi-model`挂载到`/mnt/models/kimi-k2.6-iq1_m`，保存`/proc/mounts`原文，回显task nonce，要求恰好六个GGUF分片并用声明的`stat`逐片打印名称和字节数，最后证明创建新文件失败。分片枚举只读取目录元数据，不读取模型内容，也不依赖最小initramfs没有创建的`/dev/fd`兼容链接；host/guest身份对应由后续运行任务比较这些事实。它不调用llama，不运行tiny、paired case或benchmark。

后续`tiny-1234` workload复用同一个builder。CUDA probe与DSO由CXLMemSim源码owner使用固定CUDA profile生成并进入正式组件制品；guest profile只从该exact artifact把这些文件安装到`/bin`与`/lib`。它还可以声明少量`source_files`：materializer从已冻结input的`artifact.source_commit`提取GGML public graph源码和llama公开头文件，builder用同一profile materialized的`libggml-cuda.so.0`、`libggml-base.so.0`和`libggml.so.0`编出guest trigger。CUDA runtime静态进入各ELF，系统动态依赖继续由builder收集。type2-guest不保存这些binary，也不从历史opaque payload抽取它们。

`kimi-same-vm-paired` workload通过只读virtiofs把`kimi-model`挂载到固定模型目录，paired结果目录继续使用独立9P共享；两个case在同一个guest boot中消费同一模型mount。它在启动导师benchmark前要求driver创建的`/dev/cxl/cache0`和`/dev/cxl/mem0`，以及声明安装的`/bin/cxl-gpu-case`。它不要求`/dev/cxl_gpu0`：当前CUDA shim按PCI vendor/device发现Type-2设备，再映射同一PCI function的`resource2`作为BAR2 command transport。当前kernel没有创建名为`cxl_gpu0`的设备节点；它的tmatmul CSR接口在硬件出现相应寄存器时注册为`cxl_tmatmul<bus><slot><function>`，也不被shim或paired supervisor消费。`/init`在workload退出后记录退出码、同步并关机，使preflight或benchmark失败都能作为本次guest的确定终态返回host。

## 输入与身份

`manifests/guest-profile.json`同时绑定：

- 输入组件控制仓与manifest commit；
- 输入OCI的repository、digest、source、profile、archive与manifest hash；
- toolchain userland绝对路径；
- tracked init和单一workload；
- 最终两文件shape。

`materialize_inputs.sh`从private sibling仓库checkout exact control commit，要求其正式artifact manifest与guest profile逐字段相同，再调用各组件自己的`pull_component.sh`。type2-guest不复制kernel或CXLMemSim的OCI解释与局部验证逻辑。

`build_guest.sh`不访问网络。它只消费materialized directories，从空tree复制userland与`ldd`给出的完整动态依赖，把guest shim安装为`/lib/libcuda.so.1`。固定toolchain没有稳定的`poweroff`路径，本仓的tracked `guest_poweroff.c`直接调用Linux power-off reboot command并安装为`/sbin/poweroff`；其编译结果和动态依赖进入initramfs文件图。全部文件mtime归零后，`write_newc.py`按规范化路径排序并分配稳定递增inode，固定uid/gid/mtime写newc，再由`gzip -n`生成initrd。直接调用GNU cpio仍会把宿主文件系统inode写入header，不能满足byte-identical，因此不作为归档producer。CNB对同一输入连续构建两次并逐字节比较两份输出与build manifest。

### GGML public graph 的构建合同

`tiny-1234`中的`C_ggml`需要一个实际调用公开GGML API的guest executable。这个需求不能由单独安装GGML DSO满足：编译时还需要与DSO匹配的公开头文件，运行时还需要将生成的ELF与动态依赖放入initrd。profile通过`source_files`声明两项由组件source commit拥有的构造输入：CXLMemSim的`ggml_flash_attn_ext_trigger.cpp`和llama-cpp的`ggml/include`。它还在`workload.files`中声明同一profile llama component的`libggml-cuda.so.0`、`libggml-base.so.0`和`libggml.so.0`。

materializer为每个source tree保存source commit、相对路径、安装路径、逐文件大小与SHA256。builder要求这些事实与profile的canonical SHA256一一对应，使用抽取出的headers和libraries编译trigger，固定RPATH为`/opt/llama/bin`，再以该library目录作为`ldd`解析上下文收集闭包。verify阶段解开initrd并要求`bin/ggml-flash-attn-ext-trigger`存在。由此得到的build manifest能沿着`executable -> source/header/library -> source commit/component artifact`反向恢复每个输入字节。

该合同只描述guest文件图怎样产生。真实L40上是否完成CUDA backend init、graph compute、synchronize和数值oracle，由cxl-lab的Type-2 tiny run verifier根据连续guest/QEMU日志签署。

build manifest保存profile component、profile hash、direct artifact materialization、workload、完整initramfs普通文件与symlink事实，以及两份输出hash。`build_guest.sh`与`verify_guest.sh`都要求这个 component 等于显式profile的 component；publisher也重复检查该等式后才写 OCI manifest。OCI repository以当前Git仓为根：正式Kimi guest使用`docker.cnb.cool/gevico.online/jensen/type2-guest`，独立tiny guest使用它的`/type2-tiny-guest`子路径。OCI manifest把该build manifest和两文件事实一起保存；archive仍只含`bzImage`与`initrd.cpio.gz`。

## 发布与失败语义

publisher生成确定性`component.tar.zst`和manifest，输出结构化`CNB_OUTPUT component-candidate`。cxl-lab的candidate工具stage后，独立fresh-pull event固定读取`type2-guest.candidate.json`；它按digest恢复、验证OCI与profile/source身份、重新解包initrd并逐项比较文件图，通过后才允许promotion。

以下任一情况直接失败：input manifest漂移、动态依赖`not found`、输出目录已存在、opaque seed被读取、init或workload不一致、两次initrd不同、archive多出文件、candidate source/profile不匹配。没有base initrd、base payload、占位payload.ext4、运行时shim替换、host/native/CPU fallback。

这组证据只能证明guest字节可重建和恢复。模型virtiofs、结果9P、只读、Type-2 tiny、Kimi correctness与TPS由cxl-lab运行任务证明。
