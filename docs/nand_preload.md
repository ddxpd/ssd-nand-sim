# NAND 初始数据预置

只需要读取已有数据时，可以在仿真启动时加载 NAND 数据映像，不必先通过主机写接口写入。

在实例化完整模型时指定两个独立文件：

```systemverilog
ssd_sim_top #(
    .INIT_FILE("configs/customer_readonly.hex"),
    .NAND_INIT_FILE("configs/nand_data.hex")
) u_ssd (
    // 按 docs/ssd_sim_model.md 连接时钟、复位、初始化和读写端口。
);
```

`INIT_FILE` 是四字 FW 配置；`NAND_INIT_FILE` 是媒体数据，两者用途不同。只读配置的功能掩码为 `00000001`：允许读、禁止普通写；NAND 预置不受这个掩码影响。

`NAND_INIT_FILE` 在顶层和 NAND 模块中都默认设为空字符串，保持原先的全 1 初值。只有显式指定文件才会加载，原有客户配置和测试场景不变。

## 数据文件格式

使用 `$readmemh` 十六进制文本，连续排列 32 位字，每行 8 个十六进制字符，不带 `0x`。允许空行和 `//` 注释；使用完整已知数据，不使用 X/Z 或地址跳转。数据项数不要超过 `MAX_CHANNELS × WORDS_PER_CHANNEL`。

示例 `configs/nand_data.hex`：

| 外部字节地址 | 数据 |
| --- | --- |
| 0 | `12345678` |
| 4 | `89ABCDEF` |
| 8 | `00000000` |
| 12 | `FFFFFFFF` |

先将全部存储数组填成 `FFFFFFFF`，再加载文件覆盖从第一个字开始的区域。因此示例中地址 16 及以后的未覆盖区域仍为全 1。部分映像在 Icarus Verilog 中会产生“Not enough words”提示，这是预期的，剩余数组初值不会改变。文件语法诊断由仿真器的 `$readmemh` 提供。

相对路径相对于仿真进程的工作目录；本项目脚本固定从项目根目录运行。指定文件无法打开时，立即 `$fatal` 结束仿真，避免把不存在的映像误当成有效数据。

## 时序和保留行为

- 时间 0 的 `initial` 一次性加载数据，不产生 AHB 或 NAND 写命令，不消耗时钟周期。这是仿真预置，不是可连接真实 NAND 芯片的加载电路。
- 仍需完成 `init_start/init_ready` 握手并等待 `init_done`，之后才能通过读接口读取数据。
- 普通复位与 FW 重新初始化不会重新加载文件。可写场景中被修改过的数据同样保留，不会恢复为 HEX 初值。
- 修改磁盘文件不会改变正在运行的存储数组；重新启动仿真才会重新加载。
- 可访问容量仍由通道数寄存器限制，预置更大映像不会绕过地址范围检查。

## 自检与波形

```powershell
wsl -d Ubuntu -- python3 tools/run_tests.py --waves
wsl -d Ubuntu -- gtkwave -r tools/gtkwaverc -f build/sim/NAND_preload_read-only_without_host_writes.vcd
```

此波形使用 `tb_nand_preload` 层次，不加载原来针对 `tb_ssd_sim_top` 的信号预设。可在 GTKWave 中添加 `init_*`、`rd_*`、`wr_*` 和 `dut.nand_cmd_*` 信号。

新增三项场景：只读配置先直接读回预置内容，再验证普通写被拒绝；可写配置验证覆盖数据跨复位和重新初始化保留；缺失文件验证仿真立即失败。原有 32 项回归仍保留，共 35 项检查。

## 20 字纯读波形

数据文件为 `configs/nand_read20.hex`，包含 20 个 32 位字，对应外部字节地址 `0x00` 到 `0x4C`。`tests/tb_nand_read20.sv` 在初始化后只发送 20 次读取，主机 wr_valid 恒为 0，并断言 NAND 命令也全部为读。初始化 AHB 寄存器配置写仍正常执行。

```powershell
wsl -d Ubuntu -- python3 tools/run_tests.py --read-only-20 --waves
wsl -d Ubuntu -- gtkwave -r tools/gtkwaverc -f build/sim/NAND_read_only_20.vcd -a tools/nand_read20.gtkw
```

预设中的 `expected_data` 与 `rd_data` 可直接对照，在 `rd_rsp_valid` 有效时比较。独立运行此场景会把本次结果写入 `build/sim/results.log`。