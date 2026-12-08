`timescale 1ns/1ps
// Integration boundary: internal configuration ROM + FW FSM + AHB-Lite Master.
// Connect the external AHB bus to the existing target RTL's slave interface.
module fw_ahb_init #(
    parameter INIT_FILE = "configs/customer_cfg.hex",
    parameter logic [31:0] CHANNEL_COUNT_ADDR = 32'h4000_0000,
    parameter logic [31:0] TIMEOUT_ADDR       = 32'h4000_0004,
    parameter logic [31:0] FEATURE_MASK_ADDR  = 32'h4000_0008,
    parameter logic [31:0] MAX_CHANNELS       = 32'd8,
    parameter logic [31:0] SUPPORTED_FEATURE_MASK = 32'h0000_0003
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        init_start,
    output logic        init_ready,
    output logic        init_busy,
    output logic        init_done,
    output logic        init_error,
    output logic [2:0]  error_code,
    output logic [31:0] error_addr,

    output logic [31:0] HADDR,
    output logic [1:0]  HTRANS,
    output logic        HWRITE,
    output logic [2:0]  HSIZE,
    output logic [2:0]  HBURST,
    output logic [3:0]  HPROT,
    output logic        HMASTLOCK,
    output logic [31:0] HWDATA,
    input  logic [31:0] HRDATA,
    input  logic        HREADY,
    input  logic        HRESP
);
    logic cfg_req, cfg_rvalid;
    logic [1:0] cfg_addr;
    logic [31:0] cfg_rdata;
    logic cmd_valid, cmd_ready, cmd_write;
    logic [31:0] cmd_addr, cmd_wdata;
    logic rsp_valid, rsp_ready, rsp_error;

    config_rom #(.INIT_FILE(INIT_FILE)) u_rom (
        .clk(clk), .rst_n(rst_n),
        .cfg_req(cfg_req), .cfg_addr(cfg_addr),
        .cfg_rvalid(cfg_rvalid), .cfg_rdata(cfg_rdata)
    );

    fw_init_controller #(
        .CHANNEL_COUNT_ADDR(CHANNEL_COUNT_ADDR),
        .TIMEOUT_ADDR(TIMEOUT_ADDR),
        .FEATURE_MASK_ADDR(FEATURE_MASK_ADDR),
        .MAX_CHANNELS(MAX_CHANNELS),
        .SUPPORTED_FEATURE_MASK(SUPPORTED_FEATURE_MASK)
    ) u_controller (
        .clk(clk), .rst_n(rst_n), .init_start(init_start),
        .init_ready(init_ready),
        .init_busy(init_busy), .init_done(init_done), .init_error(init_error),
        .error_code(error_code), .error_addr(error_addr),
        .cfg_req(cfg_req), .cfg_addr(cfg_addr),
        .cfg_rvalid(cfg_rvalid), .cfg_rdata(cfg_rdata),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_write(cmd_write),
        .cmd_addr(cmd_addr), .cmd_wdata(cmd_wdata),
        .rsp_valid(rsp_valid), .rsp_ready(rsp_ready), .rsp_error(rsp_error)
    );

    ahb_lite_master u_master (
        .clk(clk), .rst_n(rst_n),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_write(cmd_write),
        .cmd_addr(cmd_addr), .cmd_wdata(cmd_wdata),
        .rsp_valid(rsp_valid), .rsp_ready(rsp_ready),
        .rsp_rdata(), .rsp_error(rsp_error), .busy(),
        .HADDR(HADDR), .HTRANS(HTRANS), .HWRITE(HWRITE), .HSIZE(HSIZE),
        .HBURST(HBURST), .HPROT(HPROT), .HMASTLOCK(HMASTLOCK),
        .HWDATA(HWDATA), .HRDATA(HRDATA), .HREADY(HREADY), .HRESP(HRESP)
    );
endmodule
