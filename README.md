# SSD 控制器与 NAND 仿真模型

本项目提供完整的 SystemVerilog 仿真模型：FW 初始化状态机通过内部 AHB 配置 SSD 控制器，控制器接受独立的外部读写请求，并访问带延迟的 NAND 存储模型。入口为 `rtl/ssd_sim_top.sv`。

```text
外部 HEX → 配置 ROM → FW 初始化状态机 → 内部 AHB → SSD 配置寄存器
                                                     │
独立写请求/写响应 ─┐                                    ▼
                  ├──────────────────────────→ SSD 控制器 ⇄ NAND 存储模型
独立读请求/读响应 ─┘
```

- `rtl/ssd_sim_top.sv`：完整顶层；对外提供读写握手、初始化和配置观察信号，AHB 完全内置。
- `rtl/ssd_config_regs.sv`：真实 AHB Slave 配置寄存器及只读状态/容量寄存器。
- `rtl/ssd_controller.sv`：读写仲裁、权限和地址检查、响应背压与超时处理。
- `rtl/nand_storage_model.sv`：可覆盖写的 32 位存储数组，模拟读写延迟；复位保留已提交数据。
- `rtl/fw_ahb_init.sv`：集成顶层，实例化 ROM、初始化控制器和 Master。
- `rtl/fw_init_controller.sv`：读取并校验配置，然后按顺序发起三笔 AHB 写事务。
- `rtl/ahb_lite_master.sv`：独立的 32 位 AHB-Lite 单次读写 Master，支持等待、错误响应及内部响应背压。
- `rtl/config_rom.sv`、`configs/customer_cfg.hex`：四字配置 ROM 和示例数据。

默认把通道数、超时值、功能掩码分别写到 `0x40000000`、`0x40000004`、`0x40000008`。在 SSD 顶层中这些地址已经对应真实寄存器，可通过 `REG_BASE_ADDR` 整体调整。版本号只用于校验，不写入目标寄存器。

默认配置启用 4 个通道，每通道 256 个 32 位字，可访问 4 KiB。功能掩码 bit 0 允许读，bit 1 允许写。先握手 `init_start/init_ready`，等 `init_done`，再通过 `wr_valid/wr_ready` 或 `rd_valid/rd_ready` 提交单字访问。读写地址从 0 开始，使用 4 字节对齐的字节地址。

接口、寄存器表和时序说明见 [SSD 模型说明](docs/ssd_sim_model.md)。原有可独立复用的 [AHB 初始化模块](docs/ahb_fw_init.md) 和 [HEX 格式](docs/hex_format.md) 保留。

## 运行自检

需要 Python 3 和 Icarus Verilog（`iverilog`、`vvp`）。从项目根目录运行：

```sh
python tools/run_tests.py
```

当前 Windows 环境已在 WSL Ubuntu 安装 Icarus Verilog，可从项目根目录运行：

```powershell
wsl -d Ubuntu -- python3 tools/run_tests.py
```

脚本自动编译并运行 36 项自检，产物及日志保存在 `build/sim/`。覆盖原有 Master/FW、实际寄存器接口，以及完整 SSD 的写后读回、读写仲裁、背压、初始化互斥、功能开关、容量边界、超时与复位保留。NAND 暂不包含物理引脚协议、擦除、FTL、ECC 或磨损管理。

## 查看波形

在项目根目录的 PowerShell 中运行以下命令，重新仿真并为每个场景保存 VCD 波形：

```powershell
wsl -d Ubuntu -- python3 tools/run_tests.py --waves
```

打开完整 SSD 场景，预设包含初始化、配置寄存器、读写请求/响应、内部 AHB 和 NAND 信号：

```powershell
wsl -d Ubuntu -- gtkwave -r tools/gtkwaverc -f build/sim/SSD_full_initialization_write_read_reset_and_arbitration.vcd -a tools/ssd_sim.gtkw
```

也可以打开原有带 5 个等待周期的初始化场景：

```powershell
wsl -d Ubuntu -- gtkwave -r tools/gtkwaverc -f build/sim/initialization_with_5_waits_and_restart.vcd -a tools/fw_init.gtkw
```

点击 Zoom Fit 查看完整时间范围，再框选或放大一笔事务。第一次初始化将依次向 `40000000`、`40000004`、`40000008` 写入 `00000004`、`000003e8`、`00000003`，之后 `init_done` 置位。测试还会再主动启动一次初始化，因此可以看到两组写入。

`HREADY && HTRANS[1]` 表示地址阶段被接收；对应写数据在之后的数据阶段完成。观察等待期间的 `HREADY`、`HWDATA` 和完成状态，注意不要把同拍的地址和写数据直接配对。

其他场景波形位于 `build/sim/*.vcd`；独立 Master 的读写、等待、错误、背压和复位测试波形为 `master_protocol_and_read_write_regression.vcd`。默认不加 `--waves` 时不导出波形。

## NAND 数据预置（客户只读场景）

将顶层参数 `NAND_INIT_FILE` 设为 `"configs/nand_data.hex"`，并将 `INIT_FILE` 设为 `"configs/customer_readonly.hex"`。仿真启动时直接预置媒体数据，客户等待 `init_done` 后即可读回，不需要先发写请求。普通复位和 FW 重新初始化不会重新加载数据。

示例、时序与波形命令见 [NAND 预置说明](docs/nand_preload.md)。加入预置和 20 字纯读场景后共 36 项回归；`NAND_INIT_FILE` 默认空字符串，保留原有全 1 初值行为。

## 激励监视与复现包

顶层新增默认关闭的 `TRACE_ENABLE`、`TRACE_FILE` 和 `TRACE_MODEL_ID` 参数。开启后记录外部激励、初始 HEX 内容和逐拍输出；导出工具生成包含模型源码、初始镜像、激励和独立回放入口的 ZIP，无需客户 RTL。

详见 [监视与复现说明](docs/monitor_replay.md)。运行 `wsl -d Ubuntu -- python3 tools/run_capture_demo.py` 自动验证空白 NAND 与 HEX 预置两种模式并生成复现包；运行 `python tools/render_capture_waves.py` 从真实 VCD 导出波形图片。

已经生成的两种模式复现包、原始 VCD、6 张波形图片及验证日志，可直接在 [监视器仿真结果](examples/monitor_capture/README.md) 查看和下载。
