# 固定1.5B guest seed制品证据

## 证据链

本地最终Type-2 pass留下的`bzImage`、`initrd.cpio.gz`和`payload.ext4`先按`manifests/inputs.json`重新校验size与SHA256，再由source commit `578e662cca0ab8407e7cc8efb90d402187ccd6ed`中的发布入口打包。GNU tar使用固定GNU sparse格式；同一输入的两次归档字节一致后才上传。

发布结果：

```text
repository=docker.cnb.cool/gevico.online/jensen/type2-guest
digest=sha256:832c6e2f59ca9033d7d71414cb9862205085c7265d00809a51cf6e8d347796ba
archive_sha256=78d2337ea691073439b6467e44e4143b74be5b559bf8bf369b510e2509b1fada
manifest_sha256=c5392f611bef0b1f7a64c72a0bd93c6ad5155a019a5659ac952b03d9ec233f88
```

独立CNB任务[`cnb-av8-1jtb3saio`](https://cnb.cool/gevico.online/jensen/type2-guest/-/build/logs/cnb-av8-1jtb3saio)以2 CPU、4 GiB只按上述digest拉取。它验证OCI外层文件、归档与manifest hash、归档文件集合、安全解包，以及三个恢复文件的size和SHA256，输出`seed_fresh_pull=pass`。

第一次发布未上传任何内容：POSIX/PAX sparse归档把进程PID写入内部`GNUSparseFile.<pid>`名称，导致两次归档不同。发布入口随后固定为GNU tar `--format=gnu --sparse`。该选择只服务受控GNU tar消费端，不建立第二套兼容格式。

## 证明边界

该制品是`observed-local-seed`。它证明本地最终pass使用的三个guest文件可以从新CNB任务按digest恢复。它没有证明这些文件可由当前源码重建，也没有证明CNB TCG、固定1.5B或Kimi运行成功。
