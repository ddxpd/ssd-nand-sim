# 监视器仿真与复现包示例

本目录保存 2026-12-09 完成的真实仿真结果，包含原始 VCD、波形图片、完整复现 ZIP 和验证日志。运行来源为 `build/capture/20261209_013647_633139/`；这里的文件可直接从 GitHub 下载。

| 场景 | 数据行为 | 复现包 | 原始波形 | 回放结果 |
|---|---|---|---|---|
| 无 NAND 预置 | 先读 20 字全 1，通过正常接口写入 20 字并读回，复位后再次确认数据保留 | [blank/package.zip](blank/package.zip) | [capture.vcd](blank/capture.vcd) | [702 拍比较通过](blank/replay_check.log) |
| HEX 预置 NAND | 直接读回 20 字，复位后再次读回；主机和媒体写次数均为 0 | [preloaded/package.zip](preloaded/package.zip) | [capture.vcd](preloaded/capture.vcd) | [262 拍比较通过](preloaded/replay_check.log) |

ZIP 内含模型源码、初始配置及 NAND 镜像、激励记录、参数、校验和与回放入口。解压后，在安装 Python 3.10+ 和 Icarus Verilog 的环境运行：

```sh
python replay.py
```

不需要客户 RTL 或客户 testbench。回放从首次采样复位之后比较所有输出位；包内 `README.txt` 说明信号位序、文件用途和其他仿真器的接入方式。

## 波形图片

以下图片从本目录对应的真实 VCD 导出，横轴单位为 ns，总线数值为十六进制。

### 无预置：正常接口写入 NAND

![无预置模式的接口写入和响应背压](images/blank_io.png)

[初始化 AHB 配置](images/blank_init.png) · [全程波形](images/blank_overview.png)

### 有预置：直接读取 HEX 内容

![预置模式直接读回 HEX 数据](images/preloaded_io.png)

[初始化 AHB 配置](images/preloaded_init.png) · [全程波形](images/preloaded_overview.png)

## 验证记录

- [结果摘要](summary.json)：两种模式独立解压回放通过；关闭监视时不生成记录，所有外部接口 VCD 变化与开启时一致。
- [原有 36 项回归日志](regression.log)：全部通过。
- 额外场景的完整复现包：[仲裁与请求等待](stress/arbitration/package.zip)、[保持初始化请求](stress/held_init/package.zip)、[超时取消](stress/timeout/package.zip)。各目录附仿真及回放日志。
- 两种模式的 `mismatch_check.log` 是故意篡改预期输出后的负向检查，应出现 `REPLAY mismatch`；它不代表正常场景失败。截断记录和校验和变化也已验证会被拒绝。

源码标识为 `1456eeb4544262227d2118aee8dbcce06c528288fcb707a1536a5b79934fc8fd`。ZIP 的 manifest 标记源码标识核验成功，打包文件均带 SHA256。

重新生成结果的方法与客户接入方式见 [监视与复现说明](../../docs/monitor_replay.md)。本目录为交付快照；重新运行脚本产生的新结果仍保存于 `build/capture/`。
