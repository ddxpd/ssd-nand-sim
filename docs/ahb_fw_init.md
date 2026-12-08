# AHB Master 与 FW 初始化流程

## 模块边界

`fw_ahb_init` 是配置执行器，内部实例化 `config_rom`、`fw_init_controller` 和 `ahb_lite_master`。实际目标 RTL 保留自己的 AHB Slave 接口和寄存器。配置执行器发出总线事务，由目标 Slave 在写数据阶段更新寄存器。

项目现已提供完整目标实例：`ssd_sim_top` 将本模块连接到 `ssd_config_regs`、`ssd_controller` 和 `nand_storage_model`，并把 AHB 封装在内部。参见 [SSD 模型说明](ssd_sim_model.md)。

仿真启动时，ROM 的 `$readmemh` 一次性装入全部配置，不消耗时钟周期。收到 `init_start` 后，FSM 按时钟读取 ROM、校验配置，再逐笔执行 AHB 写事务。此实现复用现有的同步 ROM 读取接口。

## 默认配置序列

| ROM 字地址 | 含义 | AHB 字节地址参数 | 示例默认值 |
| --- | --- | --- | --- |
| 0 | 格式版本 | 不写目标寄存器，仅检查等于 1 | — |
| 1 | 启用通道数 | `CHANNEL_COUNT_ADDR` | `32'h4000_0000` |
| 2 | 超时值 | `TIMEOUT_ADDR` | `32'h4000_0004` |
| 3 | 功能掩码 | `FEATURE_MASK_ADDR` | `32'h4000_0008` |

地址必须 4 字节对齐，可以不连续。`MAX_CHANNELS` 默认 8；`SUPPORTED_FEATURE_MASK` 默认 `32'h0000_0003`。这两个参数也必须按目标 RTL 能力设置。

完整序列如下：

```text
等待 init_start && init_ready
  → 同步读取 ROM[0..3] 到内部配置缓存
  → 检查全部配置和寄存器地址
  → 提交通道数写命令 → 等待成功响应
  → 提交超时值写命令 → 等待成功响应
  → 提交功能掩码写命令 → 等待成功响应
  → init_done = 1
```

校验失败时不发出任何 AHB 访问。通道数要求为 `1..MAX_CHANNELS`，不允许使能 `SUPPORTED_FEATURE_MASK` 之外的功能位。超时字按原值写入，包括零；其合法范围由目标规格决定。仿真时会额外拒绝未初始化或包含 X/Z 的配置字。

HEX 中的超时值是写给目标模块的配置，**不是本 Master 的总线等待超时**。

## 启动和状态接口

所有信号处于 `clk` 时钟域。

| 信号 | 含义 |
| --- | --- |
| `rst_n` | 低有效复位；Master/FSM 异步置复位，释放应同步到 clk；ROM 响应寄存器沿用同步复位 |
| `init_start` | 在 `init_ready=1` 时拉高，在时钟上升沿接收初始化请求 |
| `init_ready` | 当前可以接收新的初始化请求 |
| `init_busy` | 正在读取、检查配置或等待总线事务完成 |
| `init_done` | 三笔写事务全部成功完成；保持到下一次接收启动或复位 |
| `init_error` | 配置检查或总线访问失败；保持到下一次接收启动或复位 |
| `error_code[2:0]` | 0：无错误；1：配置不合法；2：地址不对齐；3：AHB 访问错误 |
| `error_addr[31:0]` | 地址错误或 AHB 错误对应的寄存器地址；其余情况为 0 |

可以给 `init_start` 一个周期脉冲。若一直保持高电平，初始化只执行一次，完成后等待它拉低。再次启动前先拉低 `init_start`，等 `init_ready=1` 后再拉高。忙时的额外启动脉冲不排队。

复位不会重新加载 HEX；再次初始化会重新读取 ROM 的现有内容。修改磁盘 HEX 后，应重新启动仿真。

`init_done` 表示配置写入已完成。本项目的简化 SSD 在这之后开放数据通路，不需要额外启动寄存器或状态轮询。若复用本模块连接其他需要内部启动的目标，可在第三笔写入后扩展这些步骤。

## 接入目标 RTL

顶层只提供 Master 端信号，不生成 Slave 的地址译码信号 `HSEL`。以下为单 Master、单 Slave、统一时钟和复位的连接示意，`target_rtl` 表示用户已有的模块：

```systemverilog
fw_ahb_init #(
    .INIT_FILE("configs/customer_cfg.hex"),
    .CHANNEL_COUNT_ADDR(32'h4000_0000), // 替换为真实寄存器地址
    .TIMEOUT_ADDR      (32'h4000_0004),
    .FEATURE_MASK_ADDR (32'h4000_0008)
) u_fw (
    .clk(HCLK), .rst_n(HRESETn),
    .init_start(init_start), .init_ready(init_ready),
    .init_busy(init_busy), .init_done(init_done), .init_error(init_error),
    .error_code(error_code), .error_addr(error_addr),
    .HADDR(haddr), .HTRANS(htrans), .HWRITE(hwrite),
    .HSIZE(hsize), .HBURST(hburst), .HPROT(hprot), .HMASTLOCK(hmastlock),
    .HWDATA(hwdata), .HRDATA(hrdata), .HREADY(hready), .HRESP(hresp)
);

target_rtl u_target (
    .HCLK(HCLK), .HRESETn(HRESETn),
    .HSEL(1'b1),             // 仅适用于所有访问都送往此唯一 Slave 的直连系统
    .HADDR(haddr), .HTRANS(htrans), .HWRITE(hwrite),
    .HSIZE(hsize), .HBURST(hburst), .HPROT(hprot), .HMASTLOCK(hmastlock),
    .HWDATA(hwdata), .HRDATA(hrdata),
    .HREADY(hready),         // 若目标具有该输入，连接全局 HREADY
    .HREADYOUT(hready),      // 单 Slave 时直接反馈给 Master 和 Slave
    .HRESP(hresp)
);
```

实际端口名和可选信号按目标模块调整。多 Slave 系统需要地址译码和响应多路选择器，返回的 `HRDATA/HRESP/HREADY` 必须来自**数据阶段对应的 Slave**，不能直接用当前地址组合选择。若 CPU 仍与本模块共享目标总线，需要总线互连来管理多个 Master，不能把两个 Master 的输出直接并接。

## Master 的内部命令接口

`ahb_lite_master` 可以独立复用，支持 32 位字对齐的单次读写。当前 FW 控制器只用写功能。

| 信号 | 方向（相对 Master） | 含义 |
| --- | --- | --- |
| `cmd_valid/cmd_ready` | 输入/输出 | 同一时钟沿都为 1 时接收一条命令 |
| `cmd_write` | 输入 | 1：写；0：读 |
| `cmd_addr[31:0]` | 输入 | 字节地址，低两位必须为 0 |
| `cmd_wdata[31:0]` | 输入 | 写数据，读时忽略 |
| `rsp_valid/rsp_ready` | 输出/输入 | 响应握手；支持接收端背压 |
| `rsp_rdata[31:0]` | 输出 | 成功读操作的数据；写操作和错误响应为 0 |
| `rsp_error` | 输出 | AHB ERROR 或本地地址不对齐错误 |
| `busy` | 输出 | 正在传输或响应尚未被消费 |

生产者在 `cmd_valid=1 && cmd_ready=0` 时保持命令稳定。Master 接收后锁存命令；响应未被消费前，不接收下一条命令。响应背压期间，`rsp_valid/rsp_rdata/rsp_error` 保持稳定。

总线使用 `HTRANS=NONSEQ`、`HBURST=SINGLE`、`HSIZE=32-bit`，`HPROT` 为特权数据访问、不缓存、不缓冲，`HMASTLOCK=0`。每次仅一笔事务，不重叠下一笔地址阶段：

```text
接收命令 → ADDRESS → DATA（可等待多拍）→ RESPONSE → IDLE
              │        │
       HREADY=1 才推进  HREADY=1 时采样 HRESP/HRDATA
```

地址阶段锁定地址和控制信号；数据阶段保持写数据。数据阶段总线上的 `HTRANS=IDLE` 表示没有下一笔访问，不代表当前数据阶段已结束。两周期 ERROR 的第一拍不产生内部完成响应，等 `HREADY=1` 的最终拍再返回错误。

AHB-Lite 只提供 OKAY/ERROR；本模块不支持完整 AHB 的仲裁、RETRY/SPLIT、窄访问、突发或锁定事务。协议依据：[Arm AMBA 3 AHB-Lite IHI 0033A](https://documentation-service.arm.com/static/5f914801f86e16515cdc2a27)。

## 错误和复位边界

一笔 AHB 写入失败后停止整个初始化，已成功写入的寄存器不会自动回滚。目标模块应由自己的启动机制或外部控制保证配置阶段不运行正常业务，不能假设 `init_done` 已自动接到目标内部。

本 Master 不会在 `HREADY=0` 时强行取消事务。若需要限制总线等待，应由系统互连或超时桥产生合规的 ERROR 响应；若目标永不响应，`init_busy` 会保持为 1。复位中断传输时，应协调复位 Master、互连及相关 Slave，避免遗留未完成的数据阶段。

Master 和初始化控制器采用可综合 RTL 表达；仿真用的文件读取和存储器初值是否能落到实际硬件，仍需按器件与综合工具验证。`$readmemh` 本身不会生成读取磁盘文件的硬件。
