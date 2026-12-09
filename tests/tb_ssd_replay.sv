`timescale 1ps/1ps
// Portable replay: no customer TB or customer RTL is needed.
module tb_ssd_replay #(
    parameter integer MAX_CHANNELS = 8,
    parameter integer WORDS_PER_CHANNEL = 256,
    parameter integer READ_LATENCY = 2,
    parameter integer WRITE_LATENCY = 5,
    parameter logic [31:0] BASE_ADDR = 32'h40000000,
    parameter NAND_FILE = ""
);
    logic clk, rst_n, init_start, wr_valid, wr_rsp_ready, rd_valid, rd_rsp_ready;
    logic [31:0] wr_addr, wr_data, rd_addr;
    wire init_ready, init_busy, init_done, init_error, device_ready, io_busy;
    wire [2:0] init_error_code, wr_error, rd_error;
    wire [31:0] init_error_addr, cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask;
    wire wr_ready, wr_rsp_valid, rd_ready, rd_rsp_valid;
    wire [31:0] rd_data;
    wire [178:0] observed = {init_ready, init_busy, init_done, init_error,
        init_error_code, init_error_addr, device_ready, io_busy,
        cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask,
        wr_ready, wr_rsp_valid, wr_error, rd_ready, rd_rsp_valid, rd_data, rd_error};
    logic [102:0] stimulus;
    logic [178:0] expected;
    integer fd, count, check_outputs, checks = 0, compared = 0;
    bit reset_seen = 0;
    time delta_ps;
    ssd_sim_top #(
        .INIT_FILE("config.hex"), .NAND_INIT_FILE(NAND_FILE),
        .MAX_CHANNELS(MAX_CHANNELS), .WORDS_PER_CHANNEL(WORDS_PER_CHANNEL),
        .NAND_READ_LATENCY(READ_LATENCY), .NAND_WRITE_LATENCY(WRITE_LATENCY),
        .REG_BASE_ADDR(BASE_ADDR)
    ) dut (.*);
    initial begin
        $dumpfile("replay.vcd");
        $dumpvars(0, tb_ssd_replay);
        fd = $fopen("stimulus.txt", "r");
        if (!fd) $fatal(1, "Cannot open stimulus.txt");
        while (!$feof(fd)) begin
            count = $fscanf(fd, "%d %b %d %b\n", delta_ps, stimulus, check_outputs, expected);
            if (count != 4) $fatal(1, "Malformed stimulus record");
            #(delta_ps);
            {clk, rst_n, init_start, wr_valid, wr_addr, wr_data,
             wr_rsp_ready, rd_valid, rd_addr, rd_rsp_ready} = stimulus;
            // Let active-region combinational logic settle before comparing;
            // sequential NBA updates still occur after this pre-edge check.
            #0;
            if (check_outputs) begin
                checks = checks + 1;
                // Time-zero variable initialization can trigger asynchronous
                // blocks differently across simulators. Compare only after
                // the first clocked reset establishes defined DUT state.
                if (reset_seen) compared = compared + 1;
                if (reset_seen && observed !== expected)
                    $fatal(1, "REPLAY mismatch cycle=%0d time_ps=%0d expected=%b actual=%b",
                           checks, $time, expected, observed);
                if (rst_n === 1'b0) reset_seen = 1;
            end
        end
        $fclose(fd);
        // Allow the final edge's NBA updates to finish.
        #1;
        if (!compared) $fatal(1, "Replay requires a sampled reset and subsequent output checks");
        $display("PASS replay: %0d sampled cycles, %0d compared after first reset (including X/Z)", checks, compared);
        $finish;
    end
endmodule
