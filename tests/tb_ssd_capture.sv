`timescale 1ns/1ps
module tb_ssd_capture #(
    parameter NAND_INIT_FILE = "",
    parameter CONFIG_FILE = "configs/customer_cfg.hex",
    parameter TRACE_FILE = "ssd_capture.trace",
    parameter TRACE_MODEL_ID = "unversioned",
    parameter bit TRACE_ENABLE = 1
);
    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n = 0, init_start = 0;
    wire init_ready, init_busy, init_done, init_error, device_ready, io_busy;
    wire [2:0] init_error_code, wr_error, rd_error;
    wire [31:0] init_error_addr, cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask;
    logic wr_valid = 0, wr_rsp_ready = 0, rd_valid = 0, rd_rsp_ready = 0;
    wire wr_ready, wr_rsp_valid, rd_ready, rd_rsp_valid;
    logic [31:0] wr_addr = 0, wr_data = 0, rd_addr = 0;
    wire [31:0] rd_data;
    logic [31:0] words [0:19];
    integer i, reads = 0, writes = 0, media_writes = 0;
    string vcd_file;
    ssd_sim_top #(
        .INIT_FILE(CONFIG_FILE), .NAND_INIT_FILE(NAND_INIT_FILE),
        .TRACE_ENABLE(TRACE_ENABLE), .TRACE_FILE(TRACE_FILE),
        .TRACE_MODEL_ID(TRACE_MODEL_ID)
    ) dut (.*);

    always @(posedge clk) begin
        if (rst_n && rd_valid && rd_ready) reads <= reads + 1;
        if (rst_n && wr_valid && wr_ready) writes <= writes + 1;
        if (rst_n && dut.nand_cmd_valid && dut.nand_cmd_ready && dut.nand_cmd_write)
            media_writes <= media_writes + 1;
    end
    task automatic initialize;
        while (!init_ready) @(negedge clk);
        init_start = 1;
        @(negedge clk); init_start = 0;
        while (!init_done && !init_error) @(negedge clk);
        if (init_error || !device_ready) $fatal(1, "Initialization failed");
    endtask
    task automatic read_word(input logic [31:0] address, expected);
        @(negedge clk); rd_addr = address; rd_valid = 1; rd_rsp_ready = 0;
        @(posedge clk);
        while (!rd_ready) @(posedge clk);
        @(negedge clk); rd_valid = 0;
        while (!rd_rsp_valid) @(negedge clk);
        // Deliberately stall consumption: replay must preserve this interval.
        repeat (3) begin
            if (!rd_rsp_valid || rd_error !== 0 || rd_data !== expected)
                $fatal(1, "Read mismatch addr=%h expected=%h got=%h", address, expected, rd_data);
            @(negedge clk);
        end
        rd_rsp_ready = 1;
        @(negedge clk); rd_rsp_ready = 0;
    endtask
    task automatic write_word(input logic [31:0] address, data);
        @(negedge clk); wr_addr = address; wr_data = data; wr_valid = 1; wr_rsp_ready = 0;
        @(posedge clk);
        while (!wr_ready) @(posedge clk);
        @(negedge clk); wr_valid = 0;
        while (!wr_rsp_valid) @(negedge clk);
        repeat (2) @(negedge clk);
        if (!wr_rsp_valid || wr_error !== 0) $fatal(1, "Write response failed");
        wr_rsp_ready = 1;
        @(negedge clk); wr_rsp_ready = 0;
    endtask
    initial begin
        $readmemh("configs/nand_read20.hex", words);
        if ($value$plusargs("vcd=%s", vcd_file)) begin
            $dumpfile(vcd_file); $dumpvars(0, tb_ssd_capture);
        end
        repeat (3) @(negedge clk);
        rst_n = 1;
        initialize();
        if (NAND_INIT_FILE == "") begin
            for (i = 0; i < 20; i = i + 1) read_word(i * 4, 32'hffffffff);
            for (i = 0; i < 20; i = i + 1) write_word(i * 4, words[i]);
        end
        for (i = 0; i < 20; i = i + 1) read_word(i * 4, words[i]);
        // Assert and release reset between clock edges; trace must retain it.
        #2; rst_n = 0;
        #11; rst_n = 1;
        @(negedge clk); initialize();
        read_word(0, words[0]);
        if (writes != (NAND_INIT_FILE == "" ? 20 : 0) || writes != media_writes ||
            reads != (NAND_INIT_FILE == "" ? 41 : 21))
            $fatal(1, "Unexpected host/media counts");
        repeat (3) @(negedge clk);
        #1;
        $display("PASS capture: preload=%0d host_writes=%0d media_writes=%0d reads=%0d",
                 NAND_INIT_FILE != "", writes, media_writes, reads);
        $finish;
    end
    initial begin
        #50000; $fatal(1, "Capture watchdog");
    end
endmodule
