# 配置 ROM 与 HEX 文件格式

## 文件与模块边界

- `rtl/config_rom.sv`：配置 ROM，由 `rtl/fw_ahb_init.sv` 在内部实例化。
- `configs/customer_cfg.hex`：客户修改的初始化数据。
- `rtl/fw_init_controller.sv` 的初始化 FSM 读取 ROM 并校验配置，再经 AHB Master 写入目标 RTL 的寄存器。
- `init_done` / `init_error` 由参考模型的初始化 FSM 提供；此 ROM 不生成这两个信号。
- Master 接口、参数化寄存器地址和接线说明见 [AHB FW 初始化](ahb_fw_init.md)。

## HEX 格式（版本 1 示例）

本文件使用 SystemVerilog `$readmemh` 的十六进制文本格式，不是 Intel HEX。
本项目约定：每项 32 位，每个数据行恰好 8 个十六进制字符，不带 `0x`。
大小写均可。允许空行和 `//` 注释。必须按顺序完整提供 4 项。
本示例格式不使用 `@` 地址跳转，也不允许 X/Z；这些约束需由文件生成或校验工具保证，ROM 模块本身不检查文本格式。

| 字地址（cfg_addr） | 数据示例 | 含义 |
| --- | --- | --- |
| 0 | 00000001 | 格式版本 1 |
| 1 | 00000004 | 启用通道数 4 |
| 2 | 000003E8 | 超时值 1000，单位为约定的模型时钟周期 |
| 3 | 00000003 | 功能使能掩码，bit 0 和 bit 1 为 1 |

地址按 32 位字计数，不是字节地址。每个数值作为一个完整的 32 位字加载，不需要翻转字节。
在集成的 SSD 模型中，功能 bit 0 表示读允许，bit 1 表示写允许；超时值 0 表示关闭 NAND 响应超时。具体接口见 [SSD 模型说明](ssd_sim_model.md)。
当前初始化控制器默认允许 bit 0 和 bit 1，可通过 `SUPPORTED_FEATURE_MASK` 调整；版本字仅用于校验，不写目标寄存器。
启用通道数必须小于或等于模型实际实现的最大通道数，无法通过修改 HEX 增加硬件实例。

完整配置示例：

```text
00000001
00000004
000003E8
00000003
```

改成 8 个通道、超时 2000 周期、只使能 bit 0：

```text
00000001
00000008
000007D0
00000001
```

## ROM 读取接口

| 信号 | 方向（相对 ROM） | 说明 |
| --- | --- | --- |
| clk | 输入 | 读取时钟 |
| rst_n | 输入 | 低有效同步复位 |
| cfg_req | 输入 | 为 1 时，在上升沿采样读取请求 |
| cfg_addr[1:0] | 输入 | 字地址 0～3，与 cfg_req 一起采样 |
| cfg_rvalid | 输出 | 对应读取响应有效 |
| cfg_rdata[31:0] | 输出 | 对应 32 位配置字 |

请求在某个时钟上升沿被采样后，响应在该边沿后的周期内有效；下游同步逻辑可在下一上升沿采样。
支持每拍一个请求，无 ready 背压信号。接收端必须能够接收每个有效响应；简单初始化 FSM 可一次只发一个请求。
无新请求时 cfg_rvalid 清零，cfg_rdata 保持上次值；仅在 cfg_rvalid 为 1 时解释数据。
同步复位时清零响应寄存器，忽略请求。复位不清除或重新加载 ROM 内容。

## 实例化与运行目录

```systemverilog
config_rom #(
    .INIT_FILE("configs/customer_cfg.hex")
) u_config_rom (
    .clk        (clk),
    .rst_n      (rst_n),
    .cfg_req    (cfg_req),
    .cfg_addr   (cfg_addr),
    .cfg_rvalid (cfg_rvalid),
    .cfg_rdata  (cfg_rdata)
);
```

建议从项目根目录启动仿真；相对文件路径按仿真进程的工作目录解析，通常不是 RTL 文件所在目录。
仿真启动时 initial 执行一次。修改 HEX 后需重新启动仿真；修改运行中的文件不会自动更新 ROM。
缺失或不完整文件可能产生工具诊断和未初始化数据，应在运行前检查文件，初始化 FSM 也应校验配置。

## 仿真与综合边界

此模块是面向支持文件初始化存储器的工具的 RTL 模板。
`$readmemh` 不会生成硬件文件读取器。FPGA 存储初值能否被综合并装入配置映像，需按目标器件与工具验证。
ASIC 实现需要将 ROM 替换为常量逻辑、ROM 宏或真实硬件配置加载源，保持相同读取接口。
若要求运行中由客户 RTL 修改配置，应改为配置 RAM / 寄存器并提供写接口。

参考：AMD Vivado UG901，外部数据文件指定存储器初值：
https://docs.amd.com/r/2026.1-English/ug901-vivado-synthesis/Specifying-RAM-Initial-Contents-in-an-External-Data-File
