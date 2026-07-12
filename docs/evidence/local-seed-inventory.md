# 本地Type-2 guest seed清点

## tiny replay seed

cxl-lab commit `23f4123`保存四个Git LFS指针；当前对象只在本地历史中确认存在：

| 文件 | 大小 | SHA256 |
| --- | ---: | --- |
| `bzImage` | 16539840 | `f0ef6e3ef98eb068d88fefe20d1399c26c93917417a08ddcf914b60472c400ee` |
| `kernel.config` | 293395 | `4125e9d9f00bbd4244b6dfef0801bc841b9b880b5fb47544cfa8eaa365d132ea` |
| `initrd.cpio.gz` | 10762098 | `d50e9baca2e0dcf8e568d0a5087ea879a2b02fcb5a8bcfbab94e3e2077f2bdc8` |
| `payload.ext4` | 4294967296 | `087cbe2801fee533739ea262aeaa3891cad39bba60747aadd8a7af77e783c9b1` |

这组文件证明本地tiny replay输入身份，不证明远端LFS恢复、源码重建或固定1.5B。

## 固定1.5B assembly

最终本地run位于`CXLMemSim/build/type2-model-smoke-20260712-handoff-final-512m-1p5b/`。组装链为：

```text
kernel f0ef6e3e...
base initrd 03a54276... + tracked /init 7b7643c2...
base payload 7fd1ac5f... + guest shim e7cf959a...
  → initrd ed07fe24...
  → payload 48fa90ab...
```

guest与同参数host stdout SHA256均为`56cfd9602072faffe70bd22b9815462792654b948233662a920dd4851a2228c1`。该run证明本地固定输入下的Type-2 compute correctness。base initrd和base payload缺少可从当前源码推出的完整recipe，必须作为opaque seed迁移，不能描述为源码可重建。

## 下一边界

先把opaque seed发布为独立、不可变、可fresh pull的输入；再由本仓build入口消费linux kernel artifact和CXLMemSim shim artifact，发布最终guest artifact。随后cxl-lab才能在全新CNB workspace按digest组合并运行discovery、tiny和固定1.5B。
