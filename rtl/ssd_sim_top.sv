`timescale 1ns/1ps
// Complete model: FW/ROM -> internal AHB -> SSD registers -> controller -> NAND.
// The host sees only independent read/write ports and initialization/status.
module ssd_sim_top #(
    parameter INIT_FILE = "configs/customer_cfg.hex",
    parameter logic [31:0] REG_BASE_ADDR = 32'h4000_0000,
    parameter integer MAX_CHANNELS = 8,
    parameter integer WORDS_PER_CHANNEL = 256,
    parameter integer NAND_READ_LATENCY = 2,
    parameter integer NAND_WRITE_LATENCY = 5,
    parameter NAND_INIT_FILE = "",
    parameter bit TRACE_ENABLE = 0,
    parameter TRACE_FILE = "ssd_capture.trace",
    parameter TRACE_MODEL_ID = "unversioned"
) (
    input logic clk, rst_n,
    input logic init_start,
    output logic init_ready, init_busy, init_done, init_error,
    output logic [2:0] init_error_code,
    output logic [31:0] init_error_addr,
    output logic device_ready, io_busy,
    output logic [31:0] cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask,

    input logic wr_valid,
    output logic wr_ready,
    input logic [31:0] wr_addr, wr_data,
    output logic wr_rsp_valid,
    input logic wr_rsp_ready,
    output logic [2:0] wr_error,
    input logic rd_valid,
    output logic rd_ready,
    input logic [31:0] rd_addr,
    output logic rd_rsp_valid,
    input logic rd_rsp_ready,
    output logic [31:0] rd_data,
    output logic [2:0] rd_error
);
    logic fw_start, fw_ready, start_armed;
    logic [31:0] haddr, hwdata, hrdata;
    logic [1:0] htrans;
    logic hwrite, hready, hresp;
    logic [2:0] hsize;
    logic nand_cmd_valid, nand_cmd_ready, nand_cmd_write, nand_abort;
    logic [31:0] nand_cmd_word_addr, nand_cmd_wdata, nand_rsp_rdata;
    logic nand_rsp_valid, nand_rsp_ready, nand_rsp_error;

    // synthesis translate_off
    generate if (TRACE_ENABLE) begin : g_trace
        ssd_trace_monitor #(
            .TRACE_FILE(TRACE_FILE), .MODEL_ID(TRACE_MODEL_ID),
            .MAX_CHANNELS(MAX_CHANNELS), .WORDS_PER_CHANNEL(WORDS_PER_CHANNEL),
            .READ_LATENCY(NAND_READ_LATENCY), .WRITE_LATENCY(NAND_WRITE_LATENCY),
            .BASE_ADDR(REG_BASE_ADDR), .PRELOADED(NAND_INIT_FILE != "")
        ) u_monitor (
            .clk(clk),
            .stimulus({clk, rst_n, init_start, wr_valid, wr_addr, wr_data,
                       wr_rsp_ready, rd_valid, rd_addr, rd_rsp_ready}),
            .observed({init_ready, init_busy, init_done, init_error,
                       init_error_code, init_error_addr, device_ready, io_busy,
                       cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask,
                       wr_ready, wr_rsp_valid, wr_error, rd_ready, rd_rsp_valid,
                       rd_data, rd_error}),
            .config_words(u_fw.u_rom.mem), .nand_words(u_nand.storage)
        );
    end endgenerate
    // synthesis translate_on

    initial begin
        if (MAX_CHANNELS < 1 || WORDS_PER_CHANNEL < 1 ||
            REG_BASE_ADDR[1:0] != 0 || REG_BASE_ADDR > 32'hffff_ffe8)
            $fatal(1, "Invalid SSD parameters");
    end

    // Reconfiguration may start only when all host responses are consumed.
    // Initialization wins if a new host request arrives on the same edge.
    // Remember the external level separately: masking start with io_busy alone
    // would falsely release a held start and retrigger after a host operation.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            start_armed <= 1;
        else if (!init_start)
            start_armed <= 1;
        else if (init_start && init_ready)
            start_armed <= 0;
    end
    assign init_ready = fw_ready && !io_busy && start_armed;
    assign fw_start = init_start && init_ready;
    assign device_ready = rst_n && init_done && !init_busy && !init_error &&
                          !(init_start && init_ready);

    fw_ahb_init #(
        .INIT_FILE(INIT_FILE), .MAX_CHANNELS(MAX_CHANNELS),
        .CHANNEL_COUNT_ADDR(REG_BASE_ADDR),
        .TIMEOUT_ADDR(REG_BASE_ADDR + 32'h04),
        .FEATURE_MASK_ADDR(REG_BASE_ADDR + 32'h08)
    ) u_fw (
        .clk(clk), .rst_n(rst_n), .init_start(fw_start), .init_ready(fw_ready),
        .init_busy(init_busy), .init_done(init_done), .init_error(init_error),
        .error_code(init_error_code), .error_addr(init_error_addr),
        .HADDR(haddr), .HTRANS(htrans), .HWRITE(hwrite), .HSIZE(hsize),
        .HBURST(), .HPROT(), .HMASTLOCK(), .HWDATA(hwdata),
        .HRDATA(hrdata), .HREADY(hready), .HRESP(hresp)
    );

    ssd_config_regs #(
        .BASE_ADDR(REG_BASE_ADDR), .MAX_CHANNELS(MAX_CHANNELS),
        .WORDS_PER_CHANNEL(WORDS_PER_CHANNEL)
    ) u_regs (
        .clk(clk), .rst_n(rst_n), .HSEL(1'b1), .HREADY(hready),
        .HADDR(haddr), .HWDATA(hwdata), .HTRANS(htrans), .HWRITE(hwrite),
        .HSIZE(hsize), .HRDATA(hrdata), .HREADYOUT(hready), .HRESP(hresp),
        .initialized(init_done), .initializing(init_busy),
        .initialization_error(init_error), .io_busy(io_busy),
        .cfg_channel_count(cfg_channel_count), .cfg_timeout_cycles(cfg_timeout_cycles),
        .cfg_feature_mask(cfg_feature_mask)
    );

    ssd_controller #(.WORDS_PER_CHANNEL(WORDS_PER_CHANNEL)) u_controller (
        .clk(clk), .rst_n(rst_n), .request_enable(device_ready),
        .cfg_channel_count(cfg_channel_count), .cfg_timeout_cycles(cfg_timeout_cycles),
        .cfg_feature_mask(cfg_feature_mask),
        .wr_valid(wr_valid), .wr_ready(wr_ready), .wr_addr(wr_addr), .wr_data(wr_data),
        .wr_rsp_valid(wr_rsp_valid), .wr_rsp_ready(wr_rsp_ready), .wr_error(wr_error),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_addr(rd_addr),
        .rd_rsp_valid(rd_rsp_valid), .rd_rsp_ready(rd_rsp_ready),
        .rd_data(rd_data), .rd_error(rd_error), .io_busy(io_busy),
        .nand_cmd_valid(nand_cmd_valid), .nand_cmd_ready(nand_cmd_ready),
        .nand_cmd_write(nand_cmd_write), .nand_cmd_word_addr(nand_cmd_word_addr),
        .nand_cmd_wdata(nand_cmd_wdata), .nand_abort(nand_abort),
        .nand_rsp_valid(nand_rsp_valid), .nand_rsp_ready(nand_rsp_ready),
        .nand_rsp_rdata(nand_rsp_rdata), .nand_rsp_error(nand_rsp_error)
    );

    nand_storage_model #(
        .NAND_INIT_FILE(NAND_INIT_FILE),
        .TOTAL_WORDS(MAX_CHANNELS * WORDS_PER_CHANNEL),
        .READ_LATENCY(NAND_READ_LATENCY), .WRITE_LATENCY(NAND_WRITE_LATENCY)
    ) u_nand (
        .clk(clk), .rst_n(rst_n), .cmd_valid(nand_cmd_valid), .cmd_ready(nand_cmd_ready),
        .cmd_write(nand_cmd_write), .cmd_word_addr(nand_cmd_word_addr),
        .cmd_wdata(nand_cmd_wdata), .abort_op(nand_abort),
        .rsp_valid(nand_rsp_valid), .rsp_ready(nand_rsp_ready),
        .rsp_rdata(nand_rsp_rdata), .rsp_error(nand_rsp_error), .busy()
    );
endmodule
