# SSD 控制器 + NAND 仿真模型

## 结构和范围

`ssd_sim_top` 将 ROM、FW 初始化状态机和 AHB Master，与真实配置寄存器、SSD 控制器及 NAND 存储数组连接起来。AHB 仅用于内部配置，不出现在顶层端口上。

```mermaid
flowchart LR
    HEX[customer_cfg.hex] --> ROM[配置 ROM]
    ROM --> FW[FW 初始化 FSM]
    FW --> MASTER[AHB Master]
    MASTER -->|内部 AHB-Lite| REGS[SSD 配置寄存器]
    REGS --> CTRL[SSD 控制器]
    WRITE[独立写请求 / 写响应] <--> CTRL
    READ[独立读请求 / 读响应] <--> CTRL
    CTRL <--> NAND[NAND 存储数组与延迟状态机]
```

每次读写一个 32 位字。读写端口独立，内部每次只处理一笔请求，响应尚未被接收时不处理下一笔。两个端口同时请求时采用轮转仲裁；复位后第一次冲突优先写，之后优先处理上次未获选的方向。

NAND 是可直接覆盖写的功能模型：初始数据全部为 `32'hffff_ffff`，读写具有时钟延迟。暂不模拟 NAND 引脚协议、只允许 1→0 的编程规则、块擦除、页、FTL、ECC、坏块或磨损；可以在已有数据上直接写任意新值。本模型用于验证 FW 配置及读写控制流程。

## 顶层参数

| 参数 | 默认值 | 含义 |
| --- | --- | --- |
| `INIT_FILE` | `configs/customer_cfg.hex` | 四字配置文件 |
| `REG_BASE_ADDR` | `32'h4000_0000` | 内部 AHB 寄存器基地址，要求字对齐 |
| `MAX_CHANNELS` | 8 | 最大物理通道数 |
| `WORDS_PER_CHANNEL` | 256 | 每通道容量，单位为 32 位字 |
| `NAND_READ_LATENCY` | 2 | NAND 接收命令后生成读响应的周期数，至少 1 |
| `NAND_WRITE_LATENCY` | 5 | NAND 接收命令后提交写入并生成响应的周期数，至少 1 |

最大物理容量为 `MAX_CHANNELS × WORDS_PER_CHANNEL × 4` 字节，默认 8 KiB。启用 4 个通道时可访问前 4 KiB。通道按连续地址区间排列，每通道占 `WORDS_PER_CHANNEL × 4` 字节；本版各通道共享一个串行执行器，不实现通道并行。

## 初始化与状态端口

所有接口使用同一个 `clk`。`rst_n` 低有效，释放应同步到时钟；复位需覆盖时钟沿以复位原有同步 ROM 响应寄存器。

| 端口 | 方向 | 含义 |
| --- | --- | --- |
| `init_start` | 输入 | 与 init_ready 同时为 1 时在上升沿接收初始化请求 |
| `init_ready` | 输出 | 可以接收新的初始化请求 |
| `init_busy` | 输出 | 正在读取配置、校验或执行 AHB 写入 |
| `init_done` | 输出 | 配置已写入真实寄存器，保持到重新初始化或复位 |
| `init_error` | 输出 | 初始化失败，保持到重新初始化或复位 |
| `init_error_code[2:0]` | 输出 | 0 无错误；1 配置非法；2 地址不对齐；3 AHB 错误 |
| `init_error_addr[31:0]` | 输出 | 地址错误或 AHB 错误对应的地址 |
| `device_ready` | 输出 | 配置完成，数据通路已启用；不等同于当前有空闲请求槽 |
| `io_busy` | 输出 | 正在执行数据操作或等待主机接收响应 |
| `cfg_channel_count[31:0]` | 输出 | 实际通道数寄存器 |
| `cfg_timeout_cycles[31:0]` | 输出 | 实际超时寄存器 |
| `cfg_feature_mask[31:0]` | 输出 | 实际功能掩码寄存器 |

在 `init_ready=1` 时给 `init_start` 一个周期的请求，等待 `init_done` 或 `init_error`。初始化前和初始化期间，数据请求 ready 为 0。

`init_start` 持续为高只触发一次，期间发生数据读写也不会重复初始化。再次初始化前须让 `init_start` 至少在一个上升沿为低，再等待 `init_ready`。数据操作或未消费的响应会令 `init_ready=0`；此时可保持请求直到握手，未握手的短脉冲不会排队。

初始化与新的数据请求同拍到达时，初始化优先。重新初始化不清除 NAND 数据。

## 独立写接口

| 端口 | 方向 | 含义 |
| --- | --- | --- |
| `wr_valid` | 输入 | 写请求有效 |
| `wr_ready` | 输出 | 可以接收此写请求 |
| `wr_addr[31:0]` | 输入 | 从 0 开始的字节地址，低两位必须为 0 |
| `wr_data[31:0]` | 输入 | 完整的 32 位写数据 |
| `wr_rsp_valid` | 输出 | 写响应有效，成功表示数据已提交到 NAND |
| `wr_rsp_ready` | 输入 | 主机可以接收写响应 |
| `wr_error[2:0]` | 输出 | 响应错误码，0 表示成功 |

在 `wr_valid && wr_ready` 的上升沿锁存请求。请求等待期间保持地址和数据稳定；握手后可以撤销请求并改变输入。响应保持到 `wr_rsp_valid && wr_rsp_ready` 的上升沿；不需要背压时可把 `wr_rsp_ready` 接 1。

## 独立读接口

| 端口 | 方向 | 含义 |
| --- | --- | --- |
| `rd_valid` | 输入 | 读请求有效 |
| `rd_ready` | 输出 | 可以接收此读请求 |
| `rd_addr[31:0]` | 输入 | 字节地址，低两位必须为 0 |
| `rd_rsp_valid` | 输出 | 读响应有效 |
| `rd_rsp_ready` | 输入 | 主机可以接收读响应 |
| `rd_data[31:0]` | 输出 | 读取的数据；出错时为 0 |
| `rd_error[2:0]` | 输出 | 响应错误码 |

请求和响应采用与写接口相同的 valid-ready 握手。数据和错误码只在对应响应有效时解释。接口独立表示可只连接读或写方向，不表示两笔操作能同时在 NAND 中执行。

| 数据响应错误码 | 含义 |
| --- | --- |
| 0 | 成功 |
| 1 | 此方向被功能掩码禁用 |
| 2 | 地址未按 4 字节对齐 |
| 3 | 地址超出已启用通道容量 |
| 4 | NAND 响应超时，操作已取消 |
| 5 | NAND 后端错误 |

禁用的方向仍可握手接收请求，并返回错误码 1；不会无限等待。检查顺序为功能允许、地址对齐、容量范围，然后才访问 NAND。未初始化时保持 ready=0，不接受请求。

## 实际 AHB 寄存器

AHB 为 32 位字访问，偏移相对于 `REG_BASE_ADDR`：

| 偏移 | 属性 | 名称 | 定义 |
| --- | --- | --- | --- |
| `0x00` | RW | CHANNEL_COUNT | 启用通道数，1..MAX_CHANNELS |
| `0x04` | RW | TIMEOUT_CYCLES | NAND 响应超时周期数，0 表示关闭超时 |
| `0x08` | RW | FEATURE_MASK | bit 0 读允许；bit 1 写允许；其余位必须为 0 |
| `0x0C` | RO | STATUS | bit 0 init_done；bit 1 io_busy；bit 2 init_busy；bit 3 init_error |
| `0x10` | RO | CAPACITY_BYTES | 当前可访问容量，单位字节 |
| `0x14` | RO | DEVICE_ID | `0x53534431`，ASCII “SSD1” |

三个配置寄存器复位值均为 0。FW 校验四字 HEX 的版本后，依次写入通道数、超时和功能掩码，最后一笔成功响应后置 `init_done`。

寄存器模块在 AHB 数据阶段完成写入，支持相邻事务地址/数据阶段重叠。非法地址、非字访问、非对齐访问、只读寄存器写入、非法参数或数据操作忙时的配置写入，返回两周期 ERROR，不更新寄存器。时序依据：[Arm AHB-Lite 规范](https://documentation-service.arm.com/static/5f914801f86e16515cdc2a27)。

内部 AHB 地址与外部数据地址是两个地址空间。外部地址 0 对应 NAND 第一个字，不会修改内部 `0x40000000` 的配置寄存器。

## 超时和数据保留

超时从 NAND 命令握手后的第一个周期开始计数，直到控制器采样到响应。媒体延迟为 L 时，成功路径需要至少 L+1 个等待周期，因此非零阈值应大于 L。默认读延迟 2、写延迟 5，阈值 6 可以完成两者；阈值 5 会取消写操作。已经有效的响应优先于同拍超时判断。

超时通过 NAND 自定义接口的 `abort_op` 取消操作；取消与写提交同拍时取消优先，防止超时后数据仍被写入。这是本地媒体协议，与 AHB 无关；AHB Master 仍按原协议等待总线响应。

已提交数据在复位和重新初始化后保留。复位会丢弃正在处理的请求和未消费的响应；如果 NAND 已提交，数据不会因响应被丢弃而回滚。重新启动整个仿真才重新填充全 1。

## 仿真与波形

```powershell
wsl -d Ubuntu -- python3 tools/run_tests.py --waves
wsl -d Ubuntu -- gtkwave -r tools/gtkwaverc -f build/sim/SSD_full_initialization_write_read_reset_and_arbitration.vcd -a tools/ssd_sim.gtkw
```

完整测试为 `tests/tb_ssd_sim_top.sv`，通过公开接口启动初始化、写入、读回、处理背压和复位。内部信号只用于监视配置顺序及检查失败写未提交。`tests/tb_ssd_config_regs.sv` 单独验证真实寄存器的读写、流水配对和错误响应。

观察顺序：初始化握手 → 内部三笔 AHB 写入 → `cfg_*` 更新 → `init_done` → 外部读写请求 → NAND 忙与响应 → 外部响应。36 项测试记录保存在 `build/sim/results.log`。

## 可选 NAND 数据映像

顶层新增参数 `NAND_INIT_FILE`（默认空字符串）。指定后在仿真时间 0 加载 NAND 初始数据；不改变 AHB 初始化流程或外部端口，复位和重新初始化均不重新加载。详细格式、只读配置和波形查看见 [NAND 数据预置](nand_preload.md)。未指定时保持本说明中的全 1 上电初值行为。加入预置测试后，完整回归共 36 项。