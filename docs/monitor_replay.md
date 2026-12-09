# 激励监视与独立复现

模型内已接入被动 SystemVerilog 监视器 `rtl/ssd_trace_monitor.sv`，默认关闭。它使用仿真文件 I/O，不是可综合硬件，不驱动或阻塞任何 DUT 信号，不需要访问客户设计的层次。AHB 仍然是模型内部接口。

## 客户如何开启

编译时把 `rtl/ssd_trace_monitor.sv` 加入模型文件列表，在实例参数上开启：

```systemverilog
ssd_sim_top #(
    .INIT_FILE("customer_config.hex"),
    .NAND_INIT_FILE("customer_nand.hex"), // 无预置模式使用空字符串 ""
    .TRACE_ENABLE(1),                    // 0：不生成文件；1：从 time 0 开始记录
    .TRACE_FILE("ssd_capture.trace"),
    .TRACE_MODEL_ID("unversioned")       // 正式交付填入本次模型发布的源码 SHA256
) model (...);
```

路径相对于仿真进程工作目录，也可以指定绝对路径。输出目录须事先存在；每个模型实例必须使用不同文件名。当前 Icarus 对含非 ASCII 字符的 HDL 字符串路径支持不可靠，建议使用 ASCII 相对路径。HEX 路径仍由客户环境决定，客户可以自行复制文件或传入其路径。

开关在 elaboration 时确定，整个运行保持开启或关闭。当前不支持中途开始记录：此前的 NAND 写入和控制器状态不在记录中，会使复现不完整。关闭时不创建记录文件；如果目录里已有旧记录，模型也不会替用户删除它。

正式发布模型时，由模型提供方运行 `python tools/repro.py --source-id` 得到源码标识，并告知客户将该值填入 `TRACE_MODEL_ID`。该标识覆盖 RTL 和独立回放顶层；打包时校验是否使用同一份源码。保留与发布版本对应的源文件。

## 记录内容与采样约定

- 初始配置 ROM 的实际 4 个字，以及整个 NAND 的实际初始内容。预置文件中的稀疏地址、短文件之后的全 1 区域都会展开，不依赖客户机器上的原始路径。
- 模型参数：通道数、每通道容量、读写延迟、AHB 基地址、是否使用 NAND 预置。
- 所有外部输入的变化时刻，包含 `clk`、`rst_n`、`init_start`、读写 valid/地址/写数据、两个响应 ready。时间单位为 ps，因此异步复位和不均匀时钟也能保留。
- 每个时钟上升沿、NBA 更新前的所有外部输出，以及从仿真开始连续累计的周期编号。复位不会清零记录编号。

输入记录保留 valid 持续时间与响应背压，而不仅仅记录握手成功的事务。AHB 和 NAND 内部行为由同一版本模型重新生成；回放产生的 VCD 仍可查看它们。

客户应在上升沿以外驱动输入，并保持到采样完成，时钟的相邻变化必须至少相隔 1 ps；不支持同一仿真时刻中的零时间脉冲。打包器会拒绝检测到的采样沿输入竞态。回放从第一个采样到低电平复位的时钟之后开始比较，避免不同仿真器 time-zero 初始化调度产生的 X 差异；后续比较保留 X/Z，不进行宽松匹配。

## 仿真结束与复现包

SystemVerilog `final` 会写入 `END`、刷新并关闭记录。`END` 表示记录正常关闭，不代表客户用例通过：正常 `$finish` 或执行了 `final` 的 `$fatal` 都可以产生可复现的记录。进程被强杀、磁盘写满等情形可能无法完成文件；缺少 `END` 的记录会被拒绝打包，不冒充完整复现包。

为兼容不同仿真器，模型只用标准 SV 文件 I/O，不调用 `$system`、Python、操作系统 mkdir/zip 或 DPI。**ZIP 由仿真结束后的导出工具生成，不由 RTL 的 `final` 调用外部程序生成。** 本项目演示入口已自动串联两步；客户不必采用我们的仿真脚本，可以选择：

1. 将 `ssd_capture.trace` 发回模型提供方，由我们用对应发布版本打包、回放。客户无需安装 Python，也无需交出其 RTL/testbench。
2. 在客户原有仿真流程结束后接一个命令，自动生成 ZIP：

```sh
python tools/repro.py ssd_capture.trace --out results/case_001
```

输出 `results/case_001/` 和 `results/case_001.zip`，输出目录必须为新路径。工具只需要 Python 3.10+ 标准库。未填写正式模型标识的试用记录，可显式添加 `--allow-unversioned`；此时 manifest 标记 `source_identity_verified=false`，不能声称验证过捕获时的源码版本。

ZIP 内容：

| 文件 | 用途 |
|---|---|
| `capture.trace` | 原始完整记录，包括初始内存快照 |
| `stimulus.txt` | 按时间间隔排列的输入和预期输出，供回放顶层读取 |
| `config.hex`、`nand_initial.hex` | 规范化的初始镜像；空白模式回放仍不启用 NAND 文件加载 |
| `rtl/*.sv`、`tests/tb_ssd_replay.sv` | 对应版本的模型和独立回放顶层 |
| `manifest.json` | 参数、信号位序、时间单位、源码标识和文件 SHA256 |
| `cycles.csv` | 可直接查看的逐拍信号记录；地址/数据用十六进制 |
| `transactions.json` | INIT、READ、WRITE 及响应握手摘要，包含时刻和周期 |
| `replay.py`、`files.f`、`replay_options.json` | 独立回放入口和可移植编译配置 |

解压到任意目录，运行 `python replay.py`（需要 Icarus Verilog 的 `iverilog`/`vvp`）。工具先验证文件校验和，然后编译、回放、逐拍比较输出；不一致时报告首次差异的周期、时间和位向量。输出 `replay.log`、`replay.vcd`。其他仿真器可以使用 `files.f`，按 manifest 配置参数，以 `tb_ssd_replay` 为顶层、包目录为工作目录运行；目前实际验证的是 Icarus 12.0。

记录包含实际 NAND 初值和写数据，包里不包含客户的设计源码。当前模式记录整个运行，文件大小随周期数增长；没有实现环形缓存、运行中检查点或中途启动监视。

## 本项目自动验证与波形

```powershell
wsl -d Ubuntu -- python3 tools/run_capture_demo.py
python tools/render_capture_waves.py
```

第一个入口自动运行、打包并解压回放以下场景；第二个入口读取真实 VCD，用本机 matplotlib 导出 6 张 PNG（两种模式各包含初始化、读写局部、全程概览）。绘图不影响仿真或打包，不要求客户安装 matplotlib。

| 模式 | 检查 |
|---|---|
| `blank` | 没有 NAND 预置；先读 20 字全 1，再通过正常接口写入 20 字并读回；复位、重新初始化后再读第 1 字 |
| `preloaded` | HEX 预置 20 字，配置只读；直接读回 20 字；复位、重新初始化后再读第 1 字；主机和媒体写次数均为 0 |
| `monitor_off` | 与 blank 相同，断言不生成记录，所有外部接口 VCD 变化与开启监视时完全一致 |

额外覆盖仲裁与请求等待、保持初始化输入、超时取消的捕获和回放，以及截断记录、校验和变化、故意篡改预期输出的负向检查。

产物保存在 `build/capture/<时间戳>/`；`build/capture/latest.txt` 指向最近一次完成的运行。两种模式的 `package.zip` 是完整复现包，`capture.vcd` 是原始波形，`images/` 是导出的图片。原有回归仍使用 `python tools/run_tests.py --waves`。
