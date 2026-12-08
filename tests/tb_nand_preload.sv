`timescale 1ns/1ps
module tb_nand_preload;
    parameter NAND_INIT_FILE = "configs/nand_data.hex";
    parameter CONFIG_FILE = "configs/customer_readonly.hex";
    parameter integer WRITABLE = 0;
    logic clk = 0;
    always #5 clk = ~clk;
    logic rst_n = 0, init_start = 0;
    logic init_ready, init_busy, init_done, init_error, device_ready, io_busy;
    logic [2:0] init_error_code;
    logic [31:0] init_error_addr, cfg_channel_count, cfg_timeout_cycles, cfg_feature_mask;
    logic wr_valid = 0, wr_ready, wr_rsp_valid, wr_rsp_ready = 0;
    logic [31:0] wr_addr = 0, wr_data = 0;
    logic [2:0] wr_error;
    logic rd_valid = 0, rd_ready, rd_rsp_valid, rd_rsp_ready = 0;
    logic [31:0] rd_addr = 0, rd_data;
    logic [2:0] rd_error;
    integer media_write_commands = 0;
    logic [31:0] retained_value;
    string vcd_file;

    ssd_sim_top #(.INIT_FILE(CONFIG_FILE), .NAND_INIT_FILE(NAND_INIT_FILE)) dut (.*);

    initial if ($value$plusargs("vcd=%s", vcd_file)) begin
        $dumpfile(vcd_file);
        $dumpvars(0, tb_nand_preload);
    end
    initial begin
        #20000;
        $fatal(1, "Preload test watchdog");
    end
    always @(posedge clk) begin
        if (rst_n && dut.nand_cmd_valid && dut.nand_cmd_ready && dut.nand_cmd_write)
            media_write_commands <= media_write_commands + 1;
    end

    task automatic initialize;
        @(negedge clk);
        while (!init_ready) @(negedge clk);
        init_start = 1;
        @(negedge clk);
        init_start = 0;
        while (!init_done && !init_error) @(negedge clk);
        if (!device_ready || init_error || cfg_feature_mask !== (WRITABLE ? 3 : 1))
            $fatal(1, "Preload configuration failed");
    endtask

    task automatic read_word(input logic [31:0] address, expected_data);
        @(negedge clk);
        rd_addr = address; rd_valid = 1;
        @(posedge clk);
        while (!rd_ready) @(posedge clk);
        @(negedge clk); rd_valid = 0;
        while (!rd_rsp_valid) @(negedge clk);
        repeat (3) begin
            if (rd_error !== 0 || rd_data !== expected_data || !rd_rsp_valid)
                $fatal(1, "Preload read %h got %h expected %h", address, rd_data, expected_data);
            @(negedge clk);
        end
        rd_rsp_ready = 1;
        @(negedge clk); rd_rsp_ready = 0;
    endtask

    initial begin
        repeat (3) @(negedge clk);
        rst_n = 1;
        if (rd_ready || wr_ready) $fatal(1, "Preload bypassed FW initialization");
        initialize();
        // All these reads occur before ANY host write request.
        read_word(0, 'h12345678);
        read_word(4, 'h89abcdef);
        read_word(8, 0);
        read_word(12, 'hffffffff);
        read_word(16, 'hffffffff);
        read_word(4092, 'hffffffff);
        if (media_write_commands != 0) $fatal(1, "Preload issued a media write");

        // In read-only mode the normal write path must remain disabled.
        // In writable mode an overwrite must survive reset without reloading HEX.
        @(negedge clk);
        wr_addr = 0; wr_data = 'ha5a55a5a; wr_valid = 1;
        @(posedge clk);
        while (!wr_ready) @(posedge clk);
        @(negedge clk); wr_valid = 0;
        while (!wr_rsp_valid) @(negedge clk);
        if (wr_error !== (WRITABLE ? 3'd0 : 3'd1))
            $fatal(1, "Wrong write-enable behavior");
        wr_rsp_ready = 1;
        @(negedge clk); wr_rsp_ready = 0;
        retained_value = WRITABLE ? 32'ha5a55a5a : 32'h12345678;
        read_word(0, retained_value);

        initialize();
        read_word(0, retained_value);
        @(negedge clk); rst_n = 0;
        repeat (3) @(negedge clk);
        rst_n = 1;
        initialize();
        read_word(0, retained_value);
        read_word(4, 'h89abcdef);
        read_word(16, 'hffffffff);
        if (media_write_commands != (WRITABLE ? 1 : 0))
            $fatal(1, "Unexpected NAND write commands");
        $display("PASS tb_nand_preload: direct reads, partial image, write enable and reset retention");
        $finish;
    end
endmodule
